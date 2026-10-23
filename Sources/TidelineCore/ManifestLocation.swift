import Foundation

/// Where a manifest lives, and the URLs derived from it.
public enum ManifestLocation {
    /// Accepts an https URL, a `file://` URL, or a plain path (with `~`).
    /// Plain http is refused: the manifest decides what gets installed.
    public static func parse(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "https": return url.host == nil ? nil : url
        case "file": return url
        default: return nil
        }
    }

    /// Resolves a browser icon reference: an https URL, or a path relative to
    /// the manifest (so `icons/brave.icns` sits next to `manifest.yaml` in the
    /// repository).
    public static func resolve(_ reference: String, relativeTo manifest: URL) -> URL? {
        if let url = URL(string: reference), let scheme = url.scheme?.lowercased() {
            return scheme == "https" ? url : nil
        }
        let base = manifest.deletingLastPathComponent()
        let resolved = URL(string: reference, relativeTo: base)?.absoluteURL
            ?? base.appendingPathComponent(reference)
        // Keep relative references inside the manifest's own folder or repo.
        guard !reference.hasPrefix("/"), !reference.split(separator: "/").contains("..") else { return nil }
        return resolved
    }

    /// The page to edit a manifest hosted on GitHub, from its raw URL.
    ///
    /// `https://raw.githubusercontent.com/owner/repo/main/manifest.yaml` →
    /// `https://github.com/owner/repo/edit/main/manifest.yaml`
    public static func githubEditURL(for raw: URL) -> URL? {
        GitHubFile(url: raw)?.editURL
    }
}

/// A file in a GitHub repository, identified from its raw or web URL.
///
/// Tideline reads and saves a GitHub-hosted manifest through the contents API
/// rather than raw.githubusercontent.com: the raw host caches every answer for
/// five minutes, so a sync just after a save would bring back the old file,
/// and only the API reports the file's blob SHA, which a save has to quote.
public struct GitHubFile: Equatable {
    public let owner: String
    public let repo: String
    public let branch: String
    public let path: String

    public init(owner: String, repo: String, branch: String, path: String) {
        self.owner = owner
        self.repo = repo
        self.branch = branch
        self.path = path
    }

    /// Accepts `https://raw.githubusercontent.com/o/r/<branch>/<path>` (also
    /// spelled `.../refs/heads/<branch>/...`) and `https://github.com/o/r/blob/<branch>/<path>`.
    /// A branch name containing `/` cannot be told apart from the path, so
    /// the first segment is taken as the branch.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == "https" else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        switch url.host?.lowercased() {
        case "raw.githubusercontent.com":
            guard parts.count >= 4 else { return nil }
        case "github.com", "www.github.com":
            guard parts.count >= 5, parts[2] == "blob" else { return nil }
            parts.remove(at: 2)
        default:
            return nil
        }
        let owner = parts.removeFirst(), repo = parts.removeFirst()
        if parts.count >= 3, parts[0] == "refs", parts[1] == "heads" { parts.removeFirst(2) }
        guard parts.count >= 2 else { return nil }
        let branch = parts.removeFirst()
        self.init(owner: owner, repo: repo, branch: branch, path: parts.joined(separator: "/"))
    }

    public var repository: String { "\(owner)/\(repo)" }

    private var encodedPath: String {
        path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    }

    /// `GET` reads the file at `branch`; with `Accept: application/vnd.github.raw`
    /// the body is the file itself, otherwise JSON with its SHA.
    public var contentsURL: URL {
        var components = URLComponents(string: "https://api.github.com/repos/\(owner)/\(repo)/contents/\(encodedPath)")!
        components.queryItems = [URLQueryItem(name: "ref", value: branch)]
        return components.url!
    }

    /// `PUT` commits a new version of the file (the branch goes in the body).
    public var updateURL: URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/contents/\(encodedPath)")!
    }

    public var repositoryAPIURL: URL { URL(string: "https://api.github.com/repos/\(owner)/\(repo)")! }

    public var editURL: URL { URL(string: "https://github.com/\(owner)/\(repo)/edit/\(branch)/\(encodedPath)")! }
    public var webURL: URL { URL(string: "https://github.com/\(owner)/\(repo)/blob/\(branch)/\(encodedPath)")! }
}

/// The contents API's description of a file.
public struct GitHubContent: Decodable, Equatable {
    public let sha: String
    public let content: String?
    public let encoding: String?

    public init(sha: String, content: String?, encoding: String?) {
        self.sha = sha
        self.content = content
        self.encoding = encoding
    }

    /// The file's text. GitHub wraps the base64 at 60 columns, hence the
    /// lenient decoding.
    public var text: String? {
        guard encoding == "base64", let content,
              let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The body of a `PUT` that commits `text` over the version `sha`. GitHub
    /// refuses it with 409 if the file has moved on since, so a save can never
    /// silently overwrite someone else's change.
    public static func updateBody(text: String, sha: String?, branch: String, message: String) throws -> Data {
        var body: [String: String] = [
            "message": message,
            "content": Data(text.utf8).base64EncodedString(),
            "branch": branch,
        ]
        body["sha"] = sha
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}

/// The hosts a GitHub credential may be sent to: the API and the raw file
/// host, over https, by exact name. Release downloads (github.com, which
/// redirects to objects.githubusercontent.com) and every other host never
/// get it.
public enum GitHubHosts {
    public static let credentialHosts: Set<String> = ["raw.githubusercontent.com", "api.github.com"]

    public static func mayCarryCredential(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && credentialHosts.contains(url.host?.lowercased() ?? "")
    }

    /// The account a request is about: `owner` in raw.githubusercontent.com/
    /// owner/… and api.github.com/repos/owner/…. With several GitHub accounts
    /// signed in, that is the one whose token can read a private repository.
    public static func owner(of url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        switch url.host?.lowercased() {
        case "raw.githubusercontent.com": return parts.first
        case "api.github.com": return parts.count >= 2 && parts[0] == "repos" ? parts[1] : nil
        default: return nil
        }
    }
}
