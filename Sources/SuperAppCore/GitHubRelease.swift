import Foundation

/// The parts of a GitHub release that picking a download needs.
public struct GitHubRelease: Decodable, Equatable {
    public let tagName: String
    public let assets: [Asset]

    public struct Asset: Decodable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int?

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }

        public init(name: String, browserDownloadURL: URL, size: Int? = nil) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.size = size
        }
    }

    enum CodingKeys: String, CodingKey {
        case assets
        case tagName = "tag_name"
    }

    public init(tagName: String, assets: [Asset]) {
        self.tagName = tagName
        self.assets = assets
    }

    /// The API endpoint for the newest release, or for one tag.
    public static func apiURL(repo: String, tag: String?) -> URL {
        // A tag such as release/1.0 is one segment, so its slash is escaped.
        let segment = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let path = tag.map { "tags/\($0.addingPercentEncoding(withAllowedCharacters: segment) ?? $0)" } ?? "latest"
        return URL(string: "https://api.github.com/repos/\(repo)/releases/\(path)")!
    }
}

/// Chooses which file of a release to install.
public enum AssetSelector {
    /// File types SuperApp can install, most preferred first. A `.pkg` comes
    /// last because it needs an administrator password.
    static let installableSuffixes = [".dmg", ".zip", ".tar.gz", ".tgz", ".pkg"]

    /// Signatures, checksums, update deltas and other platforms' builds.
    static let noiseMarkers = [
        ".sha256", ".sha512", ".sig", ".asc", ".intoto", ".sigstore", ".cdx", ".blockmap",
        ".delta", "checksum", "symbols", "dsym", "linux", "windows", "win32", "win64",
        ".exe", ".msi", ".appimage", ".deb", ".rpm", "source code",
    ]

    /// With a pattern, the first asset matching it (glob, case-insensitive),
    /// preferring this Mac's architecture when several match. Without one, the
    /// most Mac-looking installable asset.
    public static func select(from assets: [GitHubRelease.Asset], pattern: String?,
                              arch: String = currentArch) -> GitHubRelease.Asset? {
        if let pattern {
            let matches = assets.filter { Glob.matches(pattern, $0.name) }
            return matches.max { score($0.name, arch: arch) < score($1.name, arch: arch) }
        }
        let candidates = assets.filter { asset in
            let name = asset.name.lowercased()
            return installableSuffixes.contains { name.hasSuffix($0) }
                && !noiseMarkers.contains { name.contains($0) }
        }
        // `max` keeps the first of equal scores, which is GitHub's upload order.
        return candidates.enumerated().max { lhs, rhs in
            let a = score(lhs.element.name, arch: arch), b = score(rhs.element.name, arch: arch)
            return a == b ? lhs.offset > rhs.offset : a < b
        }?.element
    }

    static func score(_ name: String, arch: String) -> Int {
        let name = name.lowercased()
        var score = 0
        for (marker, points) in [("mac", 3), ("darwin", 3), ("osx", 3), ("universal", 2)] where name.contains(marker) {
            score += points
        }
        let arm = ["arm64", "aarch64", "apple-silicon", "applesilicon"]
        let intel = ["x86_64", "x64", "amd64", "intel"]
        let native = arch == "arm64" ? arm : intel
        let foreign = arch == "arm64" ? intel : arm
        if native.contains(where: name.contains) { score += 4 }
        if foreign.contains(where: name.contains) { score -= 8 }
        if let rank = installableSuffixes.firstIndex(where: name.hasSuffix) {
            score += installableSuffixes.count - rank
        }
        return score
    }

    public static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
}

public enum Glob {
    /// Shell-style match (`*`, `?`, `[...]`), ignoring case.
    public static func matches(_ pattern: String, _ name: String) -> Bool {
        fnmatch(pattern, name, FNM_CASEFOLD) == 0
    }
}
