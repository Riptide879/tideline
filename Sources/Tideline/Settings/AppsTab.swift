import AppKit
import TidelineCore
import SwiftUI
import UniformTypeIdentifiers

struct AppsTab: View {
    @EnvironmentObject private var apps: AppsModule
    @EnvironmentObject private var store: ManifestStore
    @ViewState private var sourceText = AppsSettings.shared.manifestSourceText
    @ViewState private var autoInstall = AppsSettings.shared.autoInstall
    @ViewState private var interval = AppsSettings.shared.syncIntervalHours ?? 0
    @ViewState private var showIssues = false
    @ViewState private var showHidden = false

    var body: some View {
        VStack(spacing: 0) {
            sourceBox
            Divider()
            if store.manifest?.lacksHomebrew == true { homebrewBanner }
            List {
                Section("Apps") {
                    ForEach(shown(apps.appRows)) { AppRowView(row: $0) }
                }
                if !apps.browserRows.isEmpty {
                    Section {
                        ForEach(shown(apps.browserRows)) { AppRowView(row: $0) }
                    } header: {
                        browsersHeader
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            Divider()
            footer
        }
        .onAppear { apps.refreshInventory() }
        .overlay(alignment: .top) { DisabledBanner(module: .apps) }
    }

    @ViewState private var addingHomebrew = false
    @ViewState private var homebrewError: String?

    /// Some entries install with Homebrew, but nothing installs Homebrew:
    /// on a new Mac those entries could never install.
    private var homebrewBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Some entries install with Homebrew, but the manifest does not install Homebrew itself.")
                    .font(.callout)
                Text(homebrewError ?? "Add it, and a Mac without Homebrew gets it first (from Homebrew's signed package, after one click for your password).")
                    .font(.caption).foregroundStyle(homebrewError == nil ? Color.secondary : Color.red)
            }
            Spacer()
            Button(addingHomebrew ? "Adding…" : "Add Homebrew to the Manifest") {
                addingHomebrew = true
                Task {
                    do { try await apps.addHomebrewToManifest(); homebrewError = nil } catch { homebrewError = error.localizedDescription }
                    addingHomebrew = false
                }
            }
            .disabled(addingHomebrew)
        }
        .controlSize(.small)
        .padding(10)
        .background(.orange.opacity(0.08))
    }

    private func shown(_ rows: [AppsModule.Row]) -> [AppsModule.Row] {
        showHidden ? rows : rows.filter { !apps.isHidden($0) }
    }

    private var hiddenCount: Int { apps.rows.filter(apps.isHidden).count }

    private var browsersHeader: some View {
        HStack {
            Text("Browsers")
            Spacer()
            Menu("Show") {
                Button("Hide Browsers That Aren't Installed") {
                    apps.setHidden(apps.uninstalledBrowserRows, true)
                }
                .disabled(apps.uninstalledBrowserRows.allSatisfy(apps.isHidden))
                Button("Show All Browsers") { apps.setHidden(apps.browserRows, false) }
                    .disabled(!apps.browserRows.contains(where: apps.isHidden))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(.caption)
        }
    }

    private var sourceBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Manifest").font(.headline)
                TextField("https://raw.githubusercontent.com/you/tideline/main/manifest.yaml", text: $sourceText)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .onSubmit(applySource)
                Button("Apply", action: applySource)
                    .disabled(sourceText == AppsSettings.shared.manifestSourceText)
                Menu {
                    Button("Use a Local File…", action: chooseFile)
                    Button("Use This Mac's Own Manifest") {
                        sourceText = PersonalManifest.path
                        applySource()
                    }
                    Divider()
                    Button(openLabel, action: openExternally)
                        .disabled(AppsSettings.shared.manifestSource == nil)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            }

            HStack(spacing: 12) {
                if store.isSyncing { ProgressView().controlSize(.small) }
                Text(store.origin.label).font(.caption).foregroundStyle(.secondary)
                if let error = store.lastError {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer()
                if !store.issues.isEmpty {
                    Button("\(store.issues.count) manifest issue\(store.issues.count == 1 ? "" : "s")") {
                        showIssues.toggle()
                    }
                    .buttonStyle(.link)
                    .popover(isPresented: $showIssues) { issuesList }
                }
                Button("Add Apps…") { AppDelegate.shared?.showCatalog() }
                    .disabled(AppsSettings.shared.manifestSource == nil)
                Button("Edit Manifest…") { AppDelegate.shared?.showManifestEditor() }
                    .disabled(AppsSettings.shared.manifestSource == nil)
                Button("Sync Now") { Task { await apps.sync() } }
                    .disabled(store.isSyncing)
            }

            HStack(spacing: 16) {
                Toggle("Install missing apps automatically", isOn: $autoInstall)
                    .onChange(of: autoInstall) { _, value in
                        AppsSettings.shared.autoInstall = value
                        apps.refreshInventory()
                        if value { Task { await apps.sync() } }
                    }
                    .help("Only entries with auto_install on and a team_id pinned. Installer packages still ask first.")
                Picker("Check every", selection: $interval) {
                    Text("Manifest default (\(formatHours(store.manifest?.settings.syncIntervalHours ?? AppsSettings.defaultSyncHours)))")
                        .tag(0.0)
                    ForEach([1.0, 3, 6, 12, 24], id: \.self) { Text(formatHours($0)).tag($0) }
                }
                .fixedSize()
                .onChange(of: interval) { _, value in
                    AppsSettings.shared.syncIntervalHours = value == 0 ? nil : value
                }
            }
            .font(.callout)

            GitHubAccessRow()
        }
        .padding(12)
    }

    private var issuesList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(store.issues.enumerated()), id: \.offset) { _, issue in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                        VStack(alignment: .leading) {
                            Text(issue.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(issue.message).font(.callout)
                        }
                    }
                }
            }
            .padding()
            .textSelection(.enabled)
        }
        .frame(width: 460, height: 260)
    }

    private var footer: some View {
        let summary = apps.summary
        return HStack {
            Text("\(summary.installed) of \(summary.total) apps installed")
                .foregroundStyle(.secondary)
            if hiddenCount > 0 {
                Toggle("Show \(hiddenCount) hidden", isOn: $showHidden)
                    .toggleStyle(.checkbox)
                    .help("Hidden rows are only hidden on this Mac; the manifest still decides what installs.")
            }
            Spacer()
            Button("Show Install Log") {
                if FileManager.default.fileExists(atPath: Paths.installLog.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([Paths.installLog])
                } else {
                    NSSound.beep()
                }
            }
            Button("Install All Missing") { apps.installAllMissing() }
                .disabled(!apps.rows.contains { if case .missing = $0.state { return true }; return false })
        }
        .controlSize(.small)
        .padding(10)
    }

    private var openLabel: String {
        guard let source = AppsSettings.shared.manifestSource else { return "Open Manifest" }
        return source.isFileURL ? "Open in Default Editor" : "Open on GitHub"
    }

    private func applySource() {
        guard ManifestLocation.parse(sourceText) != nil else {
            NSSound.beep()
            return
        }
        AppsSettings.shared.manifestSourceText = sourceText
        apps.sourceChanged()
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "yaml"), UTType(filenameExtension: "yml")].compactMap { $0 }
        panel.message = "Choose a manifest.yaml, for example your local clone of the repository."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sourceText = url.path
        applySource()
    }

    private func openExternally() {
        guard let source = AppsSettings.shared.manifestSource else { return }
        if source.isFileURL {
            NSWorkspace.shared.open(source)
        } else {
            NSWorkspace.shared.open(ManifestLocation.githubEditURL(for: source) ?? source)
        }
    }

    private func formatHours(_ hours: Double) -> String {
        hours == 1 ? "hour" : hours == hours.rounded() ? "\(Int(hours)) hours" : "\(hours) hours"
    }
}

private struct AppRowView: View {
    let row: AppsModule.Row
    @EnvironmentObject private var apps: AppsModule
    @ViewState private var hovering = false
    @ViewState private var confirmRemove = false
    @ViewState private var pinOffer: CodeSignature.Info?
    @ViewState private var working = false
    @ViewState private var actionError: String?

    private var hidden: Bool { apps.isHidden(row) }
    private var entryKey: String { AppsModule.entryKey(row) }

    /// Installed, unpinned, and not from the App Store: pinning lets it
    /// reinstall unattended on other Macs.
    private var canPinTeam: Bool {
        row.entry.teamID == nil && !row.entry.isAppStoreOnly && row.state.installedPath?.hasSuffix(".app") == true
    }

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.entry.name).font(.body.weight(.medium))
                    if hidden { Badge("Hidden", color: .secondary) }
                    if !row.entry.autoInstall { Badge("Optional", color: .gray) }
                    if row.entry.isAppStoreOnly {
                        Badge("App Store", color: .blue)
                    } else if row.entry.teamID == nil {
                        if canPinTeam {
                            Button { offerPin() } label: { Badge("No team pin · Pin…", color: .orange) }
                                .buttonStyle(.plain)
                                .help("Pin to the signing team of the copy installed here, so it can install unattended")
                        } else {
                            Badge("No team pin", color: .orange)
                        }
                    }
                }
                if let summary = row.entry.summary {
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(row.entry.sources.map(\.description).joined(separator: " → "))
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                if let actionError {
                    Text(actionError).font(.caption).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer()
            AppStateLabel(state: row.state)
                .frame(maxWidth: 260, alignment: .trailing)
            action
            Button {
                apps.setHidden([row], !hidden)
            } label: {
                Image(systemName: hidden ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(hidden ? "Show in this list again" : "Hide from this list on this Mac")
            .opacity(hovering || hidden ? 1 : 0)
        }
        .padding(.vertical, 3)
        .opacity(hidden ? 0.5 : 1)
        .disabled(working)
        .alert("Remove \(row.entry.name) from the manifest?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { perform { try await apps.removeFromManifest(row) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every Mac stops managing it after its next sync. Nothing is uninstalled, here or anywhere.")
        }
        .alert("Pin \(row.entry.name) to team \(pinOffer?.teamID ?? "")?", isPresented: Binding(
            get: { pinOffer != nil }, set: { if !$0 { pinOffer = nil } }
        )) {
            Button("Pin") {
                if let team = pinOffer?.teamID { perform { try await apps.pinTeam(row, to: team) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Signed by \(pinOffer?.authority ?? "an unknown certificate"). Pinned, it can install unattended on every Mac, and a download signed by anyone else is refused.")
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(hidden ? "Show in This List" : "Hide on This Mac") { apps.setHidden([row], !hidden) }
            Button("Edit in Manifest…") { AppDelegate.shared?.showManifestEditor(entry: entryKey) }
            if canPinTeam { Button("Pin Team…") { offerPin() } }
            if row.entry.isAppStoreOnly {
                Button("View in App Store") { apps.openInAppStore(row) }
                if AppsModule.masExecutable != nil {
                    Button("Install with mas in Terminal") { apps.installWithMas(row) }
                }
            }
            Button("Remove from Manifest…", role: .destructive) { confirmRemove = true }
            Divider()
            if let homepage = row.entry.homepage, let url = URL(string: homepage) {
                Button("Open Homepage") { NSWorkspace.shared.open(url) }
            }
            if let path = installedPath {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            }
        }
    }

    private var installedPath: String? { row.state.installedPath }

    private func offerPin() {
        Task {
            working = true
            defer { working = false }
            guard let info = await apps.installedSignature(row), info.teamID != nil else {
                actionError = "The installed copy has no signing team to pin."
                return
            }
            pinOffer = info
        }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        Task {
            working = true
            actionError = nil
            defer { working = false }
            do { try await work() } catch { actionError = error.localizedDescription }
        }
    }

    @ViewBuilder private var icon: some View {
        if let path = installedPath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 32, height: 32)
        } else {
            Image(systemName: "app.dashed").font(.system(size: 26)).foregroundStyle(.tertiary)
                .frame(width: 32, height: 32)
        }
    }

    @ViewBuilder private var action: some View {
        switch row.state {
        case .missing, .optional, .needsApproval:
            if row.entry.isAppStoreOnly {
                Button("Get in App Store") { apps.openInAppStore(row) }
            } else {
                Button("Install") { apps.install(row) }
            }
        case .failed:
            Button("Retry") { apps.install(row) }
        case .outdated:
            Button("Update") { apps.install(row) }
        case .needsTerminal:
            Button("Open Terminal") { apps.openTerminal(for: row) }
        case .waitingForHomebrew:
            if let homebrew = apps.homebrewRow, !homebrew.state.isBusy {
                Button("Install Homebrew") { apps.install(homebrew) }
            } else if apps.homebrewRow == nil {
                Button("Get Homebrew") { NSWorkspace.shared.open(URL(string: "https://brew.sh")!) }
            } else {
                ProgressView().controlSize(.small)
            }
        case .installed(_, let path):
            Button("Open") { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init(), completionHandler: nil) }
                .buttonStyle(.borderless)
        case .queued, .installing:
            ProgressView().controlSize(.small)
        }
    }
}

struct AppStateLabel: View {
    let state: AppsModule.State

    var body: some View {
        let (text, color): (String, Color) = {
            switch state {
            case let .installed(version, _): return (version.map { "Installed \($0)" } ?? "Installed", .green)
            case let .outdated(version, required, _): return ("\(version ?? "?") is older than \(required)", .orange)
            case let .missing(blocker):
                switch blocker {
                case nil: return ("Missing; installing soon", .orange)
                case .appStore?: return ("Not installed: get it from the App Store", .orange)
                case let blocker?: return ("Missing: \(blocker.description)", blocker.needsAttention ? .orange : .secondary)
                }
            case .optional: return ("Not installed", .secondary)
            case .queued: return ("Queued", .blue)
            case let .installing(phase): return (phase, .blue)
            case let .needsApproval(reason): return (reason, .orange)
            case let .needsTerminal(command): return ("Needs Terminal: \(command)", .orange)
            case .waitingForHomebrew: return ("Waiting for Homebrew, which installs it", .orange)
            case let .failed(message): return (message, .red)
            }
        }()
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .lineLimit(3)
            .multilineTextAlignment(.trailing)
            .help(text)
            .textSelection(.enabled)
    }
}

/// Which GitHub credential a private manifest is read with, and a place to
/// save a token for Macs without the GitHub CLI.
private struct GitHubAccessRow: View {
    @EnvironmentObject private var apps: AppsModule
    @ViewState private var status = "Checking GitHub access…"
    @ViewState private var hasSavedToken = GitHubAuth.savedToken() != nil
    @ViewState private var useCLI = GitHubAuth.useGitHubCLI
    @ViewState private var editing = false
    @ViewState private var tokenText = ""
    @ViewState private var error: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key").foregroundStyle(.secondary)
            Text(status).font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Spacer()
            Toggle("Use the gh login", isOn: $useCLI)
                .toggleStyle(.checkbox)
                .help("Read the token `gh auth login` stored, when no token is saved here")
                .onChange(of: useCLI) { _, value in
                    GitHubAuth.useGitHubCLI = value
                    changed()
                }
            if editing {
                SecureField("github_pat_…", text: $tokenText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit(save)
                Button("Save", action: save).disabled(tokenText.isEmpty)
                Button("Cancel") { editing = false; tokenText = "" }
            } else {
                Button(hasSavedToken ? "Replace Token…" : "Add Token…") { editing = true }
                if hasSavedToken {
                    Button("Remove") {
                        GitHubAuth.deleteToken()
                        changed()
                    }
                }
            }
        }
        .controlSize(.small)
        .task { await refresh() }
    }

    private func save() {
        do {
            try GitHubAuth.save(tokenText)
            tokenText = ""
            editing = false
            error = nil
            changed()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func changed() {
        hasSavedToken = GitHubAuth.savedToken() != nil
        Task {
            await GitHubAuth.forgetCachedToken()
            await refresh()
            await apps.sync()
        }
    }

    private func refresh() async {
        let owner = AppsSettings.shared.manifestSource.flatMap { GitHubFile(url: $0)?.owner }
        if let (_, origin) = await GitHubAuth.token(for: owner) {
            status = "GitHub: reading with \(origin.label)"
        } else {
            status = "GitHub: not signed in (fine for a public repository)"
        }
    }
}
