import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowsersTab: View {
    @EnvironmentObject private var browsers: BrowsersModule
    @EnvironmentObject private var apps: AppsModule
    @State private var showDiscovered = BrowserSettings.shared.showDiscovered
    @State private var launcherFolder = BrowserSettings.shared.launcherFolder
    @State private var building = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List {
                ForEach(browsers.browsers) { item in
                    BrowserRow(item: item)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            Divider()
            footer
        }
        .onAppear { browsers.refresh() }
        .overlay(alignment: .top) { DisabledBanner(module: .browsers) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                if let current = browsers.defaultBrowser {
                    Text("Default browser: \(current.name)").font(.headline)
                } else {
                    Text("Default browser: \(browsers.defaultBundleID ?? "unknown")").font(.headline)
                }
                Text("Drop an .icns, PNG or JPEG onto a browser's icon to change it. Add browsers to the manifest's browsers: list; installed ones appear here either way.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = browsers.message {
                    Text(message).font(.caption).foregroundStyle(.blue)
                }
            }
            Spacer()
            Button { browsers.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .help("Look for newly installed browsers")
        }
        .padding(12)
    }

    private var footer: some View {
        HStack {
            Toggle("Include browsers not in the manifest", isOn: $showDiscovered)
                .onChange(of: showDiscovered) { _, value in
                    BrowserSettings.shared.showDiscovered = value
                    browsers.refresh()
                }
            Spacer()
            Text("Launchers go in")
                .foregroundStyle(.secondary)
            Button(launcherFolder.lastPathComponent) { chooseFolder() }
                .help(launcherFolder.path)
            Button(building ? "Building…" : "Build All Launchers") {
                building = true
                Task {
                    await browsers.buildAllLaunchers()
                    building = false
                }
            }
            .disabled(building)
        }
        .controlSize(.small)
        .padding(10)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = launcherFolder
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        BrowserSettings.shared.launcherFolder = url
        launcherFolder = url
    }
}

private struct BrowserRow: View {
    let item: BrowserItem
    @EnvironmentObject private var browsers: BrowsersModule
    @EnvironmentObject private var apps: AppsModule
    @State private var dropTargeted = false

    var body: some View {
        let _ = browsers.iconRevision
        HStack(spacing: 12) {
            Image(nsImage: browsers.icon(for: item, size: 40))
                .resizable()
                .frame(width: 40, height: 40)
                .opacity(item.isInstalled ? 1 : 0.45)
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(dropTargeted ? Color.accentColor : .clear, lineWidth: 2))
                .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: acceptDrop)
                .help("Drop an icon file here")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.body.weight(.medium))
                    if browsers.isDefault(item) { Badge("Default", color: .green) }
                    Badge(item.fromManifest ? "Manifest" : "Installed", color: item.fromManifest ? .blue : .gray)
                    if browsers.iconOrigin(for: item) == .custom { Badge("Custom icon", color: .purple) }
                }
                Text(item.bundleID).font(.caption.monospaced()).foregroundStyle(.secondary)
                if !item.isInstalled { installLine }
            }

            Spacer()

            if item.isInstalled {
                Toggle("Menu", isOn: Binding(
                    get: { !BrowserSettings.shared.hidden.contains(item.id) },
                    set: { browsers.setHidden(item, !$0) }
                ))
                .toggleStyle(.checkbox)
                .help("Show in the menu-bar menu")

                Menu {
                    Button("Choose Icon…", action: chooseIcon)
                    Button("Use the App's Own Icon") { browsers.resetCustomIcon(for: item) }
                        .disabled(browsers.iconOrigin(for: item) != .custom)
                    Divider()
                    Button(browsers.hasLauncher(item) ? "Rebuild Launcher" : "Build Launcher") {
                        Task { await browsers.buildLauncher(for: item) }
                    }
                    if let launcher = LauncherBuilder.existingLauncher(for: item.name, in: browsers.settings.launcherFolder) {
                        Button("Show Launcher in Finder") { NSWorkspace.shared.activateFileViewerSelecting([launcher]) }
                    }
                    if let appURL = item.appURL {
                        Button("Show \(item.name) in Finder") { NSWorkspace.shared.activateFileViewerSelecting([appURL]) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button("Make Default") { Task { await browsers.makeDefault(item) } }
                    .disabled(browsers.isDefault(item) || browsers.switchingTo != nil)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var installLine: some View {
        if let row = apps.rows.first(where: { $0.isBrowser && $0.entry.id == item.entry?.id }) {
            HStack(spacing: 8) {
                AppStateLabel(state: row.state)
                if !row.state.isBusy { Button("Install") { apps.install(row) }.controlSize(.small) }
            }
        } else {
            Text("Not installed; the manifest gives no install source.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in browsers.setCustomIcon(from: url, for: item) }
        }
        return true
    }

    private func chooseIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = IconStore.acceptedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose an icon for \(item.name): an .icns, an image, or an app to borrow its icon."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        browsers.setCustomIcon(from: url, for: item)
    }
}

struct Badge: View {
    let text: String
    let color: Color

    init(_ text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
