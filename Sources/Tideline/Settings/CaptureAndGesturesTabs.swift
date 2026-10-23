import AppKit
import SwiftUI

// MARK: - Capture

struct CaptureTab: View {
    let delegate: AppDelegate
    @EnvironmentObject private var appSettings: AppSettings
    @State private var saveFolder = CapturePreferences.shared.saveDirectory
    @State private var format = CapturePreferences.shared.imageFormat
    @State private var autoSave = CapturePreferences.shared.autoSaveEveryCapture
    @State private var copyOnSave = CapturePreferences.shared.copyToClipboardOnSave
    @State private var magnifier = CapturePreferences.shared.showMagnifier
    @State private var shortcut = CapturePreferences.shared.captureHotKey

    private var prefs: CapturePreferences { .shared }

    var body: some View {
        Form {
            Section {
                LabeledContent("Shortcut") {
                    HStack {
                        HotKeyField(combo: $shortcut) { combo in
                            prefs.captureHotKey = combo
                            delegate.captureShortcutChanged()
                        }
                        .frame(width: 160, height: 24)
                        Button("Restore Default") {
                            prefs.captureHotKey = .defaultCapture
                            shortcut = .defaultCapture
                            delegate.captureShortcutChanged()
                        }
                        .controlSize(.small)
                    }
                }
                if delegate.capture.isRunning && !delegate.capture.hotKeyRegistered {
                    Text("Another app has claimed \(shortcut.displayString). Pick a different shortcut, or quit that app.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Button("Capture Now") { delegate.capture.beginCapture() }
            } header: {
                Text("Region capture")
            } footer: {
                Text("Drag to select; Shift-drag for a square; ⌘A for the whole display; Esc to cancel.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Saving") {
                LabeledContent("Save to") {
                    HStack {
                        Text(saveFolder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder).controlSize(.small)
                    }
                }
                Picker("Format", selection: $format) {
                    ForEach(ImageFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .onChange(of: format) { _, value in prefs.imageFormat = value }
                Toggle("Save every capture to that folder automatically", isOn: $autoSave)
                    .onChange(of: autoSave) { _, value in prefs.autoSaveEveryCapture = value }
                Toggle("Also copy to the clipboard when saving", isOn: $copyOnSave)
                    .onChange(of: copyOnSave) { _, value in prefs.copyToClipboardOnSave = value }
            }

            Section("Selecting") {
                Toggle("Show the pixel magnifier", isOn: $magnifier)
                    .onChange(of: magnifier) { _, value in prefs.showMagnifier = value }
            }
        }
        .formStyle(.grouped)
        .disabled(!appSettings.isEnabled(.capture))
        .overlay(alignment: .top) { DisabledBanner(module: .capture) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = saveFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        prefs.saveDirectory = url
        saveFolder = url
    }
}

/// Glimpse's shortcut recorder, hosted in SwiftUI.
struct HotKeyField: NSViewRepresentable {
    @Binding var combo: KeyCombo
    let onChange: (KeyCombo) -> Void

    func makeNSView(context: Context) -> HotKeyRecorderView {
        let view = HotKeyRecorderView(combo: combo)
        view.onChange = { combo in
            self.combo = combo
            onChange(combo)
        }
        return view
    }

    func updateNSView(_ view: HotKeyRecorderView, context: Context) {
        if view.combo != combo { view.combo = combo }
    }
}

// MARK: - Trackpad Edges

struct GesturesTab: View {
    let delegate: AppDelegate
    @EnvironmentObject private var appSettings: AppSettings
    @State private var revision = 0

    private var settings: GestureSettings { .shared }

    var body: some View {
        Form {
            Section {
                ForEach(GesturesModule.gestureSummary(), id: \.self) { line in
                    Text(line).font(.callout)
                }
                .id(revision)
                if !Permission.accessibility.isGranted {
                    HStack {
                        Text("Without Accessibility access, only the direct backend works and the system volume HUD does not appear.")
                            .font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button("Grant…") { Permission.accessibility.request() }
                    }
                }
            } header: {
                Text("Hold a modifier, then slide one finger along the edge of the trackpad")
            }

            Section("Gestures") {
                Picker("Volume / brightness modifier", selection: bind(\.primaryModifier)) {
                    ForEach(ModifierCombo.choices, id: \.raw) { combo in
                        Text(combo.title).tag(combo)
                            .disabled(settings.secondaryEnabled && combo == settings.secondaryModifier)
                    }
                }
                Picker("Keyboard backlight modifier", selection: Binding(
                    get: { settings.secondaryEnabled ? settings.secondaryModifier : ModifierCombo.none },
                    set: { combo in
                        if combo.isEmpty {
                            settings.secondaryEnabled = false
                        } else {
                            settings.secondaryModifier = combo
                            settings.secondaryEnabled = true
                        }
                        changed()
                    }
                )) {
                    Text("Off").tag(ModifierCombo.none)
                    ForEach(ModifierCombo.choices.filter { !$0.isEmpty }, id: \.raw) { combo in
                        Text(combo.title).tag(combo).disabled(combo == settings.primaryModifier)
                    }
                }
                Picker("Edge width", selection: bind(\.edgeWidth)) {
                    Text("Narrow (7 mm)").tag(0.05)
                    Text("Medium (11 mm)").tag(0.08)
                    Text("Wide (17 mm)").tag(0.12)
                    Text("Very wide (26 mm)").tag(0.18)
                }
                Picker("Sensitivity", selection: bind(\.ticksPerSwipe)) {
                    ForEach([8, 12, 16, 24, 32], id: \.self) { Text("\($0) steps per full slide").tag($0) }
                }
                Toggle("Fine control (quarter steps)", isOn: bind(\.fineControl))
                Toggle("Swap sides", isOn: bind(\.swapSides))
                Toggle("Bottom quarter only", isOn: bind(\.bottomOnly))
                Toggle("Invert direction", isOn: bind(\.invertDirection))
            }

            Section("Behaviour") {
                Toggle("Ignore gestures while typing", isOn: bind(\.ignoreWhileTyping))
                Toggle("Freeze the pointer while adjusting", isOn: bind(\.freezeCursor))
                Toggle("Haptic feedback", isOn: bind(\.haptics))
                Toggle("Three-finger tap = middle click", isOn: bind(\.middleClick))
                Picker("How changes are applied", selection: bind(\.backendMode)) {
                    ForEach(BackendMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                HStack {
                    Text(probeSummary).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Re-test Media Keys") { SystemControls.probeMediaKeys { changed() } }
                        .controlSize(.small)
                }
                if KeyboardBacklight.isAvailable && !KeyboardBacklight.autoBrightnessEnabled {
                    HStack {
                        Text("Keyboard auto-brightness is off, so manual levels stick.").font(.caption)
                        Spacer()
                        Button("Re-enable") { KeyboardBacklight.restoreAutoBrightness(); changed() }
                            .controlSize(.small)
                    }
                }
            }

            Section("Diagnostics") {
                HStack {
                    Text(GestureDiagnostics.path.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([GestureDiagnostics.path]) }
                        .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(!appSettings.isEnabled(.gestures))
        .overlay(alignment: .top) { DisabledBanner(module: .gestures) }
    }

    private var probeSummary: String {
        switch SystemControls.mediaKeyResults[.displayBrightness] {
        case .some(true): return "Automatic: media keys work for brightness on this Mac."
        case .some(false): return "Automatic: brightness uses the direct API on this Mac."
        case .none: return "Automatic: not measured yet."
        }
    }

    private func bind<Value>(_ keyPath: ReferenceWritableKeyPath<GestureSettings, Value>) -> Binding<Value> {
        Binding(
            get: { _ = revision; return settings[keyPath: keyPath] },
            set: { settings[keyPath: keyPath] = $0; changed() }
        )
    }

    private func changed() {
        delegate.gestures.settingsChanged()
        revision += 1
    }
}

extension ModifierCombo: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(raw) }
}

/// Shown over a tab whose module is switched off in General.
struct DisabledBanner: View {
    let module: Module
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if !settings.isEnabled(module) {
            HStack {
                Image(systemName: "pause.circle")
                Text("\(module.title) is switched off.")
                Button("Turn On") { settings.setEnabled(module, true) }
                    .controlSize(.small)
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 8)
        }
    }
}
