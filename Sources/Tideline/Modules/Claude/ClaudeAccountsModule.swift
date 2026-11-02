import AppKit
import TidelineCore

/// Personal and work Claude accounts, and moving the Claude app and Claude
/// Code from one to the other together.
///
/// The Claude app has no account switcher, and signed builds ignore any data
/// folder but their own, so a switch quits it, swaps the account's share of
/// that folder for the other's (`ClaudeDataSwap`), and opens it again. It
/// never forces Claude to quit: if Claude asks first, or does not quit,
/// nothing changes.
///
/// Claude Code keeps its login in the Keychain item `Claude Code-credentials`,
/// whose access list trusts only `/usr/bin/security`, which is how Claude
/// Code itself reads it; Tideline goes through the same tool, so nothing
/// asks for permission. Who it is signed in as is the `oauthAccount` in
/// `~/.claude.json`. The account not in use keeps its login in Tideline's
/// own Keychain item, and its `oauthAccount` beside its app files.
@MainActor
final class ClaudeAccountsModule: ObservableObject {
    enum Profile: String, CaseIterable, Identifiable {
        case personal, work

        var id: String { rawValue }
        var title: String { self == .personal ? "Personal" : "Work" }
        var symbol: String { self == .personal ? "house.fill" : "briefcase.fill" }
        var other: Profile { self == .personal ? .work : .personal }
    }

    /// What one account has, as far as this Mac knows.
    struct Standing {
        /// The Claude app has its files, so it opens signed in.
        var app: Bool
        /// Claude Code's account, by email, when it is signed in.
        var codeEmail: String?
    }

    static let appBundleID = "com.anthropic.claudefordesktop"
    static let codeKeychainService = "Claude Code-credentials"
    private nonisolated static let storedLoginService = "Tideline: Claude Code login"
    private nonisolated static let activeKey = "claude.active"

    /// The account Claude is signed in to now; nil until set up.
    @Published private(set) var active: Profile? = UserDefaults.standard.string(forKey: activeKey).flatMap(Profile.init)
    @Published private(set) var switching: Profile?
    @Published var message: String?
    @Published private(set) var standing: [Profile: Standing] = [:]
    /// Who Claude Code is signed in as now, before setting up.
    @Published private(set) var currentCode: ClaudeCodeConfig.Summary?

    let data = ClaudeDataSwap(
        live: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Claude", isDirectory: true),
        store: Paths.claudeAccounts
    )
    private let codeConfig = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")

    var appInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appBundleID) != nil }

    // MARK: Reading

    func refresh() {
        let live = (try? Data(contentsOf: codeConfig)).flatMap { try? ClaudeCodeConfig.account(in: $0) }
        currentCode = live.flatMap(ClaudeCodeConfig.summary)
        var standing: [Profile: Standing] = [:]
        for profile in Profile.allCases {
            if profile == active {
                standing[profile] = Standing(app: data.liveHasAccountData, codeEmail: currentCode?.email)
            } else {
                let stored = (try? Data(contentsOf: storedAccountFile(profile))).flatMap(ClaudeCodeConfig.summary)
                standing[profile] = Standing(app: data.hasStoredData(profile.rawValue), codeEmail: stored?.email)
            }
        }
        self.standing = standing
    }

    /// The first account, before any switch: names what Claude is signed in to now.
    func setUp(as profile: Profile) {
        setActive(profile)
        message = "Claude is signed in to your \(profile.title) account. Switch to \(profile.other.title) to sign in to that one."
    }

    /// For accounts named the wrong way round: exchanges the names, moving nothing.
    func exchangeNames() {
        guard let active else { return }
        do {
            try data.exchangeNames(Profile.personal.rawValue, Profile.work.rawValue)
            let personal = storedLogin(for: .personal), work = storedLogin(for: .work)
            try saveStoredLogin(work, for: .personal)
            try saveStoredLogin(personal, for: .work)
            setActive(active.other)
            message = "Exchanged: Claude is on your \(active.other.title) account."
        } catch {
            message = "Could not exchange the names: \(error.localizedDescription)"
        }
    }

    // MARK: Switching

    /// Quits the Claude app, moves it and Claude Code to `target`'s account,
    /// and opens the app again.
    @discardableResult
    func switchTo(_ target: Profile) async -> Bool {
        guard let current = active, switching == nil else { return false }
        guard target != current else {
            message = "Claude is already on your \(target.title) account."
            return true
        }
        switching = target
        defer { switching = nil }
        refresh()
        let before = standing[target]
        do {
            let wasRunning = try await quitApp()
            do {
                try await moveClaudeCode(from: current, to: target)
            } catch {
                if wasRunning { openApp() }
                throw error
            }
            do {
                try data.swap(from: current.rawValue, to: target.rawValue)
            } catch {
                try? await moveClaudeCode(from: target, to: current)
                if wasRunning { openApp() }
                throw error
            }
            setActive(target)
            openApp()
            Log.app.info("Claude switched to \(target.rawValue, privacy: .public)")
            var done = "Claude is on your \(target.title) account."
            if before?.app == false { done += " Sign in to it in Claude." }
            if before?.codeEmail == nil { done += " For Claude Code, run claude in Terminal and /login." }
            message = done
            return true
        } catch {
            message = "Claude stayed on your \(current.title) account: \(error.localizedDescription)"
            Log.app.error("Claude switch failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// From the switches, the menu or Settings: warns first when Claude Code
    /// is open in a terminal, and says so in a notification if it did not
    /// switch, since the switches and the menu are gone by then.
    func switchWithCheck(to target: Profile) async {
        let terminals = await claudeCodeInTerminals()
        if terminals > 0 {
            let alert = NSAlert()
            alert.messageText = "Claude Code is open in \(terminals == 1 ? "a terminal" : "\(terminals) terminals")"
            alert.informativeText = "It keeps the account it started with until you quit it, and can save that login back when it refreshes it. Quit it first, or switch anyway and restart it afterwards."
            alert.addButton(withTitle: "Switch Anyway")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if await !switchTo(target), let message {
            Notifier.post("Claude did not switch", body: message)
        }
    }

    /// Claude Code sessions open in a terminal, which keep the login they
    /// started with until they are restarted.
    func claudeCodeInTerminals() async -> Int {
        guard let result = try? await ProcessRunner.run("/bin/ps", ["-axo", "comm="], check: false) else { return 0 }
        return result.stdout.split(separator: "\n").filter { line in
            line.hasSuffix("/claude") && !line.contains("/Application Support/Claude/") && !line.contains("/Claude.app/")
        }.count
    }

    private func setActive(_ profile: Profile) {
        active = profile
        UserDefaults.standard.set(profile.rawValue, forKey: Self.activeKey)
        refresh()
    }

    // MARK: The app

    /// Asks the Claude app to quit and waits for it, and for the Claude Code
    /// sessions it runs. Returns whether it was running.
    private func quitApp() async throws -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.appBundleID)
        guard !running.isEmpty else { return false }
        running.forEach { $0.terminate() }
        for _ in 0..<60 where !running.allSatisfy(\.isTerminated) {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard running.allSatisfy(\.isTerminated) else {
            throw Failure("Claude did not quit. Answer anything it is asking, or quit it yourself, then switch again.")
        }
        for _ in 0..<20 where await appHelpersRunning() {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return true
    }

    private func appHelpersRunning() async -> Bool {
        guard let result = try? await ProcessRunner.run("/bin/ps", ["-axo", "comm="], check: false) else { return false }
        return result.stdout.split(separator: "\n").contains { $0.contains("/Application Support/Claude/") || $0.contains("/Claude.app/") }
    }

    private func openApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appBundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Claude Code

    /// Puts away who Claude Code is signed in as for `outgoing`, and signs it
    /// in as `incoming`, or out when that account has never signed in.
    private func moveClaudeCode(from outgoing: Profile, to incoming: Profile) async throws {
        // What it is signed in as now goes with the account going out.
        let login = try await readCodeLogin()
        try saveStoredLogin(login?.secret, for: outgoing)
        let config = try? Data(contentsOf: codeConfig)
        let account = try config.flatMap { try ClaudeCodeConfig.account(in: $0) }
        try write(account, to: storedAccountFile(outgoing))

        if let secret = storedLogin(for: incoming) {
            try await writeCodeLogin(secret, user: login?.user ?? NSUserName())
        } else if let login {
            try await ProcessRunner.run("/usr/bin/security", ["delete-generic-password", "-s", Self.codeKeychainService, "-a", login.user])
        }
        if let config {
            try config.write(to: Paths.ensure(Paths.claudeAccounts).appendingPathComponent("claude.json before switching"), options: .atomic)
            let incomingAccount = try? Data(contentsOf: storedAccountFile(incoming))
            try ClaudeCodeConfig.replacingAccount(in: config, with: incomingAccount).write(to: codeConfig, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: codeConfig.path)
        }
    }

    private struct CodeLogin {
        let user: String
        let secret: Data
    }

    private func readCodeLogin() async throws -> CodeLogin? {
        let security = "/usr/bin/security"
        let item = try await ProcessRunner.run(security, ["find-generic-password", "-s", Self.codeKeychainService], check: false)
        // 44: no such item, so Claude Code is signed out.
        guard item.succeeded else { return nil }
        let user = item.stdout.split(separator: "\n").lazy.compactMap { line -> String? in
            guard let range = line.range(of: "\"acct\"<blob>=\"") else { return nil }
            return String(line[range.upperBound...].dropLast())
        }.first ?? NSUserName()
        let secret = try await ProcessRunner.run(security, ["find-generic-password", "-s", Self.codeKeychainService, "-a", user, "-w"])
        var text = secret.stdout
        if text.hasSuffix("\n") { text.removeLast() }
        return CodeLogin(user: user, secret: Data(text.utf8))
    }

    /// Through `security -i`, so the login goes over a pipe rather than in
    /// the command's arguments; as hex, so no character in it needs quoting.
    private func writeCodeLogin(_ secret: Data, user: String) async throws {
        let hex = secret.map { String(format: "%02x", $0) }.joined()
        let command = "add-generic-password -U -a \"\(user)\" -s \"\(Self.codeKeychainService)\" -X \(hex)\n"
        try await ProcessRunner.run("/usr/bin/security", ["-i"], input: command)
        guard try await readCodeLogin()?.secret == secret else {
            throw Failure("Claude Code's login did not save to the Keychain.")
        }
    }

    // MARK: Put-away accounts

    private func storedAccountFile(_ profile: Profile) -> URL {
        Paths.claudeAccounts.appendingPathComponent(profile.rawValue).appendingPathComponent("claude-code-account.json")
    }

    private func write(_ data: Data?, to file: URL) throws {
        guard let data else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    private func storedLoginQuery(_ profile: Profile) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.storedLoginService,
            kSecAttrAccount as String: profile.rawValue,
        ]
    }

    private func storedLogin(for profile: Profile) -> Data? {
        var query = storedLoginQuery(profile)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    /// Replaces the login kept for `profile`, or removes it when there is none.
    private func saveStoredLogin(_ secret: Data?, for profile: Profile) throws {
        SecItemDelete(storedLoginQuery(profile) as CFDictionary)
        guard let secret else { return }
        var item = storedLoginQuery(profile)
        item[kSecValueData as String] = secret
        item[kSecAttrLabel as String] = "Tideline: Claude Code login (\(profile.title))"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure("Could not keep Claude Code's login in the Keychain (\(status)).") }
    }

    // MARK: Uninstalling

    /// The account not in use, when Tideline is keeping anything of it.
    nonisolated static func keptAccount() -> Profile? {
        guard let active = UserDefaults.standard.string(forKey: activeKey).flatMap(Profile.init) else { return nil }
        let kept = Paths.claudeAccounts.appendingPathComponent(active.other.rawValue)
        return FileManager.default.fileExists(atPath: kept.path) ? active.other : nil
    }

    /// Removes the Claude Code logins Tideline keeps in the Keychain.
    nonisolated static func forgetStoredLogins() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: storedLoginService,
        ] as CFDictionary)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}
