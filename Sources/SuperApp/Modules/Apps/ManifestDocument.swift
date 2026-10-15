import Foundation
import SuperAppCore

/// Reading and saving the manifest for editing, wherever it lives.
///
/// - A local file is read and written in place.
/// - A file on GitHub is read through the contents API, and saving commits
///   it there, quoting the version it was opened at, so a save made on top of
///   someone else's newer change is refused rather than overwriting it.
/// - Any other https source can be read but not saved.
enum ManifestDocument {
    enum Target: Equatable {
        case file(URL)
        case github(GitHubFile)
        case readOnly(URL)

        var label: String {
            switch self {
            case let .file(url): return url.path
            case let .github(file): return "\(file.repository) · \(file.branch) · \(file.path)"
            case let .readOnly(url): return url.absoluteString
            }
        }
    }

    struct Loaded {
        let text: String
        let target: Target
        /// The GitHub blob SHA this text came from; quoted when saving.
        let sha: String?
    }

    enum DocumentError: LocalizedError {
        /// The file on GitHub changed after it was opened.
        case conflict
        case notWritable(String)
        case readOnly
        case http(Int, String?)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .conflict:
                return "The manifest changed on GitHub after you opened it, so saving would overwrite that change."
            case let .notWritable(detail): return detail
            case .readOnly: return "This source can be read but not saved. Use a local file or a GitHub repository to edit in SuperApp."
            case let .http(code, message): return "GitHub answered HTTP \(code)" + (message.map { ": \($0)" } ?? ".")
            case let .unreadable(detail): return detail
            }
        }
    }

    static func target(for source: URL) -> Target {
        if source.isFileURL { return .file(source) }
        if let file = GitHubFile(url: source) { return .github(file) }
        return .readOnly(source)
    }

    // MARK: Loading

    static func load(from source: URL) async throws -> Loaded {
        let target = target(for: source)
        switch target {
        case let .file(url):
            let text = try String(contentsOf: url, encoding: .utf8)
            return Loaded(text: text, target: target, sha: nil)

        case let .github(file):
            var request = URLRequest(url: file.contentsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let signedIn = await GitHubAuth.authorize(&request) != nil
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if status == 404 && !signedIn {
                    throw DocumentError.unreadable("GitHub has no \(file.path) in \(file.repository) that SuperApp can see. If the repository is private, run `gh auth login` or add a token in Settings → Apps.")
                }
                throw DocumentError.http(status, githubMessage(data))
            }
            let content = try JSONDecoder().decode(GitHubContent.self, from: data)
            guard let text = content.text else { throw DocumentError.unreadable("GitHub returned \(file.path) in a form SuperApp cannot read.") }
            return Loaded(text: text, target: target, sha: content.sha)

        case let .readOnly(url):
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw DocumentError.http(status, nil) }
            return Loaded(text: String(decoding: data, as: UTF8.self), target: target, sha: nil)
        }
    }

    /// Whether the current GitHub credential may push to the repository:
    /// `permissions.push` in the repository's API answer, which GitHub only
    /// includes for a signed-in request. Nil when it cannot be told.
    static func canWrite(_ file: GitHubFile) async -> Bool? {
        var request = URLRequest(url: file.repositoryAPIURL, timeoutInterval: 20)
        request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard await GitHubAuth.authorize(&request) != nil else { return false }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let permissions = object["permissions"] as? [String: Any] else { return nil }
        return permissions["push"] as? Bool
    }

    // MARK: Changing

    /// Loads the newest version, applies `change` to its text, and saves on
    /// top of that version. If someone else saved in between, it starts over
    /// once with their version, since a change such as "add this entry"
    /// applies just as well to it. Returns the saved text.
    static func modify(source: URL, message: String, change: (String) throws -> String) async throws -> String {
        for attempt in 1...2 {
            let loaded = try await load(from: source)
            if case .readOnly = loaded.target { throw DocumentError.readOnly }
            let updated = try change(loaded.text)
            guard updated != loaded.text else { return updated }
            _ = try Manifest.parse(updated)
            do {
                _ = try await save(updated, to: loaded.target, sha: loaded.sha, message: message)
                return updated
            } catch DocumentError.conflict where attempt == 1 {
                continue
            }
        }
        throw DocumentError.conflict
    }

    // MARK: Saving

    /// Saves `text`. For GitHub, commits it with `message` on top of `sha`
    /// and returns the new blob SHA and a short commit id.
    static func save(_ text: String, to target: Target, sha: String?, message: String) async throws -> (sha: String?, commit: String?) {
        switch target {
        case let .file(url):
            try text.write(to: url, atomically: true, encoding: .utf8)
            return (nil, nil)

        case let .github(file):
            var request = URLRequest(url: file.updateURL, timeoutInterval: 30)
            request.httpMethod = "PUT"
            request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try GitHubContent.updateBody(text: text, sha: sha, branch: file.branch, message: message)
            guard await GitHubAuth.authorize(&request) != nil else {
                throw DocumentError.notWritable("Saving to GitHub needs a sign-in: run `gh auth login`, or add a token with write access in Settings → Apps.")
            }

            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200, 201:
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let newSHA = (object?["content"] as? [String: Any])?["sha"] as? String
                let commit = ((object?["commit"] as? [String: Any])?["sha"] as? String).map { String($0.prefix(7)) }
                return (newSHA, commit)
            case 409:
                throw DocumentError.conflict
            case 422 where githubMessage(data)?.localizedCaseInsensitiveContains("sha") == true:
                throw DocumentError.conflict
            case 401, 403, 404:
                throw DocumentError.notWritable(
                    "GitHub refused the save (HTTP \(status)): the credential SuperApp is using cannot write to \(file.repository). "
                        + "A fine-grained token needs Contents: Read and write; the `gh` login has it."
                )
            default:
                throw DocumentError.http(status, githubMessage(data))
            }

        case .readOnly:
            throw DocumentError.readOnly
        }
    }

    private static func githubMessage(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
    }
}
