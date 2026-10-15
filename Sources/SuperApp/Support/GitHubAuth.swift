import Foundation
import Security
import SuperAppCore

/// Credentials for reading a private manifest repository.
///
/// A token saved in SuperApp's Keychain item wins; otherwise, when allowed,
/// the GitHub CLI's login (`gh auth token`) is used, so a Mac where you have
/// run `gh auth login` needs no further setup.
///
/// A token is only ever attached to https requests for GitHub's API and raw
/// file hosts. Release downloads and every other host get nothing, whatever
/// the manifest says.
enum GitHubAuth {
    enum Origin: Equatable {
        case keychain
        case githubCLI

        var label: String {
            switch self {
            case .keychain: return "a token saved in SuperApp"
            case .githubCLI: return "the GitHub CLI's login"
            }
        }
    }

    static var allowedHosts: Set<String> { GitHubHosts.credentialHosts }

    private static let service = "com.gregg.superapp.github"
    private static let account = "token"
    private static let useCLIKey = "github.useCLI"

    /// Whether to fall back to `gh auth token`. On unless switched off.
    static var useGitHubCLI: Bool {
        get { UserDefaults.standard.object(forKey: useCLIKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: useCLIKey) }
    }

    static func mayAuthorize(_ url: URL) -> Bool { GitHubHosts.mayCarryCredential(url) }

    /// Adds `Authorization` when the request goes to GitHub and a token is
    /// available. Returns where the token came from, or nil if none was added.
    @discardableResult
    static func authorize(_ request: inout URLRequest) async -> Origin? {
        guard let url = request.url, mayAuthorize(url), let (token, origin) = await token() else { return nil }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return origin
    }

    static func token() async -> (String, Origin)? {
        if let saved = savedToken() { return (saved, .keychain) }
        guard useGitHubCLI, let cli = await cliToken() else { return nil }
        return (cli, .githubCLI)
    }

    // MARK: GitHub CLI

    static var cliExecutable: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The token `gh` holds for github.com. Reading it means running `gh`,
    /// so the answer is kept for two minutes: a sync with three icons asks
    /// once, not four times, and a `gh auth login` or logout still takes
    /// effect within minutes.
    static func cliToken() async -> String? {
        await CLITokenCache.shared.token {
            guard let gh = cliExecutable,
                  let result = try? await ProcessRunner.run(gh, ["auth", "token", "--hostname", "github.com"], check: false),
                  result.succeeded else { return nil }
            let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        }
    }

    /// After a credential setting changes, so the next request rereads it.
    static func forgetCachedToken() async {
        await CLITokenCache.shared.clear()
    }

    // MARK: Keychain

    static func savedToken() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    static func save(_ token: String) throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteToken()
        guard !token.isEmpty else { return }
        var item = baseQuery
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrLabel as String] = "SuperApp GitHub token"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Could not save the token to the Keychain (\(status)).",
            ])
        }
    }

    static func deleteToken() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

private actor CLITokenCache {
    static let shared = CLITokenCache()
    private var value: (token: String?, read: Date)?
    private let lifetime: TimeInterval = 120

    func token(read: () async -> String?) async -> String? {
        if let value, Date().timeIntervalSince(value.read) < lifetime { return value.token }
        let token = await read()
        value = (token, Date())
        return token
    }

    func clear() { value = nil }
}
