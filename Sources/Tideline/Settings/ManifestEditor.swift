import AppKit
import TidelineCore
import SwiftUI

// MARK: - Model

/// The manifest being edited: loading it from its source, checking it as it
/// is typed, and saving it back.
@MainActor
final class ManifestEditorModel: ObservableObject {
    struct Jump: Equatable {
        let line: Int
        let token: Int
    }

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    enum Check: Equatable {
        case valid(summary: String, changes: [String], issues: [ManifestIssue])
        case invalid(line: Int?, message: String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published var text = "" {
        didSet { if text != oldValue { validate() } }
    }
    @Published private(set) var original = ""
    @Published private(set) var check: Check = .valid(summary: "", changes: [], issues: [])
    @Published private(set) var target: ManifestDocument.Target?
    @Published private(set) var canSave = false
    @Published private(set) var writeStatus: String?
    @Published var commitMessage = ""
    @Published private(set) var isSaving = false
    @Published var notice: String?
    @Published var errorMessage: String?
    @Published private(set) var jump: Jump?
    @Published var cursorLine = 1
    @Published var showConflict = false

    private let apps: AppsModule
    private var source: URL?
    private var sha: String?
    private var originalManifest: Manifest?
    private var entryLines: [String: Int] = [:]
    private var pendingEntry: String?
    private var jumpToken = 0

    init(apps: AppsModule) {
        self.apps = apps
    }

    var hasChanges: Bool { text != original }

    var isValid: Bool {
        if case .valid = check { return true }
        return false
    }

    /// Entries with errors are left out of the manifest; saving one is
    /// allowed, but asked about.
    var entryErrors: [ManifestIssue] {
        guard case let .valid(_, _, issues) = check else { return [] }
        return issues.filter { $0.severity == .error }
    }

    var isGitHub: Bool {
        if case .github = target { return true }
        return false
    }

    // MARK: Loading

    func load() async {
        phase = .loading
        errorMessage = nil
        notice = nil
        guard let source = AppsSettings.shared.manifestSource else {
            phase = .failed("No manifest source is set. Choose one in Settings → Apps.")
            return
        }
        self.source = source
        do {
            let loaded = try await ManifestDocument.load(from: source)
            sha = loaded.sha
            target = loaded.target
            originalManifest = try? Manifest.parse(loaded.text).manifest
            original = loaded.text
            text = loaded.text
            validate()
            phase = .ready
            if let pendingEntry { jump(toEntry: pendingEntry) }
            await refreshWriteStatus()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Throws the edits away and reloads, optionally copying them first.
    func reload(copyingEdits: Bool) async {
        if copyingEdits {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        original = ""
        await load()
        if copyingEdits { notice = "Your edits are on the clipboard." }
    }

    private func refreshWriteStatus() async {
        switch target {
        case let .file(url):
            canSave = FileManager.default.isWritableFile(atPath: url.path)
            writeStatus = canSave ? "Saving writes \(url.lastPathComponent)." : "This file is read-only."
        case let .github(file):
            canSave = false
            writeStatus = "Checking GitHub access…"
            let writable = await ManifestDocument.canWrite(file)
            // Unknown (nil) still allows a try; GitHub has the final say.
            canSave = writable != false
            writeStatus = writable == false
                ? "Read-only: the GitHub credential Tideline is using cannot push to \(file.repository)."
                : "Saving commits to \(file.repository) on \(file.branch); every Mac picks it up on its next sync."
        case .readOnly:
            canSave = false
            writeStatus = "This source can be read but not saved from Tideline."
        case nil:
            canSave = false
            writeStatus = nil
        }
    }

    // MARK: Checking

    func validate() {
        do {
            let result = try Manifest.parse(text)
            entryLines = result.entryLines
            let manifest = result.manifest
            let summary = "\(manifest.apps.count) app\(manifest.apps.count == 1 ? "" : "s"), "
                + "\(manifest.browsers.count) browser\(manifest.browsers.count == 1 ? "" : "s")"
            let changes = originalManifest.map { manifest.changes(from: $0) } ?? []
            check = .valid(summary: summary, changes: changes, issues: result.issues)
        } catch let error as ManifestError {
            if case let .yaml(yamlError) = error {
                check = .invalid(line: yamlError.line, message: yamlError.message)
            } else {
                check = .invalid(line: nil, message: error.description)
            }
        } catch {
            check = .invalid(line: nil, message: error.localizedDescription)
        }
    }

    // MARK: Navigation

    func jump(to line: Int) {
        jumpToken += 1
        jump = Jump(line: line, token: jumpToken)
    }

    /// `apps/<id>` or `browsers/<id>`; waits for the manifest to load if needed.
    func jump(toEntry key: String) {
        guard phase == .ready else {
            pendingEntry = key
            return
        }
        pendingEntry = nil
        if let line = entryLines[key] { jump(to: line) }
    }

    /// The line an issue points at: entry issues carry "line N" in their path.
    static func line(of issue: ManifestIssue) -> Int? {
        guard let range = issue.path.range(of: #"line (\d+)"#, options: .regularExpression) else { return nil }
        return Int(issue.path[range].dropFirst("line ".count))
    }

    // MARK: Saving

    func revert() {
        text = original
        errorMessage = nil
    }

    var defaultCommitMessage: String {
        guard case let .valid(_, changes, _) = check, !changes.isEmpty else { return "Update manifest from Tideline" }
        let listed = changes.prefix(3).joined(separator: ", ")
        let more = changes.count > 3 ? ", and \(changes.count - 3) more" : ""
        return "Manifest: \(listed)\(more)"
    }

    @discardableResult
    func save() async -> Bool {
        guard let target, let source, isValid, canSave, hasChanges, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        notice = nil

        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let saved = text
            let result = try await ManifestDocument.save(
                saved, to: target, sha: sha, message: message.isEmpty ? defaultCommitMessage : message
            )
            sha = result.sha ?? sha
            originalManifest = try? Manifest.parse(saved).manifest
            original = saved
            commitMessage = ""
            validate()
            apps.manifestEdited(saved, source: source)
            notice = result.commit.map { "Saved as commit \($0)." } ?? "Saved."
            Log.apps.info("Manifest saved to \(target.label, privacy: .public)")
            return true
        } catch ManifestDocument.DocumentError.conflict {
            showConflict = true
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

// MARK: - Window

@MainActor
final class ManifestEditorWindowController: NSWindowController, NSWindowDelegate {
    let model: ManifestEditorModel

    init(apps: AppsModule) {
        model = ManifestEditorModel(apps: apps)
        let host = NSHostingController(rootView: ManifestEditorView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = "Edit Manifest"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 820, height: 700))
        window.contentMinSize = NSSize(width: 560, height: 400)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TidelineManifestEditor")
        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName("TidelineManifestEditor") { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Opens the editor, reloading unless there are unsaved edits, and
    /// optionally scrolls to one entry.
    func show(entry: String?) {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if !model.hasChanges && !model.isSaving {
            Task { await model.load() }
        }
        if let entry { model.jump(toEntry: entry) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Save your changes to the manifest?"
        alert.informativeText = model.isValid
            ? "They have not been saved yet."
            : "They do not parse yet, so they cannot be saved. Closing discards them."
        if model.isValid && model.canSave { alert.addButton(withTitle: "Save") }
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        let buttons = alert.buttons.map(\.title)
        let chosen = buttons[response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue]
        switch chosen {
        case "Save":
            Task {
                if await model.save() { sender.close() }
            }
            return false
        case "Discard Changes":
            model.revert()
            return true
        default:
            return false
        }
    }
}

// MARK: - View

struct ManifestEditorView: View {
    @ObservedObject var model: ManifestEditorModel
    @ViewState private var showIssues = false
    @ViewState private var confirmErrors = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            statusBar
            Divider()
            saveBar
        }
        .frame(minWidth: 560, minHeight: 400)
        .alert("The manifest changed on GitHub", isPresented: $model.showConflict) {
            Button("Copy My Edits, Then Reload") { Task { await model.reload(copyingEdits: true) } }
            Button("Reload and Discard My Edits", role: .destructive) { Task { await model.reload(copyingEdits: false) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Someone saved a newer version after you opened it. Saving now would overwrite their change, so reload first; you can paste your edits back in.")
        }
        .confirmationDialog("Some entries have errors", isPresented: $confirmErrors) {
            Button("Save Anyway") { Task { await model.save() } }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("\(model.entryErrors.count) entr\(model.entryErrors.count == 1 ? "y is" : "ies are") invalid and will be skipped on every Mac until fixed.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: model.isGitHub ? "chevron.left.forwardslash.chevron.right" : "doc.text")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.target?.label ?? "Manifest").font(.callout.weight(.medium)).lineLimit(1)
                if let status = model.writeStatus {
                    Text(status).font(.caption).foregroundStyle(model.canSave ? Color.secondary : Color.orange)
                }
            }
            Spacer()
            if case let .github(file) = model.target {
                Button("Open on GitHub") { NSWorkspace.shared.open(file.webURL) }
            } else if case let .file(url) = model.target {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button {
                Task { await model.reload(copyingEdits: false) }
            } label: { Image(systemName: "arrow.clockwise") }
                .help("Reload from the source")
                .disabled(model.hasChanges || model.isSaving)
        }
        .controlSize(.small)
        .padding(10)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading the manifest…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(message).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 420)
                Button("Try Again") { Task { await model.load() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            CodeTextView(text: $model.text, cursorLine: $model.cursorLine, jump: model.jump)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            switch model.check {
            case let .valid(summary, changes, issues):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(summary).font(.caption)
                if !changes.isEmpty {
                    Text("· " + changes.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.blue).lineLimit(1).truncationMode(.tail)
                        .help(changes.joined(separator: "\n"))
                }
                if !issues.isEmpty {
                    Button("\(issues.count) issue\(issues.count == 1 ? "" : "s")") { showIssues.toggle() }
                        .buttonStyle(.link).font(.caption)
                        .popover(isPresented: $showIssues) { issueList(issues) }
                }
            case let .invalid(line, message):
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                if let line {
                    Button("Line \(line): \(message)") { model.jump(to: line) }
                        .buttonStyle(.link).font(.caption).foregroundStyle(.red)
                } else {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            Text("Ln \(model.cursorLine)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func issueList(_ issues: [ManifestIssue]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                    Button {
                        if let line = ManifestEditorModel.line(of: issue) { model.jump(to: line) }
                        showIssues = false
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.severity == .error ? .red : .orange)
                            VStack(alignment: .leading) {
                                Text(issue.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text(issue.message).font(.callout)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .frame(width: 460, height: 240)
    }

    private var saveBar: some View {
        HStack(spacing: 10) {
            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
            } else if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(.green)
            }
            Spacer()
            if model.isGitHub {
                TextField(model.defaultCommitMessage, text: $model.commitMessage)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                    .help("Commit message; leave empty to use the summary shown")
            }
            Button("Revert") { model.revert() }
                .disabled(!model.hasChanges || model.isSaving)
            Button(model.isSaving ? "Saving…" : (model.isGitHub ? "Commit" : "Save")) {
                if model.entryErrors.isEmpty {
                    Task { await model.save() }
                } else {
                    confirmErrors = true
                }
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!model.hasChanges || !model.isValid || !model.canSave || model.isSaving)
        }
        .controlSize(.small)
        .padding(10)
    }
}

// MARK: - Text view

/// A plain-text editor for YAML: monospaced, with every "smart" substitution
/// off (a curly quote or an en dash silently changes what YAML reads), Tab
/// typing two spaces (YAML forbids tabs), and Return keeping the indentation.
struct CodeTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var cursorLine: Int
    let jump: ManifestEditorModel.Jump?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.string = text
        textView.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
        if let jump, jump.token != context.coordinator.lastJump {
            context.coordinator.lastJump = jump.token
            DispatchQueue.main.async { Self.select(line: jump.line, in: textView) }
        }
    }

    static func select(line: Int, in textView: NSTextView) {
        let string = textView.string as NSString
        var location = 0, current = 1
        while current < line, location < string.length {
            location = NSMaxRange(string.lineRange(for: NSRange(location: location, length: 0)))
            current += 1
        }
        var range = string.lineRange(for: NSRange(location: min(location, string.length), length: 0))
        if range.length > 0, string.character(at: NSMaxRange(range) - 1) == 0x0A { range.length -= 1 }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.showFindIndicator(for: range)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextView
        var lastJump = 0

        init(_ parent: CodeTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let string = textView.string as NSString
            let location = min(textView.selectedRange().location, string.length)
            let value = string.substring(to: location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            DispatchQueue.main.async { [weak self] in
                if self?.parent.cursorLine != value { self?.parent.cursorLine = value }
            }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertTab(_:)) {
                textView.insertText("  ", replacementRange: textView.selectedRange())
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let string = textView.string as NSString
                let caret = textView.selectedRange().location
                let lineRange = string.lineRange(for: NSRange(location: min(caret, string.length), length: 0))
                let line = string.substring(with: NSRange(location: lineRange.location, length: caret - lineRange.location))
                var indent = String(line.prefix { $0 == " " })
                // After `key:` or a bare `-`, the next line goes one level deeper.
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasSuffix(":") || trimmed == "-" { indent += "  " }
                // After `- key: value`, line up with the key rather than the dash.
                else if trimmed.hasPrefix("- "), trimmed.contains(": ") || trimmed.hasSuffix(":") { indent += "  " }
                textView.insertText("\n" + indent, replacementRange: textView.selectedRange())
                return true
            }
            return false
        }
    }
}
