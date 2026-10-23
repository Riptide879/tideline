import AppKit
import CryptoKit
import TidelineCore

enum InstallPhase: Equatable {
    case resolving(String)
    case downloading(Double?)
    case verifying
    case installing
    case waitingForPassword

    var label: String {
        switch self {
        case let .resolving(source): return "Finding \(source)…"
        case let .downloading(fraction):
            return fraction.map { "Downloading \(Int($0 * 100))%" } ?? "Downloading…"
        case .verifying: return "Checking signature…"
        case .installing: return "Installing…"
        case .waitingForPassword: return "Waiting for your password…"
        }
    }
}

enum InstallFailure: LocalizedError {
    /// A .pkg, or an Applications folder Tideline cannot write to. Not an
    /// error: it waits for a click, which leads to the password prompt.
    case needsApproval(String)
    /// A Homebrew cask that wants sudo, which only works in a terminal.
    case needsTerminal(command: String)
    /// Only the App Store can install it.
    case needsAppStore(Int)
    case cancelled
    case noSources
    case homebrewMissing
    case assetNotFound(repo: String, pattern: String?, available: [String])
    case checksumMismatch(expected: String, actual: String)
    case nothingInstallable(String)
    case wrongBundleID(found: String?, expected: [String])
    case wrongTeam(found: String?, expected: String)
    case rejectedByGatekeeper(String)
    case badSignature(String)
    case alreadyExists(String)
    case notUpdated(String)
    case allSourcesFailed([String])

    var errorDescription: String? {
        switch self {
        case let .needsApproval(reason): return reason
        case let .needsTerminal(command): return "Homebrew needs a password for this one. Run `\(command)` in Terminal."
        case .needsAppStore: return "Get it from the App Store."
        case .cancelled: return "Cancelled."
        case .noSources: return "The manifest gives no way to install this."
        case .homebrewMissing: return "Homebrew is not installed."
        case let .assetNotFound(repo, pattern, available):
            let files = available.prefix(8).joined(separator: ", ")
            return "No file in the latest \(repo) release matches \(pattern.map { "'\($0)'" } ?? "a Mac installer")"
                + (files.isEmpty ? "." : ". Files: \(files)")
        case let .checksumMismatch(expected, actual):
            return "The download's SHA-256 is \(actual.prefix(12))…, but the manifest pins \(expected.prefix(12))…. Not installed."
        case let .nothingInstallable(file): return "\(file) contains no app or installer package."
        case let .wrongBundleID(found, expected):
            return "The download is \(found ?? "an app with no identifier"), not \(expected.joined(separator: " or ")). Not installed."
        case let .wrongTeam(found, expected):
            return "Signed by team \(found ?? "none"), but the manifest pins \(expected). Not installed."
        case let .rejectedByGatekeeper(detail): return "Gatekeeper rejected it (\(detail)). Not installed."
        case let .badSignature(detail): return "Its code signature does not verify (\(detail)). Not installed."
        case let .alreadyExists(path): return "\(path) already exists and is a different app."
        case let .notUpdated(detail): return detail
        case let .allSourcesFailed(errors): return errors.joined(separator: "\n")
        }
    }
}

struct InstallReport {
    let url: URL
    let version: String?
    let source: InstallSource
}

/// Installs one manifest entry, trying each of its sources in turn.
///
/// Every app is checked before it is placed in /Applications: the bundle
/// identifier must be the one the manifest names, the code signature must
/// verify, the signing team must match `team_id` when one is pinned, and
/// Gatekeeper must accept it as notarized unless the entry opts out. A
/// failed check leaves nothing behind.
struct Installer {
    let entry: AppEntry
    /// Whether a password prompt may appear. True only for a click.
    let allowAdminPrompt: Bool
    /// Replace an existing copy (an upgrade), rather than refusing.
    let replaceExisting: Bool
    /// /Applications, except in `--install-to` test runs.
    let destinationFolder: URL
    let progress: @MainActor (InstallPhase) -> Void

    init(entry: AppEntry, allowAdminPrompt: Bool, replaceExisting: Bool,
         destinationFolder: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
         progress: @escaping @MainActor (InstallPhase) -> Void) {
        self.entry = entry
        self.allowAdminPrompt = allowAdminPrompt
        self.replaceExisting = replaceExisting
        self.destinationFolder = destinationFolder
        self.progress = progress
    }

    private var isRealInstall: Bool { destinationFolder.path == "/Applications" }

    func run() async throws -> InstallReport {
        guard !entry.sources.isEmpty else { throw InstallFailure.noSources }
        var errors: [String] = []
        var approvalNeeded: InstallFailure?
        var neededHomebrew = false

        for source in entry.sources {
            do {
                try Task.checkCancellation()
                return try await install(from: source)
            } catch let failure as InstallFailure {
                switch failure {
                case .needsApproval, .needsTerminal, .needsAppStore:
                    // Another source might manage without a password.
                    approvalNeeded = approvalNeeded ?? failure
                case .cancelled:
                    throw failure
                case .homebrewMissing:
                    neededHomebrew = true
                default:
                    errors.append("\(source): \(failure.localizedDescription)")
                }
            } catch is CancellationError {
                throw InstallFailure.cancelled
            } catch {
                errors.append("\(source): \(error.localizedDescription)")
            }
        }
        if let approvalNeeded { throw approvalNeeded }
        // Homebrew would have been a way in; once it is installed this can
        // simply be tried again.
        if neededHomebrew { throw InstallFailure.homebrewMissing }
        throw InstallFailure.allSourcesFailed(errors)
    }

    private func report(_ phase: InstallPhase) async {
        await progress(phase)
    }

    // MARK: Sources

    private func install(from source: InstallSource) async throws -> InstallReport {
        switch source {
        case let .github(repo, pattern, tag):
            await report(.resolving("the latest \(repo) release"))
            let release = try await fetchRelease(repo: repo, tag: tag)
            guard let asset = AssetSelector.select(from: release.assets, pattern: pattern) else {
                throw InstallFailure.assetNotFound(repo: repo, pattern: pattern, available: release.assets.map(\.name))
            }
            Log.apps.info("\(entry.name, privacy: .public): \(repo, privacy: .public) \(release.tagName, privacy: .public) → \(asset.name, privacy: .public)")
            try requireApprovalIfPackage(asset.name)
            return try await installDownload(asset.browserDownloadURL, fileName: asset.name, sha256: nil, source: source)

        case let .url(url, sha256):
            try requireApprovalIfPackage(url.lastPathComponent)
            return try await installDownload(url, fileName: nil, sha256: sha256, source: source)

        case let .mas(id):
            // The App Store installs only from its own window, signed in.
            throw InstallFailure.needsAppStore(id)

        case let .brew(cask):
            guard isRealInstall else {
                throw InstallFailure.nothingInstallable("Homebrew always installs into /Applications, so it is skipped in a test run")
            }
            return try await installWithHomebrew(cask: cask, source: source)
        }
    }

    private func fetchRelease(repo: String, tag: String?) async throws -> GitHubRelease {
        try await GitHubReleases.fetch(repo: repo, tag: tag)
    }

    /// A package needs an administrator password, which only a click may
    /// ask for. Its file name says so before anything is downloaded, so an
    /// unattended run stops here instead of fetching it to find out.
    private func requireApprovalIfPackage(_ fileName: String) throws {
        let name = fileName.lowercased()
        guard !allowAdminPrompt || !isRealInstall, name.hasSuffix(".pkg") || name.hasSuffix(".mpkg") else { return }
        throw InstallFailure.needsApproval("\(fileName) is an installer package, which needs your password. Click Install.")
    }

    private func installDownload(_ url: URL, fileName: String?, sha256: String?,
                                 source: InstallSource) async throws -> InstallReport {
        let scratch = try Paths.makeScratchDirectory(entry.id)
        defer { try? FileManager.default.removeItem(at: scratch) }

        await report(.downloading(nil))
        let file = try await Downloader.download(url, into: scratch, as: fileName) { fraction in
            Task { @MainActor in progress(.downloading(fraction)) }
        }

        if let sha256 {
            let actual = try sha256Hex(of: file)
            guard actual == sha256 else { throw InstallFailure.checksumMismatch(expected: sha256, actual: actual) }
        }

        let staged = try await Staging.unpack(file, in: scratch, preferring: entry)
        defer { staged.cleanUp() }

        switch staged.payload {
        case let .app(app):
            await report(.verifying)
            try await Verification.check(app: app, for: entry)
            await report(.installing)
            let installed = try await place(app)
            return InstallReport(url: installed, version: AppLocator.version(of: installed), source: source)

        case let .package(pkg):
            await report(.verifying)
            try await Verification.check(package: pkg, for: entry)
            guard allowAdminPrompt, isRealInstall else {
                throw InstallFailure.needsApproval("\(pkg.lastPathComponent) is an installer package, which needs your password. Click Install.")
            }
            await report(.waitingForPassword)
            try await Privileged.run(["/usr/sbin/installer", "-pkg", pkg.path, "-target", "/"],
                                     prompt: "Tideline wants to install \(entry.name).")
            guard let installed = AppLocator.find(entry) else {
                throw InstallFailure.nothingInstallable("\(pkg.lastPathComponent) installed, but \(entry.name) did not appear")
            }
            return InstallReport(url: URL(fileURLWithPath: installed.path), version: installed.version, source: source)
        }
    }

    // MARK: Homebrew

    private func installWithHomebrew(cask: String, source: InstallSource) async throws -> InstallReport {
        guard let brew = Homebrew.executable else { throw InstallFailure.homebrewMissing }
        await report(.resolving("Homebrew cask \(cask)"))
        // What was there before Homebrew ran. Only a copy Homebrew has just
        // put on the Mac may be removed for failing Tideline's checks; an app
        // you already had is never touched.
        let before = AppLocator.find(entry)
        let managed = try await ProcessRunner.run(brew, ["list", "--cask", cask],
                                                  environment: Homebrew.environment, check: false).succeeded

        // `brew install` on a cask Homebrew already has is a successful no-op,
        // so an update has to say `upgrade`; a copy Homebrew did not install
        // is replaced with `--force`.
        let arguments: [String]
        if replaceExisting && managed {
            arguments = ["upgrade", "--cask", cask]
        } else if replaceExisting && before != nil {
            arguments = ["install", "--cask", "--force", cask]
        } else {
            arguments = ["install", "--cask", cask]
        }
        let command = "brew " + arguments.joined(separator: " ")
        await report(.installing)
        let result = try await ProcessRunner.run(brew, arguments, environment: Homebrew.environment, check: false)
        guard result.succeeded else {
            let output = result.output.lowercased()
            if output.contains("sudo") || output.contains("password") || output.contains("terminal is required") {
                throw InstallFailure.needsTerminal(command: command)
            }
            throw ProcessError(command: command, result: result)
        }

        guard let installed = AppLocator.find(entry) else {
            throw InstallFailure.nothingInstallable("brew installed \(cask), but no app with \(entry.bundleIDs.joined(separator: " or "))")
        }
        if let minimum = entry.minVersion, let version = installed.version, !Versions.isAtLeast(version, minimum) {
            throw InstallFailure.notUpdated("Homebrew's newest \(entry.name) is \(version), still older than \(minimum).")
        }
        let url = URL(fileURLWithPath: installed.path)
        // Homebrew checks its own hash; the signing policy is still ours.
        await report(.verifying)
        do {
            try await Verification.check(app: url, for: entry)
        } catch {
            if before == nil { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            throw error
        }
        return InstallReport(url: url, version: installed.version, source: source)
    }

    // MARK: Placement

    private func place(_ app: URL) async throws -> URL {
        let folder = destinationFolder
        let destination = folder.appendingPathComponent(app.lastPathComponent)
        let fm = FileManager.default

        if fm.fileExists(atPath: destination.path) {
            let existingID = AppLocator.bundleIdentifier(of: destination)?.lowercased()
            let ours = existingID.map { id in entry.bundleIDs.contains { $0.lowercased() == id } } ?? false
            guard ours else { throw InstallFailure.alreadyExists(destination.path) }
            guard replaceExisting else { throw InstallFailure.alreadyExists(destination.path) }
            await quitRunningCopies()
        }

        // Copy beside the destination first, under a hidden name, and only
        // then take the old copy away: a failed or interrupted copy leaves
        // the app you had where it was.
        let staging = folder.appendingPathComponent(".\(app.deletingPathExtension().lastPathComponent)-tideline-\(UUID().uuidString.prefix(8)).app")
        let replacing = fm.fileExists(atPath: destination.path)
        if fm.isWritableFile(atPath: folder.path) {
            do {
                try await ProcessRunner.run("/usr/bin/ditto", [app.path, staging.path])
                if replacing { try fm.trashItem(at: destination, resultingItemURL: nil) }
                try fm.moveItem(at: staging, to: destination)
            } catch {
                try? fm.removeItem(at: staging)
                throw error
            }
        } else {
            guard allowAdminPrompt else {
                throw InstallFailure.needsApproval("/Applications is not writable by this account, so installing needs your password. Click Install.")
            }
            await report(.waitingForPassword)
            var commands = [["/usr/bin/ditto", app.path, staging.path]]
            if replacing { commands.append(["/bin/rm", "-rf", destination.path]) }
            commands.append(["/bin/mv", staging.path, destination.path])
            try await Privileged.run(commands: commands, prompt: "Tideline wants to install \(entry.name).")
        }

        // A test copy stays out of Launch Services, or it would compete with the real one.
        if isRealInstall { LSRegisterURL(destination as CFURL, true) }
        return destination
    }

    /// An upgrade replaces the bundle, so any running copy is asked to quit first.
    @MainActor
    private func quitRunningCopies() async {
        let running = entry.bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        running.forEach { $0.terminate() }
        for _ in 0..<20 where running.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    private func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - GitHub releases

/// The one place a release is looked up, for installs and for `--plan`.
enum GitHubReleases {
    static func fetch(repo: String, tag: String?) async throws -> GitHubRelease {
        var request = URLRequest(url: GitHubRelease.apiURL(repo: repo, tag: tag), timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Tideline", forHTTPHeaderField: "User-Agent")
        // Signed-in API calls get 5,000 an hour instead of 60, and can see
        // private repositories. Release downloads themselves carry no token.
        let signedIn = await GitHubAuth.authorize(&request) != nil
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http.statusCode == 429 {
                throw URLError(.resourceUnavailable, userInfo: [
                    NSLocalizedDescriptionKey: "GitHub's API limit was reached" + (signedIn ? "." : " (60 an hour signed out; `gh auth login` raises it)."),
                ])
            }
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "GitHub answered HTTP \(http.statusCode) for \(repo)\(tag.map { " tag \($0)" } ?? "").",
            ])
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }
}

// MARK: - Unpacking

/// Turns a download into the .app or .pkg inside it.
struct Staging {
    enum Payload {
        case app(URL)
        case package(URL)
    }

    let payload: Payload
    private let mountPoint: URL?

    func cleanUp() {
        guard let mountPoint else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        task.arguments = ["detach", mountPoint.path, "-force", "-quiet"]
        try? task.run()
        task.waitUntilExit()
    }

    static func unpack(_ file: URL, in scratch: URL, preferring entry: AppEntry) async throws -> Staging {
        let name = file.lastPathComponent.lowercased()
        let kind = name.hasSuffix(".dmg") ? "dmg"
            : name.hasSuffix(".zip") ? "zip"
            : name.hasSuffix(".pkg") || name.hasSuffix(".mpkg") ? "pkg"
            : name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") ? "tar"
            : try sniff(file)

        switch kind {
        case "pkg":
            return Staging(payload: .package(file), mountPoint: nil)

        case "zip", "tar":
            let extracted = scratch.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
            if kind == "zip" {
                try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", file.path, extracted.path])
            } else {
                try await ProcessRunner.run("/usr/bin/tar", ["-xzf", file.path, "-C", extracted.path])
            }
            return Staging(payload: try findPayload(in: extracted, for: entry, file: file), mountPoint: nil)

        case "dmg":
            let mount = scratch.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            // stdin is closed, so a disk image with a licence agreement fails
            // to mount instead of Tideline accepting the licence for you.
            let result = try await ProcessRunner.run("/usr/bin/hdiutil", [
                "attach", file.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path,
            ], input: "", check: false)
            guard result.succeeded else {
                let detail = result.output.lowercased().contains("agree")
                    ? "the disk image has a licence agreement; install it by hand once"
                    : result.output
                throw InstallFailure.nothingInstallable("\(file.lastPathComponent) (\(detail))")
            }
            do {
                return Staging(payload: try findPayload(in: mount, for: entry, file: file), mountPoint: mount)
            } catch {
                Staging(payload: .app(mount), mountPoint: mount).cleanUp()
                throw error
            }

        default:
            throw InstallFailure.nothingInstallable(file.lastPathComponent)
        }
    }

    /// For downloads whose URL gives no extension, such as `.../download?id=3`.
    private static func sniff(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 4) ?? Data()
        if head.starts(with: [0x50, 0x4B]) { return "zip" }
        if head.starts(with: Array("xar!".utf8)) { return "pkg" }
        if head.starts(with: [0x1F, 0x8B]) { return "tar" }
        // A UDIF disk image ends with a 512-byte "koly" trailer.
        let size = try handle.seekToEnd()
        if size >= 512 {
            try handle.seek(toOffset: size - 512)
            if try handle.read(upToCount: 4) == Data("koly".utf8) { return "dmg" }
        }
        return "unknown"
    }

    /// The app (or, failing that, the package) inside an unpacked download.
    private static func findPayload(in folder: URL, for entry: AppEntry, file: URL) throws -> Payload {
        var apps: [URL] = [], packages: [URL] = []
        func visit(_ url: URL, depth: Int) {
            guard depth <= 3, let items = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]
            ) else { return }
            for item in items {
                // A disk image's "Applications" shortcut must not be followed.
                if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                switch item.pathExtension.lowercased() {
                case "app": apps.append(item)
                case "pkg", "mpkg": packages.append(item)
                default: visit(item, depth: depth + 1)
                }
            }
        }
        visit(folder, depth: 0)

        if let wanted = entry.appBundleName {
            if let app = apps.first(where: { $0.lastPathComponent.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return .app(app)
            }
        }
        let ids = Set(entry.bundleIDs.map { $0.lowercased() })
        if let match = apps.first(where: { AppLocator.bundleIdentifier(of: $0).map { ids.contains($0.lowercased()) } ?? false }) {
            return .app(match)
        }
        if apps.count == 1 { return .app(apps[0]) }
        if let pkg = packages.first { return .package(pkg) }
        if apps.isEmpty { throw InstallFailure.nothingInstallable(file.lastPathComponent) }
        // Several apps, none of them the one asked for: the bundle ID check
        // would reject whichever was picked, so say so now.
        throw InstallFailure.wrongBundleID(found: apps.map(\.lastPathComponent).joined(separator: ", "),
                                           expected: entry.bundleIDs)
    }
}

// MARK: - Code signatures

/// Who signed an app, as `codesign` reports it.
enum CodeSignature {
    struct Info {
        let teamID: String?
        /// The leaf certificate, e.g. "Developer ID Application: Ryan Hanson (XSYZ3E4B7D)".
        let authority: String?
    }

    static func info(of app: URL) async -> Info {
        let result = try? await ProcessRunner.run("/usr/bin/codesign", ["-dv", "--verbose=2", app.path], check: false)
        let lines = result?.output.split(separator: "\n").map(String.init) ?? []
        func value(_ key: String) -> String? {
            lines.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
        }
        let team = value("TeamIdentifier").flatMap { $0 == "not set" ? nil : $0 }
        return Info(teamID: team, authority: value("Authority"))
    }
}

// MARK: - Verification

enum Verification {
    static func check(app: URL, for entry: AppEntry) async throws {
        if !entry.bundleIDs.isEmpty {
            let found = AppLocator.bundleIdentifier(of: app)
            guard let found, entry.bundleIDs.contains(where: { $0.caseInsensitiveCompare(found) == .orderedSame }) else {
                throw InstallFailure.wrongBundleID(found: found, expected: entry.bundleIDs)
            }
        }

        let verify = try await ProcessRunner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], check: false)
        guard verify.succeeded else { throw InstallFailure.badSignature(firstLine(verify.output)) }

        if let expected = entry.teamID {
            let team = await CodeSignature.info(of: app).teamID
            guard team == expected else { throw InstallFailure.wrongTeam(found: team, expected: expected) }
        }

        if !entry.allowUnnotarized {
            let assess = try await ProcessRunner.run("/usr/sbin/spctl", ["--assess", "--type", "execute", "-vv", app.path], check: false)
            guard assess.succeeded else { throw InstallFailure.rejectedByGatekeeper(firstLine(assess.output)) }
        }
    }

    static func check(package pkg: URL, for entry: AppEntry) async throws {
        let signature = try await ProcessRunner.run("/usr/sbin/pkgutil", ["--check-signature", pkg.path], check: false)
        guard signature.succeeded, signature.output.contains("signed by a developer certificate issued by Apple")
            || signature.output.contains("signed Apple Software") else {
            throw InstallFailure.badSignature(firstLine(signature.output))
        }
        if let expected = entry.teamID, !signature.output.contains("(\(expected))") {
            let found = signature.output.range(of: #"\(([A-Z0-9]{10})\)"#, options: .regularExpression)
                .map { String(signature.output[$0].dropFirst().dropLast()) }
            throw InstallFailure.wrongTeam(found: found, expected: expected)
        }
        if !entry.allowUnnotarized {
            let assess = try await ProcessRunner.run("/usr/sbin/spctl", ["--assess", "--type", "install", "-vv", pkg.path], check: false)
            guard assess.succeeded else { throw InstallFailure.rejectedByGatekeeper(firstLine(assess.output)) }
        }
    }

    private static func firstLine(_ text: String) -> String {
        text.split(separator: "\n").first.map(String.init) ?? "no details"
    }
}

// MARK: - Homebrew

enum Homebrew {
    static var executable: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Non-interactive, no self-update mid-install, and a PATH that finds
    /// Homebrew's own tools even though a GUI app inherits almost none.
    static let environment: [String: String] = [
        "HOMEBREW_NO_AUTO_UPDATE": "1",
        "HOMEBREW_NO_ENV_HINTS": "1",
        "NONINTERACTIVE": "1",
        "PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
    ]

    /// Opens Terminal running `command`, for casks that need sudo.
    static func openInTerminal(_ command: String) throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("tideline-\(UUID().uuidString.prefix(6)).command")
        try """
            #!/bin/zsh
            echo "Tideline: \(command)"
            \(command)
            echo; echo "Done. You can close this window; Tideline will notice the app."
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }
}

// MARK: - Administrator commands

/// Runs commands as root through the standard macOS password dialog.
///
/// The commands travel to osascript as arguments rather than being spliced
/// into the script, and every argument is single-quoted for the shell, so a
/// file name cannot turn into a command.
enum Privileged {
    static func run(_ command: [String], prompt: String) async throws {
        try await run(commands: [command], prompt: prompt)
    }

    static func run(commands: [[String]], prompt: String) async throws {
        let shell = commands.map { $0.map(quote).joined(separator: " ") }.joined(separator: " && ")
        let result = try await ProcessRunner.run("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            shell, prompt,
        ], check: false)
        guard result.succeeded else {
            if result.output.contains("-128") || result.output.lowercased().contains("user canceled") {
                throw InstallFailure.cancelled
            }
            throw ProcessError(command: "administrator install", result: result)
        }
    }

    private static func quote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
