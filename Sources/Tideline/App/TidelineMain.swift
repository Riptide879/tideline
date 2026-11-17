import AppKit
import TidelineCore

/// Tideline is a menu-bar agent: no Dock icon, no windows at launch.
/// `LSUIElement` in the Info.plist covers this too; setting the policy here
/// keeps behaviour the same when the binary is run outside its bundle.
@main
enum TidelineMain {
    @MainActor
    static func main() {
        if CommandLineTool.runIfRequested() { return }
        // Before anything reads a setting: on a Mac that ran SuperApp, its
        // settings and files become Tideline's.
        SuperAppMigration.migrateData()
        // App Manager became opt-in; a Mac that ran Tideline before keeps it.
        OptInDefaults.settle(.standard, domain: Bundle.main.bundleIdentifier ?? "com.gregg.tideline",
                             ranBefore: UserDefaults.standard.bool(forKey: "app.onboarded")
                                 || SuperAppMigration.isPending
                                 || FileManager.default.fileExists(atPath: Paths.manifestMetadata.path))

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        // NSApplication holds its delegate weakly.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
