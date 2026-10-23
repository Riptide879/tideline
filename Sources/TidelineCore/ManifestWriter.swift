import Foundation

/// A manifest entry about to be added, as the catalog builds it.
public struct EntryDraft: Equatable {
    public var name: String
    public var summary: String?
    public var homepage: String?
    public var bundleIDs: [String]
    public var paths: [String]
    public var teamID: String?
    public var sources: [InstallSource]
    /// Nil leaves the section's default: on for apps, off for browsers.
    public var autoInstall: Bool?
    public var openAfterInstall: Bool
    public var isBrowser: Bool

    public init(name: String, summary: String? = nil, homepage: String? = nil, bundleIDs: [String] = [],
                paths: [String] = [], teamID: String? = nil, sources: [InstallSource] = [],
                autoInstall: Bool? = nil, openAfterInstall: Bool = false, isBrowser: Bool = false) {
        self.name = name
        self.summary = summary
        self.homepage = homepage
        self.bundleIDs = bundleIDs
        self.paths = paths
        self.teamID = teamID
        self.sources = sources
        self.autoInstall = autoInstall
        self.openAfterInstall = openAfterInstall
        self.isBrowser = isBrowser
    }

    public var section: String { isBrowser ? "browsers" : "apps" }
}

/// Changes to the manifest's text that keep everything else in it as it was:
/// comments, ordering, blank lines. Each result is parsed again before it is
/// returned, so a change that would not read back as intended is refused
/// rather than saved.
public enum ManifestWriter {
    public enum WriteError: LocalizedError, Equatable {
        case entryNotFound(String)
        case oneLineSection(String)
        case unexpectedResult(String)

        public var errorDescription: String? {
            switch self {
            case let .entryNotFound(key): return "There is no entry \(key) in the manifest."
            case let .oneLineSection(section):
                return "'\(section):' is written on one line, so Tideline cannot add to it. Rewrite it as a list in the editor."
            case let .unexpectedResult(detail): return "The edit did not come out as intended (\(detail)), so it was not made."
            }
        }
    }

    // MARK: Adding

    /// Adds `draft` at the end of its section (`apps:` or `browsers:`),
    /// creating the section if the manifest has none. Returns the new text
    /// and the id the entry was given.
    public static func adding(_ draft: EntryDraft, to text: String, atTop: Bool = false) throws -> (text: String, id: String) {
        let existing = try Manifest.parse(text).manifest
        let section = draft.section
        let taken = Set((draft.isBrowser ? existing.browsers.map(\.id) : existing.apps.map(\.id)))
        let base = Manifest.slug(draft.name)
        var id = base.isEmpty ? "app" : base
        var explicitID: String?
        if taken.contains(id) || base.isEmpty {
            var n = 2
            while taken.contains("\(id)-\(n)") { n += 1 }
            id = "\(id)-\(n)"
            explicitID = id
        }

        var lines = text.components(separatedBy: "\n")
        if let header = lines.firstIndex(where: { isHeader($0, section) }) {
            let afterColon = lines[header].dropFirst(section.count + 1).trimmingCharacters(in: .whitespaces)
            if afterColon == "[]" || afterColon.hasPrefix("[]") && afterColon.dropFirst(2).trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                lines[header] = "\(section):"
            } else if !afterColon.isEmpty && !afterColon.hasPrefix("#") {
                throw WriteError.oneLineSection(section)
            }

            let end = sectionEnd(after: header, in: lines)
            let firstItem = ((header + 1)..<end).first { isListItem(lines[$0]) }
            let indent = firstItem.map { String(lines[$0].prefix { $0 == " " }) } ?? "  "
            var block = entryYAML(draft, id: explicitID, indent: indent).components(separatedBy: "\n")
            if atTop, let firstItem {
                // Ahead of the first entry, after any comment that heads the section.
                block.append("")
                lines.insert(contentsOf: block, at: firstItem)
            } else {
                var insertAt = end
                while insertAt > header + 1, isBlank(lines[insertAt - 1]) || lines[insertAt - 1].hasPrefix("#") {
                    insertAt -= 1
                }
                if insertAt > header + 1 { block.insert("", at: 0) }
                if insertAt < lines.count, !isBlank(lines[insertAt]) { block.append("") }
                lines.insert(contentsOf: block, at: insertAt)
            }
        } else {
            while let last = lines.last, isBlank(last) { lines.removeLast() }
            lines += ["", "\(section):"] + entryYAML(draft, id: explicitID, indent: "  ").components(separatedBy: "\n") + [""]
        }

        let result = lines.joined(separator: "\n")
        let parsed = try Manifest.parse(result)
        let entries = draft.isBrowser ? parsed.manifest.browsers.map(\.app) : parsed.manifest.apps
        guard let added = entries.first(where: { $0.id == id }) else {
            throw WriteError.unexpectedResult(parsed.issues.map(\.message).first ?? "the new entry did not parse")
        }
        guard added.name == draft.name, added.sources == draft.sources else {
            throw WriteError.unexpectedResult("the entry read back differently")
        }
        return (result, id)
    }

    // MARK: Removing

    /// Removes one entry (`apps/<id>` or `browsers/<id>`), including comments
    /// inside it, but not the comments or blank lines that lead the next one.
    public static func removing(entry key: String, from text: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        let range = try entryRange(key, in: text, lines: lines)
        lines.removeSubrange(range)
        // Removing an entry between two blank lines leaves two in a row.
        let at = range.lowerBound
        if at > 0, at < lines.count, isBlank(lines[at - 1]), isBlank(lines[at]) { lines.remove(at: at) }

        let result = lines.joined(separator: "\n")
        let parsed = try Manifest.parse(result)
        guard parsed.entryLines[key] == nil else { throw WriteError.unexpectedResult("the entry is still there") }
        return result
    }

    // MARK: Setting one key

    /// Sets `key` to `value` (written as a YAML scalar) inside one entry,
    /// replacing an existing line for that key or adding one after its
    /// `bundle_id`.
    public static func setting(_ key: String, to value: String, inEntry entryKey: String, text: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        let range = try entryRange(entryKey, in: text, lines: lines)
        let first = lines[range.lowerBound]
        let dashColumn = first.prefix { $0 == " " }.count
        let keyIndent = String(repeating: " ", count: dashColumn + 2)
        let newLine = "\(keyIndent)\(key): \(scalar(value))"

        if first.dropFirst(dashColumn).hasPrefix("- \(key):") {
            lines[range.lowerBound] = String(repeating: " ", count: dashColumn) + "- \(key): \(scalar(value))"
        } else if let existing = range.dropFirst().first(where: { lines[$0].hasPrefix("\(keyIndent)\(key):") }) {
            lines[existing] = newLine
        } else {
            // After a one-line bundle_id reads naturally; otherwise after the name.
            let anchor = range.first { index in
                let line = lines[index]
                guard let colon = line.range(of: "bundle_id:") else { return false }
                let isKey = line.hasPrefix("\(keyIndent)bundle_id:") || line.dropFirst(dashColumn).hasPrefix("- bundle_id:")
                return isKey && !line[colon.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty
            } ?? range.lowerBound
            lines.insert(newLine, at: anchor + 1)
        }

        let result = lines.joined(separator: "\n")
        _ = try Manifest.parse(result)
        return result
    }

    // MARK: Writing YAML

    /// One entry as YAML, each line prefixed with `indent` (the indentation
    /// of the section's other `- ` items).
    public static func entryYAML(_ draft: EntryDraft, id: String? = nil, indent: String = "  ") -> String {
        var lines = ["- name: \(scalar(draft.name))"]
        func add(_ key: String, _ value: String) { lines.append("  \(key): \(value)") }
        func list(_ values: [String]) -> String { "[" + values.map(scalar).joined(separator: ", ") + "]" }

        if let id { add("id", scalar(id)) }
        if let summary = draft.summary, !summary.isEmpty { add("description", scalar(summary)) }
        if let homepage = draft.homepage, !homepage.isEmpty { add("homepage", scalar(homepage)) }
        if draft.bundleIDs.count == 1 { add("bundle_id", scalar(draft.bundleIDs[0])) }
        if draft.bundleIDs.count > 1 { add("bundle_id", list(draft.bundleIDs)) }
        if draft.paths.count == 1 { add("path", scalar(draft.paths[0])) }
        if draft.paths.count > 1 { add("path", list(draft.paths)) }
        if let teamID = draft.teamID { add("team_id", scalar(teamID)) }

        // Keys on the entry read best; a list is only needed when one kind of
        // source appears twice.
        let kinds = draft.sources.map(kind)
        if Set(kinds).count == kinds.count {
            for source in draft.sources { lines += sourceLines(source, prefix: "  ") }
        } else {
            lines.append("  sources:")
            for source in draft.sources {
                var item = sourceLines(source, prefix: "      ")
                item[0] = "    - " + item[0].dropFirst(6)
                lines += item
            }
        }

        if let auto = draft.autoInstall, auto != !draft.isBrowser { add("auto_install", auto ? "true" : "false") }
        if draft.openAfterInstall { add("open_after_install", "true") }
        return lines.map { indent + $0 }.joined(separator: "\n")
    }

    private static func sourceLines(_ source: InstallSource, prefix: String) -> [String] {
        switch source {
        case let .github(repo, asset, tag):
            var lines = ["\(prefix)github: \(scalar(repo))"]
            if let asset { lines.append("\(prefix)asset: \(quoted(asset))") }
            if let tag { lines.append("\(prefix)tag: \(scalar(tag))") }
            return lines
        case let .url(url, sha):
            var lines = ["\(prefix)url: \(scalar(url.absoluteString))"]
            if let sha { lines.append("\(prefix)sha256: \(sha)") }
            return lines
        case let .brew(cask):
            return ["\(prefix)brew: \(scalar(cask))"]
        case let .mas(id):
            return ["\(prefix)mas: \(id)"]
        }
    }

    private static func kind(_ source: InstallSource) -> String {
        switch source {
        case .github: return "github"
        case .url: return "url"
        case .brew: return "brew"
        case .mas: return "mas"
        }
    }

    /// Text as a YAML value: plain when it would read back as the same text,
    /// double-quoted otherwise (for a colon-space, a leading indicator, or
    /// something that would read as a number, boolean or null).
    public static func scalar(_ value: String) -> String {
        isSafePlain(value) ? value : quoted(value)
    }

    public static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    private static func isSafePlain(_ value: String) -> Bool {
        guard let first = value.first, value == value.trimmingCharacters(in: .whitespaces) else { return false }
        if "-?:,[]{}#&*!|>'\"%@`~".contains(first) { return false }
        if value.contains(": ") || value.contains(" #") || value.hasSuffix(":") { return false }
        if value.contains(where: { $0.isNewline || $0 == "\t" }) { return false }
        if ["true", "false", "yes", "no", "on", "off", "null"].contains(value.lowercased()) { return false }
        if Double(value.replacingOccurrences(of: "_", with: "")) != nil { return false }
        return true
    }

    // MARK: Lines

    private static func isHeader(_ line: String, _ section: String) -> Bool {
        guard line.hasPrefix("\(section):") else { return false }
        let rest = line.dropFirst(section.count + 1)
        return rest.isEmpty || rest.first == " " || rest.first == "#"
    }

    /// A line that starts the next top-level part of the file. A `- ` at the
    /// left margin is a list item that sits level with its key, not a new part.
    private static func isTopLevel(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return first != " " && first != "\t" && first != "#" && first != "-"
            || line == "---" || line.hasPrefix("--- ")
    }

    private static func sectionEnd(after header: Int, in lines: [String]) -> Int {
        ((header + 1)..<lines.count).first { isTopLevel(lines[$0]) } ?? lines.count
    }

    private static func isListItem(_ line: String) -> Bool {
        let trimmed = line.drop { $0 == " " }
        return trimmed == "-" || trimmed.hasPrefix("- ")
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func isComment(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("#")
    }

    /// Line indices of one entry: from its `- ` line up to the next item or
    /// section, less any blank lines and comments that lead what follows.
    private static func entryRange(_ key: String, in text: String, lines: [String]) throws -> Range<Int> {
        let parsed = try Manifest.parse(text)
        guard let line = parsed.entryLines[key], let section = key.split(separator: "/").first else {
            throw WriteError.entryNotFound(key)
        }
        let start = line - 1
        // Every item in the section counts as a boundary, including ones that
        // failed validation and so have no entry.
        let items = try YAML.parse(text)[String(section)]?.array ?? []
        let nextItem = items.map(\.line).filter { $0 > line }.min().map { $0 - 1 }
        let end = min(nextItem ?? lines.count, sectionEnd(after: start, in: lines))
        var trimmedEnd = end
        while trimmedEnd > start + 1, isBlank(lines[trimmedEnd - 1]) || isComment(lines[trimmedEnd - 1]) {
            trimmedEnd -= 1
        }
        return start..<trimmedEnd
    }
}
