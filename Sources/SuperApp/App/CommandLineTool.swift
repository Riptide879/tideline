import AppKit
import SuperAppCore

/// Developer commands, run from Terminal against the app's binary:
///
///     SuperApp.app/Contents/MacOS/SuperApp --plan [manifest.yaml]
///     SuperApp.app/Contents/MacOS/SuperApp --fetch [url]
///     SuperApp.app/Contents/MacOS/SuperApp --install-to <folder> <id> [manifest.yaml]
///     SuperApp.app/Contents/MacOS/SuperApp --build-launcher <folder> <bundle id> <name> [icon]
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
                case "--install-to" where args.count >= 3:
                    try await install(id: args[2], into: URL(fileURLWithPath: args[1]), manifestPath: args.dropFirst(3).first)
                case "--build-launcher" where args.count >= 4:
                    // Any icon the Browsers tab accepts: .icns, an image, or an app.
                    var icon: URL?
                    if args.count >= 5 {
                        icon = FileManager.default.temporaryDirectory.appendingPathComponent("superapp-cli-icon.icns")
                        try IconStore.writeICNS(from: URL(fileURLWithPath: args[4]), to: icon!)
                    }
                    let url = try await LauncherBuilder.build(browserName: args[3], bundleID: args[2], icon: icon,
                                                              in: URL(fileURLWithPath: args[1]))
                    print("built \(url.path)")
                default:
                    print("usage: SuperApp --plan [manifest.yaml] | --fetch [url] | --install-to <folder> <id> [manifest.yaml] | --build-launcher <folder> <bundle id> <name> [icon]")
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
                    print("  ✓ \(entry.name) \(app.version ?? "") — \(app.path)\(try await teamDrift(entry, app))")
                case let .outdated(app, required):
                    print("  ↑ \(entry.name) \(app.version ?? "?") < \(required) — would update")
                case .missing:
                    if !entry.autoInstall {
                        print("  · \(entry.name) — optional, not installed")
                    } else if let blocker = Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: autoInstall) {
                        print("  ✗ \(entry.name) — missing; waits for a click: \(blocker)")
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
        guard let expected = entry.teamID else { return "" }
        let details = try await ProcessRunner.run("/usr/bin/codesign", ["-dv", app.path], check: false)
        let team = details.output.split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }
            .map { String($0.dropFirst("TeamIdentifier=".count)) }
        return team == expected ? "" : "  ⚠︎ signed by \(team ?? "no team"), manifest pins \(expected)"
    }

    private static func resolve(_ source: InstallSource) async throws -> String {
        switch source {
        case let .github(repo, pattern, tag):
            var request = URLRequest(url: GitHubRelease.apiURL(repo: repo, tag: tag))
            request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
            // Signed-in API calls get 5,000 an hour instead of 60, and can see
            // private repositories. Release downloads themselves carry no token.
            await GitHubAuth.authorize(&request)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                return "\(source): HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard let asset = AssetSelector.select(from: release.assets, pattern: pattern) else {
                return "\(source) \(release.tagName): no asset matches \(pattern ?? "the heuristics")"
            }
            return "\(source) \(release.tagName) → \(asset.browserDownloadURL.absoluteString)"
        case let .url(url, sha):
            return "\(source) → \(url.absoluteString)\(sha == nil ? "" : " (sha256 pinned)")"
        case let .brew(cask):
            return "\(source) → brew install --cask \(cask)\(Homebrew.executable == nil ? " (Homebrew not installed)" : "")"
        }
    }

    // MARK: --fetch

    /// Fetches the configured manifest source (or `url`) the way a sync does,
    /// credentials included, and reports what came back. Writes nothing.
    private static func fetch(_ text: String?) async throws {
        guard let url = text.map(ManifestLocation.parse) ?? AppsSettings.shared.manifestSource else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
        let auth = await GitHubAuth.authorize(&request)
        print("source: \(url.absoluteString)")
        print("credential: \(auth?.label ?? "none")")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        print("HTTP \(status), \(data.count) bytes")
        guard status == 200 || url.isFileURL else { return }
        let result = try Manifest.parse(String(decoding: data, as: UTF8.self))
        print("\(result.manifest.apps.count) apps, \(result.manifest.browsers.count) browsers, \(result.issues.count) issues")
        result.issues.forEach { print("  \($0)") }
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
