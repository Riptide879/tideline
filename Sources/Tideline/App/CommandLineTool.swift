import AppKit
import TidelineCore

/// Developer commands, run from Terminal against the app's binary:
///
///     Tideline.app/Contents/MacOS/Tideline --plan [manifest.yaml]
///     Tideline.app/Contents/MacOS/Tideline --fetch [url]
///     Tideline.app/Contents/MacOS/Tideline --edit-check [url]
///     Tideline.app/Contents/MacOS/Tideline --save-manifest <file> [url] [--sha <blob sha>]
///     Tideline.app/Contents/MacOS/Tideline --add-mas <App Store ID or link>...
///     Tideline.app/Contents/MacOS/Tideline --catalog <search terms>
///     Tideline.app/Contents/MacOS/Tideline --add-homebrew
///     Tideline.app/Contents/MacOS/Tideline --uninstall-plan
///     Tideline.app/Contents/MacOS/Tideline --routines [manifest.yaml]
///     Tideline.app/Contents/MacOS/Tideline --set-routines <file with a routines: section>
///     Tideline.app/Contents/MacOS/Tideline --run-routine <name or id> [manifest.yaml]
///     Tideline.app/Contents/MacOS/Tideline --install-to <folder> <id> [manifest.yaml]
///     Tideline.app/Contents/MacOS/Tideline --build-launcher <folder> <bundle id> <name> [icon]
///
/// `--plan` changes nothing: it reports what an App Manager sync would do,
/// resolves each GitHub source to the file it would download, and checks that
/// installed apps are still signed by the team the manifest pins.
/// `--install-to` runs the real download, unpack and verification pipeline
/// but places the app in a scratch folder instead of /Applications.
enum CommandLineTool {
    static func runIfRequested() -> Bool {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first, command.hasPrefix("--") else { return false }
        let finished = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        Task.detached {
            do {
                switch command {
                case "--plan": try await plan(manifestPath: args.dropFirst().first)
                case "--fetch": try await fetch(args.dropFirst().first)
                case "--edit-check": try await editCheck(args.dropFirst().first)
                case "--save-manifest" where args.count >= 2: try await saveManifest(Array(args.dropFirst()))
                case "--add-mas" where args.count >= 2: try await addAppStoreApps(Array(args.dropFirst()))
                case "--add-homebrew": try await addHomebrew()
                case "--uninstall-plan":
                    // What Settings → General → Uninstall would remove here; removes nothing.
                    Uninstaller.plan(launcherFolder: BrowserSettings.shared.launcherFolder).forEach { print("• \($0)") }
                case "--routines": try await routines(manifestPath: args.dropFirst().first)
                case "--set-routines" where args.count >= 2: try await setRoutines(from: args[1])
                case "--run-routine" where args.count >= 2: try await runRoutine(args[1], manifestPath: args.dropFirst(2).first)
                case "--catalog" where args.count >= 2: try await catalogSearch(args.dropFirst().joined(separator: " "))
                case "--install-to" where args.count >= 3:
                    try await install(id: args[2], into: URL(fileURLWithPath: args[1]), manifestPath: args.dropFirst(3).first)
                case "--build-launcher" where args.count >= 4:
                    // Any icon the Browsers tab accepts: .icns, an image, or an app.
                    var icon: URL?
                    if args.count >= 5 {
                        icon = FileManager.default.temporaryDirectory.appendingPathComponent("tideline-cli-icon.icns")
                        try IconStore.writeICNS(from: URL(fileURLWithPath: args[4]), to: icon!)
                    }
                    let url = try await LauncherBuilder.build(browserName: args[3], bundleID: args[2], icon: icon,
                                                              in: URL(fileURLWithPath: args[1]))
                    print("built \(url.path)")
                default:
                    print("usage: Tideline --plan [manifest.yaml] | --fetch [url] | --edit-check [url] | --save-manifest <file> [url] [--sha SHA] | --add-mas <id>... | --add-homebrew | --uninstall-plan | --routines [manifest.yaml] | --set-routines <file> | --run-routine <name> [manifest.yaml] | --catalog <terms> | --install-to <folder> <id> [manifest.yaml] | --build-launcher <folder> <bundle id> <name> [icon]")
                    status = 2
                }
            } catch {
                print("error: \(error.localizedDescription)")
                status = 1
            }
            finished.signal()
        }
        // The main thread keeps the run loop turning for anything that needs it.
        while finished.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        exit(status)
    }

    private static func loadManifest(_ path: String?) throws -> (Manifest, [ManifestIssue], String) {
        let url: URL
        if let path {
            url = URL(fileURLWithPath: path)
        } else if let bundled = Bundle.main.url(forResource: "manifest", withExtension: "yaml") {
            url = bundled
        } else {
            throw CocoaError(.fileNoSuchFile)
        }
        let result = try Manifest.parse(String(contentsOf: url, encoding: .utf8))
        return (result.manifest, result.issues, url.path)
    }

    // MARK: --routines

    /// What each routine would do on this Mac, without doing it: which app
    /// every name finds, and which are missing here.
    @MainActor
    private static func routines(manifestPath: String?) async throws {
        let manifest: Manifest
        if let manifestPath {
            manifest = try loadManifest(manifestPath).0
        } else {
            guard let source = AppsSettings.shared.manifestSource else { throw URLError(.badURL) }
            manifest = try Manifest.parse(try await ManifestDocument.load(from: source).text).manifest
        }
        if manifest.routines.isEmpty { print("no routines") }
        for routine in manifest.routines {
            print("\(routine.name)  \(routine.link.absoluteString)")
            for (app, action) in routine.steps {
                let found = AppFinder.url(for: app)
                print("  \(action.title.padding(toLength: 12, withPad: " ", startingAt: 0))\(app)\(found.map { " → \($0.path)" } ?? "  ✗ not on this Mac")")
            }
            if let browser = routine.browser { print("  browser     \(browser)") }
            if let github = routine.github { print("  github      \(github)") }
            if let shortcut = routine.shortcut { print("  shortcut    \(shortcut)") }
        }
    }

    /// Runs one routine for real, as the menu would: from a file, or from the
    /// manifest this Mac last synced.
    @MainActor
    private static func runRoutine(_ name: String, manifestPath: String?) async throws {
        let apps = AppsModule()
        let manifest: Manifest?
        if let manifestPath {
            manifest = try loadManifest(manifestPath).0
        } else {
            apps.store.loadLocal()
            manifest = apps.store.manifest
        }
        let module = RoutinesModule(apps: apps, browsers: BrowsersModule(), git: GitAccountsModule())
        let key = Manifest.slug(name)
        guard let routine = manifest?.routines.first(where: { $0.id == key || Manifest.slug($0.name) == key }) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "No routine named '\(name)'"])
        }
        print(await module.run(routine))
    }

    /// Replaces the manifest's routines with those in a file, as the Routines
    /// tab's Save does.
    private static func setRoutines(from path: String) async throws {
        guard let source = AppsSettings.shared.manifestSource else { throw URLError(.badURL) }
        let parsed = try Manifest.parse(String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8))
        if let problem = parsed.issues.first(where: { $0.severity == .error }) { throw ManifestError.structure(problem.description) }
        let routines = parsed.manifest.routines
        _ = try await ManifestDocument.modify(source: source, message: "Update routines: \(routines.map(\.name).joined(separator: ", "))") {
            try ManifestWriter.replacingRoutines(routines, in: $0)
        }
        print("saved \(routines.count) routine\(routines.count == 1 ? "" : "s") to \(source.absoluteString)")
    }

    // MARK: --plan

    private static func plan(manifestPath: String?) async throws {
        let (manifest, issues, path) = try loadManifest(manifestPath)
        print("manifest: \(path)")
        issues.forEach { print("  \($0)") }
        let autoInstall = AppsSettings.shared.autoInstall && (manifest.settings.autoInstall ?? true)
        print("automatic installs: \(autoInstall ? "on" : "off")\n")

        let index = AppLocator.indexApplicationFolders()
        for (section, entries) in [("apps", manifest.apps), ("browsers", manifest.browsers.map(\.app))] {
            print("\(section):")
            for entry in entries {
                let installed = AppLocator.find(entry, folderIndex: index)
                switch Inventory.status(of: entry, installed: installed) {
                case let .installed(app):
                    print("  ✓ \(entry.name)\(app.version.map { " \($0)" } ?? "") — \(app.path)\(try await teamDrift(entry, app))")
                case let .outdated(app, required):
                    print("  ↑ \(entry.name) \(app.version ?? "?") < \(required) — would update")
                case .missing:
                    if !entry.autoInstall {
                        print("  · \(entry.name) — optional, not installed")
                    } else if let blocker = Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: autoInstall) {
                        print("  ✗ \(entry.name) — missing; waits for a click: \(blocker.description)")
                    } else {
                        print("  ✗ \(entry.name) — missing; would install")
                    }
                    if entry.sources.isEmpty, section == "browsers" { continue }
                    for source in entry.sources { print("      \(try await resolve(source))") }
                }
            }
            print("")
        }
    }

    /// An installed app whose signing team no longer matches the pin is worth
    /// knowing about: either the manifest is wrong, or the app is not what it was.
    private static func teamDrift(_ entry: AppEntry, _ app: InstalledApp) async throws -> String {
        // A pin applies to an app's own signature; a tool found by path (such as
        // brew, a script) is checked through its installer package instead.
        guard let expected = entry.teamID, app.path.hasSuffix(".app") else { return "" }
        let team = await CodeSignature.info(of: URL(fileURLWithPath: app.path)).teamID
        return team == expected ? "" : "  ⚠︎ signed by \(team ?? "no team"), manifest pins \(expected)"
    }

    private static func resolve(_ source: InstallSource) async throws -> String {
        switch source {
        case let .github(repo, pattern, tag):
            let release: GitHubRelease
            do {
                release = try await GitHubReleases.fetch(repo: repo, tag: tag)
            } catch {
                return "\(source): \(error.localizedDescription)"
            }
            guard let asset = AssetSelector.select(from: release.assets, pattern: pattern) else {
                return "\(source) \(release.tagName): no asset matches \(pattern ?? "the heuristics")"
            }
            return "\(source) \(release.tagName) → \(asset.browserDownloadURL.absoluteString)"
        case let .url(url, sha):
            return "\(source) → \(url.absoluteString)\(sha == nil ? "" : " (sha256 pinned)")"
        case let .brew(cask):
            return "\(source) → brew install --cask \(cask)\(Homebrew.executable == nil ? " (Homebrew not installed)" : "")"
        case let .mas(id):
            return "\(source) → \(InstallSource.appStoreURL(id: id).absoluteString)"
        }
    }

    // MARK: --fetch

    /// Fetches the configured manifest source (or `url`) the way a sync does,
    /// credentials included, and reports what came back. Writes nothing.
    private static func fetch(_ text: String?) async throws {
        guard let url = text.map(ManifestLocation.parse) ?? AppsSettings.shared.manifestSource else {
            throw URLError(.badURL)
        }
        var request = ManifestStore.request(for: url)
        let auth = await GitHubAuth.authorize(&request)
        print("source: \(url.absoluteString)")
        print("fetched from: \(request.url?.absoluteString ?? "")")
        print("credential: \(auth?.label ?? "none")")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        print("HTTP \(status), \(data.count) bytes")
        guard status == 200 || url.isFileURL else { return }
        let result = try Manifest.parse(String(decoding: data, as: UTF8.self))
        print("\(result.manifest.apps.count) apps, \(result.manifest.browsers.count) browsers, \(result.issues.count) issues")
        result.issues.forEach { print("  \($0)") }
    }

    // MARK: --edit-check, --save-manifest

    /// What the editor would see: where saving goes, whether this Mac's
    /// credential may write there, and whether the current file parses.
    private static func editCheck(_ text: String?) async throws {
        guard let source = text.map(ManifestLocation.parse) ?? AppsSettings.shared.manifestSource else { throw URLError(.badURL) }
        let loaded = try await ManifestDocument.load(from: source)
        print("target: \(loaded.target.label)")
        print("version: \(loaded.sha ?? "n/a (not on GitHub)")")
        switch loaded.target {
        case let .github(file):
            let writable = await ManifestDocument.canWrite(file)
            print("can save: \(writable.map { $0 ? "yes" : "no" } ?? "unknown")")
        case let .file(url):
            print("can save: \(FileManager.default.isWritableFile(atPath: url.path) ? "yes" : "no")")
        case .readOnly:
            print("can save: no (read-only source)")
        }
        let result = try Manifest.parse(loaded.text)
        print("parses: \(result.manifest.apps.count) apps, \(result.manifest.browsers.count) browsers, \(result.issues.count) issues")
    }

    /// Saves a file's contents to the manifest source, as the editor's Save
    /// does. `--sha` overrides the version the save claims to be based on.
    private static func saveManifest(_ args: [String]) async throws {
        var rest = args
        var sha: String?
        if let flag = rest.firstIndex(of: "--sha"), flag + 1 < rest.count {
            sha = rest[flag + 1]
            rest.removeSubrange(flag...(flag + 1))
        }
        let text = try String(contentsOf: URL(fileURLWithPath: rest[0]), encoding: .utf8)
        _ = try Manifest.parse(text) // never save something that does not parse
        guard let source = rest.dropFirst().first.map(ManifestLocation.parse) ?? AppsSettings.shared.manifestSource else {
            throw URLError(.badURL)
        }
        let target = ManifestDocument.target(for: source)
        if sha == nil, case .github = target { sha = try await ManifestDocument.load(from: source).sha }
        let result = try await ManifestDocument.save(text, to: target, sha: sha, message: "Update manifest from Tideline")
        print("saved to \(target.label)" + (result.commit.map { " as commit \($0)" } ?? ""))
    }

    // MARK: --add-mas

    /// Adds App Store apps to the manifest, as Add Apps does, in one change.
    /// Apps already listed are skipped.
    private static func addAppStoreApps(_ arguments: [String]) async throws {
        guard let source = AppsSettings.shared.manifestSource else { throw URLError(.badURL) }
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        var drafts: [EntryDraft] = []
        for argument in arguments {
            guard let id = Manifest.appStoreID(from: argument) else { throw CocoaError(.formatting, userInfo: [NSLocalizedDescriptionKey: "'\(argument)' is not an App Store ID"]) }
            let (data, _) = try await URLSession.shared.data(from: AppStoreSearch.lookupURL(id: id, country: country))
            guard let app = try JSONDecoder().decode(AppStoreSearch.Response.self, from: data).results.first else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "The App Store has no Mac app \(id) in the \(country.uppercased()) store"])
            }
            drafts.append(EntryDraft(appStore: app))
        }

        var added: [String] = []
        let names = drafts.map(\.name).joined(separator: ", ")
        _ = try await ManifestDocument.modify(source: source, message: "Add \(names) from the App Store") { text in
            var text = text
            added = []
            for draft in drafts {
                let listed = try Manifest.parse(text).manifest.allEntries.contains { entry in
                    entry.sources.contains(where: { $0.appStoreID != nil && draft.sources.contains($0) })
                        || entry.bundleIDs.contains { id in draft.bundleIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame } }
                }
                if listed { print("already listed: \(draft.name)"); continue }
                text = try ManifestWriter.adding(draft, to: text).text
                added.append(draft.name)
            }
            return text
        }
        print(added.isEmpty ? "nothing to add" : "added \(added.joined(separator: ", ")) to \(ManifestDocument.target(for: source).label)")
    }

    // MARK: --add-homebrew

    /// Puts Homebrew at the top of the manifest's apps, unless something in
    /// it already installs Homebrew.
    private static func addHomebrew() async throws {
        guard let source = AppsSettings.shared.manifestSource else { throw URLError(.badURL) }
        var added = false
        _ = try await ManifestDocument.modify(source: source, message: "Add Homebrew to the manifest") { text in
            if try Manifest.parse(text).manifest.allEntries.contains(where: \.providesHomebrew) { added = false; return text }
            added = true
            return try ManifestWriter.adding(.homebrew, to: text, atTop: true).text
        }
        print(added ? "added Homebrew to \(ManifestDocument.target(for: source).label)" : "the manifest already installs Homebrew")
    }

    // MARK: --catalog

    /// What Add Apps would show, and the entry each top result would add.
    /// Uses the Homebrew catalog Add Apps has cached, so open it once first.
    private static func catalogSearch(_ term: String) async throws {
        let file = Paths.support.appendingPathComponent("Catalog/cask.json")
        let casks = try CaskCatalog.parse(Data(contentsOf: file))
        print("Homebrew (\(casks.count) casks):")
        for cask in CaskCatalog.search(casks, for: term, limit: 3) {
            print("  \(cask.token): \(cask.name) — \(cask.summary ?? "")")
            print(ManifestWriter.entryYAML(EntryDraft(cask: cask), indent: "      "))
        }
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        let (data, _) = try await URLSession.shared.data(from: AppStoreSearch.searchURL(term: term, country: country, limit: 3))
        print("App Store:")
        for app in try JSONDecoder().decode(AppStoreSearch.Response.self, from: data).results where app.bundleId != nil {
            print("  \(app.trackId): \(app.trackName) — \(app.sellerName ?? "")")
            print(ManifestWriter.entryYAML(EntryDraft(appStore: app), indent: "      "))
        }
    }

    // MARK: --install-to

    private static func install(id: String, into folder: URL, manifestPath: String?) async throws {
        let (manifest, _, _) = try loadManifest(manifestPath)
        guard let entry = manifest.allEntries.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "No entry with id '\(id)'"])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lastPhase = ""
        let installer = Installer(entry: entry, allowAdminPrompt: false, replaceExisting: true,
                                  destinationFolder: folder) { phase in
            // Progress arrives often; print each kind of phase once.
            let label = phase.label.hasPrefix("Downloading") ? "Downloading…" : phase.label
            if label != lastPhase { print("  \(label)") }
            lastPhase = label
        }
        let report = try await installer.run()
        print("installed \(entry.name) \(report.version ?? "") from \(report.source) → \(report.url.path)")
    }
}
