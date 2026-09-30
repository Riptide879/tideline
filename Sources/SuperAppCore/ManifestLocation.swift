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
        guard raw.host == "raw.githubusercontent.com" else { return nil }
        var parts = raw.path.split(separator: "/").map(String.init)
        guard parts.count >= 4 else { return nil }
        let owner = parts.removeFirst(), repo = parts.removeFirst()
        // Newer raw links spell the branch as refs/heads/<branch>.
        if parts.count >= 3, parts[0] == "refs", parts[1] == "heads" { parts.removeFirst(2) }
        let branch = parts.removeFirst()
        guard !parts.isEmpty else { return nil }
        return URL(string: "https://github.com/\(owner)/\(repo)/edit/\(branch)/\(parts.joined(separator: "/"))")
    }
}
