import AppKit
import TidelineCore

/// The GitHub accounts `gh` is signed in to, and switching which is active.
///
/// Switching runs `gh auth switch`. For git commands in any terminal to follow
/// (a clone or push copied from GitHub), git must ask `gh` for github.com
/// credentials, which `gh auth setup-git` arranges once; until then git uses
/// whatever helper it has (the macOS Keychain by default, one fixed login).
/// Each account can also carry a commit identity, set as git's global
/// `user.name` and `user.email` when that account becomes active.
@MainActor
final class GitAccountsModule: ObservableObject {
    struct Account: Identifiable, Equatable {
        let login: String
        let active: Bool
        var id: String { login }
    }

    /// How git gets github.com credentials.
    enum CredentialRoute: Equatable {
        /// Through gh, so switching accounts switches git too.
        case githubCLI
        /// Through something else, named; switching leaves git as it was.
        case other(String)
        case unknown
    }

    @Published private(set) var accounts: [Account] = []
    @Published private(set) var route: CredentialRoute = .unknown
    @Published private(set) var switching: String?
    @Published var message: String?
    @Published private(set) var available = GitHubAuth.cliExecutable != nil
    /// Each account's GitHub picture, by login, once fetched.
    @Published private(set) var avatars: [String: NSImage] = [:]

    var activeLogin: String? { accounts.first(where: \.active)?.login }

    // MARK: Reading

    func refresh() async {
        guard let gh = GitHubAuth.cliExecutable else {
            available = false
            accounts = []
            return
        }
        available = true
        if let result = try? await ProcessRunner.run(gh, ["auth", "status", "--hostname", "github.com", "--json", "hosts"], check: false),
           let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
           let hosts = object["hosts"] as? [String: Any],
           let entries = hosts["github.com"] as? [[String: Any]] {
            accounts = entries.compactMap { entry in
                guard let login = entry["login"] as? String, entry["state"] as? String == "success" else { return nil }
                return Account(login: login, active: entry["active"] as? Bool ?? false)
            }
        }
        route = await credentialRoute()
        await loadAvatars()
    }

    /// Account pictures from GitHub, fetched once and kept on disk. They are
    /// public, so no token goes with the request.
    private func loadAvatars() async {
        let folder = Paths.ensure(Paths.avatars)
        for login in accounts.map(\.login) where avatars[login] == nil {
            let file = folder.appendingPathComponent("\(login.lowercased()).png")
            if let image = NSImage(contentsOf: file) {
                avatars[login] = image
                continue
            }
            guard let url = URL(string: "https://github.com/\(login).png?size=96"),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = NSImage(data: data) else { continue }
            try? data.write(to: file, options: .atomic)
            avatars[login] = image
        }
    }

    /// The credential helper git uses for https://github.com, asked of git
    /// itself so system, global and URL-specific settings all count. Asked from
    /// the home folder, so no repository's own settings skew the answer.
    private func credentialRoute() async -> CredentialRoute {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let result = try? await ProcessRunner.run(
            "/usr/bin/git", ["-C", home, "config", "--get-urlmatch", "credential.helper", "https://github.com"], check: false
        ) else { return .unknown }
        let helper = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if helper.contains("gh auth git-credential") { return .githubCLI }
        return .other(helper.isEmpty ? "no credential helper" : helper)
    }

    // MARK: Switching

    @discardableResult
    func switchTo(_ login: String) async -> Bool {
        guard let gh = GitHubAuth.cliExecutable else { return false }
        if activeLogin == login {
            message = "\(login) is already the active GitHub account."
            return true
        }
        switching = login
        defer { switching = nil }
        do {
            try await ProcessRunner.run(gh, ["auth", "switch", "--hostname", "github.com", "--user", login])
            await GitHubAuth.forgetCachedToken()
            var applied = "\(login) is now the active GitHub account"
            if let identity = GitIdentities.identity(for: login) {
                try await ProcessRunner.run("/usr/bin/git", ["config", "--global", "user.name", identity.name])
                try await ProcessRunner.run("/usr/bin/git", ["config", "--global", "user.email", identity.email])
                applied += ", committing as \(identity.email)"
            }
            message = applied + "."
            Log.app.info("GitHub account switched to \(login, privacy: .public)")
            await refresh()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    /// `gh auth setup-git`: makes gh git's credential helper for github.com,
    /// so git in every terminal and in VS Code uses the active account. It
    /// edits ~/.gitconfig, so it only runs when you ask.
    func routeGitThroughGitHubCLI() async {
        guard let gh = GitHubAuth.cliExecutable else { return }
        do {
            try await ProcessRunner.run(gh, ["auth", "setup-git", "--hostname", "github.com"])
            message = "git now asks gh for github.com logins, so switching accounts switches git too."
            await refresh()
        } catch {
            message = error.localizedDescription
        }
    }

    /// GitHub's private commit address for an account
    /// (`<id>+<login>@users.noreply.github.com`), from the API with that
    /// account's own token.
    func noReplyAddress(for login: String) async -> String? {
        guard let token = await GitHubAuth.cliToken(user: login) else { return nil }
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("Tideline", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? Int else { return nil }
        return "\(id)+\(login)@users.noreply.github.com"
    }
}

/// The commit name and email to use with each GitHub account, on this Mac.
enum GitIdentities {
    struct Identity: Codable, Equatable {
        var name: String
        var email: String
    }

    private static let key = "git.identities"

    static func identity(for login: String) -> Identity? {
        all()[login.lowercased()].flatMap { $0.name.isEmpty || $0.email.isEmpty ? nil : $0 }
    }

    static func set(_ identity: Identity?, for login: String) {
        var identities = all()
        identities[login.lowercased()] = identity
        if let data = try? JSONEncoder().encode(identities) { UserDefaults.standard.set(data, forKey: key) }
    }

    private static func all() -> [String: Identity] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Identity].self, from: data) else { return [:] }
        return decoded
    }
}
