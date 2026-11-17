import AppKit
import SwiftUI
import TidelineCore

/// One routine being edited. Its apps are a flat list of steps so an app can
/// move between Open, Open hidden, Hide and Quit with one picker.
struct RoutineDraft: Identifiable, Equatable {
    struct Step: Identifiable, Equatable {
        let id = UUID()
        var app: String
        var action: Routine.Action
    }

    let id = UUID()
    /// The routine's id when it was loaded, kept through a rename so links
    /// and Shortcuts that run it keep working.
    var savedID: String?
    var name: String
    var steps: [Step]
    var browser: String?
    var github: String?
    var shortcut: String?

    init(_ routine: Routine) {
        savedID = routine.id
        name = routine.name
        steps = routine.steps.map { Step(app: $0.app, action: $0.action) }
        browser = routine.browser
        github = routine.github
        shortcut = routine.shortcut
    }

    init(name: String) {
        self.name = name
        steps = []
    }

    var routine: Routine {
        let name = name.trimmingCharacters(in: .whitespaces)
        var routine = Routine(id: savedID, name: name, browser: browser, github: github, shortcut: shortcut)
        routine.setSteps(steps.map { ($0.app, $0.action) })
        return routine
    }

    static func == (a: RoutineDraft, b: RoutineDraft) -> Bool { a.id == b.id && a.routine == b.routine }
}

struct RoutinesTab: View {
    let delegate: AppDelegate
    @EnvironmentObject private var routines: RoutinesModule
    @EnvironmentObject private var browsers: BrowsersModule
    @EnvironmentObject private var git: GitAccountsModule
    @EnvironmentObject private var store: ManifestStore

    @ViewState private var drafts: [RoutineDraft] = []
    @ViewState private var selection: RoutineDraft.ID?
    @ViewState private var saving = false
    @ViewState private var error: String?
    @ViewState private var appleShortcuts: [String] = []
    @ViewState private var switcherKey = QuickSwitcherSettings.hotKey
    @ViewState private var aboveSearchBar = QuickSwitcherSettings.aboveSearchBar
    @ViewState private var addingApps = false

    private var saved: [Routine] { routines.routines }
    private var edited: Bool { drafts.map(\.routine) != saved }

    var body: some View {
        VStack(spacing: 0) {
            switcherBar
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 190)
                Divider()
                if let index = drafts.firstIndex(where: { $0.id == selection }) {
                    RoutineEditor(draft: $drafts[index], appleShortcuts: appleShortcuts, addingApps: $addingApps)
                } else {
                    VStack(spacing: 8) {
                        Text("Routines open, hide and quit sets of apps, and can switch the default browser and GitHub account as they go.")
                        Button("New Routine", action: addRoutine)
                    }
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            footer
        }
        .onAppear {
            load()
            Task {
                appleShortcuts = await RoutinesModule.appleShortcuts()
                await git.refresh()
            }
        }
        // A sync brings in edits made on the other Mac; take them unless
        // there are unsaved ones here.
        .onReceive(store.$manifest) { _ in
            DispatchQueue.main.async { if !edited && !saving { load() } }
        }
    }

    // MARK: Parts

    private var switcherBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("Show the switches above Search or Ask (⌘Space)", isOn: $aboveSearchBar)
                    .onChange(of: aboveSearchBar) { _, on in
                        QuickSwitcherSettings.aboveSearchBar = on
                        delegate.switcherFollowingChanged()
                    }
                Spacer()
                Button("Show Switches") { delegate.showSwitcher() }
            }
            if aboveSearchBar && !Permission.accessibility.isGranted {
                Text("Needs Accessibility permission (Settings > General) to see Search or Ask open.")
                    .font(.caption).foregroundStyle(.orange)
            }
            SwitchColumnPicker(model: delegate.switcher.model)
            HStack(spacing: 10) {
                Text("Switches on their own")
                HotKeyField(combo: $switcherKey) { combo in
                    QuickSwitcherSettings.hotKey = combo
                    delegate.switcherShortcutChanged()
                }
                .frame(width: 140, height: 24)
                if !delegate.switcherHotKeyRegistered {
                    Text("⚠︎ Taken by another app").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(drafts) { draft in
                    Label(draft.name.isEmpty ? "Untitled" : draft.name, systemImage: "play.circle")
                        .tag(draft.id)
                }
                .onMove { drafts.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.sidebar)
            HStack(spacing: 2) {
                Button(action: addRoutine) { Image(systemName: "plus") }
                    .help("New routine")
                Button(action: removeRoutine) { Image(systemName: "minus") }
                    .help("Delete the selected routine")
                    .disabled(selection == nil)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
    }

    private var footer: some View {
        HStack {
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            } else if let report = routines.lastReport {
                Text(report).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else {
                Text("Saved to the manifest, so both Macs share these. \(store.origin.label)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Revert") { load() }.disabled(!edited || saving)
            Button(saving ? "Saving…" : "Save") { save() }
                .keyboardShortcut("s")
                .disabled(!edited || saving)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: Actions

    private func load() {
        let keep = drafts.firstIndex(where: { $0.id == selection })
        drafts = saved.map(RoutineDraft.init)
        error = nil
        selection = keep.flatMap { drafts.indices.contains($0) ? drafts[$0].id : nil } ?? drafts.first?.id
    }

    private func addRoutine() {
        var name = "New Routine"
        var n = 2
        while drafts.contains(where: { $0.name == name }) { name = "New Routine \(n)"; n += 1 }
        let draft = RoutineDraft(name: name)
        drafts.append(draft)
        selection = draft.id
    }

    private func removeRoutine() {
        guard let index = drafts.firstIndex(where: { $0.id == selection }) else { return }
        drafts.remove(at: index)
        selection = drafts.indices.contains(index) ? drafts[index].id : drafts.last?.id
    }

    private func save() {
        let list = drafts.map(\.routine)
        if let blank = list.firstIndex(where: { $0.name.isEmpty }) {
            selection = drafts[blank].id
            return error = "Every routine needs a name."
        }
        var seen = Set<String>()
        if let clash = list.first(where: { !seen.insert($0.id).inserted }) {
            return error = "Two routines would share the link tideline://routine/\(clash.id). Rename one."
        }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await routines.save(list)
                load()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - The switches' columns

/// Which columns the switches show. A column whose component is off on
/// General stays hidden whatever it is set to, and says so.
private struct SwitchColumnPicker: View {
    @ObservedObject var model: QuickSwitcherModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 14) {
            Text("Columns")
            ForEach(SwitchColumn.allCases) { column in
                let module = QuickSwitcherSettings.module(for: column)
                let off = module.map { !settings.isEnabled($0) } ?? false
                Toggle(isOn: Binding(get: { model.chosen.contains(column) }, set: { model.setShows(column, $0) })) {
                    HStack(spacing: 4) {
                        Text(column.title)
                        if off { Text("Off").font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(off)
                .help(off ? "\(module?.title ?? column.title) is off. Turn it on on General to show this column."
                          : "Show or hide the \(column.title) column")
            }
            Spacer()
        }
    }
}

// MARK: - One routine

private struct RoutineEditor: View {
    @Binding var draft: RoutineDraft
    let appleShortcuts: [String]
    @Binding var addingApps: Bool
    @EnvironmentObject private var routines: RoutinesModule
    @EnvironmentObject private var browsers: BrowsersModule
    @EnvironmentObject private var git: GitAccountsModule
    @ViewState private var copied = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name)
                LabeledContent("Link") {
                    HStack {
                        Text(draft.routine.link.absoluteString).font(.callout.monospaced()).textSelection(.enabled)
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(draft.routine.link.absoluteString, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        }
                        .controlSize(.small)
                    }
                }
            } footer: {
                Text("Run it from the quick switcher, the menu, or anywhere that opens a link: a Shortcut's Open URLs action, a Focus automation, Raycast.")
                    .footnote()
            }

            Section {
                if draft.steps.isEmpty {
                    Text("No apps yet.").foregroundStyle(.secondary)
                }
                ForEach(Routine.Action.allCases.sorted(by: runOrder)) { action in
                    ForEach($draft.steps.filter { $0.wrappedValue.action == action }) { $step in
                        StepRow(step: $step) { draft.steps.removeAll { $0.id == step.id } }
                    }
                }
                Button("Add Apps…") { addingApps = true }
            } header: {
                Text("Apps")
            } footer: {
                Text("They run in this order: quit, open, open hidden, hide. Apps missing on a Mac are skipped there.")
                    .footnote()
            }

            Section("Then") {
                Picker("Default browser", selection: $draft.browser) {
                    Text("Leave as is").tag(String?.none)
                    ForEach(browserChoices, id: \.id) { choice in
                        Text(choice.name).tag(Optional(choice.id))
                    }
                }
                Picker("GitHub account", selection: $draft.github) {
                    Text("Leave as is").tag(String?.none)
                    ForEach(githubChoices, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("Run Shortcut", selection: $draft.shortcut) {
                    Text("None").tag(String?.none)
                    ForEach(shortcutChoices, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }

            Section {
                HStack {
                    Button(routines.running == nil ? "Run Now" : "Running…") {
                        Task { await routines.run(draft.routine) }
                    }
                    .disabled(routines.running != nil || draft.routine.isEmpty)
                    Text("Runs what is shown here, saved or not.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $addingApps) {
            AppPicker(existing: Set(draft.steps.map { AppFinder.normalize($0.app) })) { names, action in
                draft.steps += names.map { RoutineDraft.Step(app: $0, action: action) }
            }
        }
    }

    private func runOrder(_ a: Routine.Action, _ b: Routine.Action) -> Bool {
        let order: [Routine.Action] = [.quit, .open, .openHidden, .hide]
        return order.firstIndex(of: a)! < order.firstIndex(of: b)!
    }

    /// Installed browsers, plus whatever the routine names that is not
    /// installed here (it may be on the other Mac).
    private var browserChoices: [(id: String, name: String)] {
        var choices = browsers.browsers.filter(\.isInstalled).map { (id: $0.bundleID, name: $0.name) }
        if let current = draft.browser, !choices.contains(where: { $0.id.caseInsensitiveCompare(current) == .orderedSame }) {
            choices.append((current, "\(current) (not on this Mac)"))
        }
        return choices
    }

    private var githubChoices: [String] {
        var logins = git.accounts.map(\.login)
        if let current = draft.github, !logins.contains(current) { logins.append(current) }
        return logins
    }

    private var shortcutChoices: [String] {
        var names = appleShortcuts
        if let current = draft.shortcut, !names.contains(current) { names.append(current) }
        return names
    }
}

private struct StepRow: View {
    @Binding var step: RoutineDraft.Step
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            let url = AppFinder.url(for: step.app)
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
            } else {
                Image(systemName: "questionmark.app.dashed").frame(width: 20, height: 20).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(step.app)
                if url == nil { Text("Not on this Mac").font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            Picker("", selection: $step.action) {
                ForEach(Routine.Action.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 130)
            Button(action: remove) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .help("Remove from this routine")
        }
    }
}

// MARK: - Adding apps

private struct AppPicker: View {
    let existing: Set<String>
    let add: (_ names: [String], _ action: Routine.Action) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var query = ""
    @ViewState private var chosen: [String] = []
    @ViewState private var action: Routine.Action = .open
    @ViewState private var typed = ""

    private var apps: [AppFinder.InstalledApp] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleURL?.standardizedFileURL))
        let all = AppFinder.installedApps().filter { !existing.contains(AppFinder.normalize($0.name)) }
        let q = AppFinder.normalize(query)
        let matching = q.isEmpty ? all : all.filter { AppFinder.normalize($0.name).contains(q) }
        // Apps open right now first: the likeliest picks for an "open these" routine.
        return matching.filter { running.contains($0.url.standardizedFileURL) } + matching.filter { !running.contains($0.url.standardizedFileURL) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Apps").font(.headline)
            TextField("Search", text: $query).textFieldStyle(.roundedBorder)
            List(apps) { app in
                Toggle(isOn: Binding(
                    get: { chosen.contains(app.name) },
                    set: { on in if on { chosen.append(app.name) } else { chosen.removeAll { $0 == app.name } } }
                )) {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 18, height: 18)
                        Text(app.name)
                        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }) {
                            Text("open").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(minHeight: 280)
            HStack {
                TextField("Or an app on the other Mac, by name", text: $typed).textFieldStyle(.roundedBorder)
            }
            HStack {
                Picker("Action", selection: $action) {
                    ForEach(Routine.Action.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 200)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add \(count == 0 ? "" : "\(count) ")App\(count == 1 ? "" : "s")") {
                    let extra = typed.trimmingCharacters(in: .whitespaces)
                    add(chosen + (extra.isEmpty ? [] : [extra]), action)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(count == 0)
            }
        }
        .padding(16)
        .frame(width: 440, height: 520)
    }

    private var count: Int { chosen.count + (typed.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1) }
}
