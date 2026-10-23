import Foundation

/// A named set of changes made together, such as "Start Work": apps to quit,
/// open, open hidden and hide, then optionally the default browser, the
/// active GitHub account, and an Apple Shortcut to run (for a Focus, say).
///
/// Routines live in the manifest so both Macs share them:
///
/// ```yaml
/// routines:
///   - name: Start Work
///     open: [1Password, Claude]
///     open_hidden: [Mail, Notion, Slack]
///     browser: com.google.Chrome
///     github: work-account
/// ```
///
/// Apps are named the way Finder shows them ("Notion Calendar"), or by bundle
/// identifier when a name is ambiguous. An app missing on one Mac is skipped
/// there.
public struct Routine: Equatable, Identifiable {
    public var id: String
    public var name: String
    public var quit: [String]
    public var open: [String]
    public var openHidden: [String]
    public var hide: [String]
    /// Bundle identifier of the browser to make the default.
    public var browser: String?
    /// gh login to make the active GitHub account.
    public var github: String?
    /// Name of an Apple Shortcut to run last.
    public var shortcut: String?

    public init(id: String? = nil, name: String, quit: [String] = [], open: [String] = [], openHidden: [String] = [],
                hide: [String] = [], browser: String? = nil, github: String? = nil, shortcut: String? = nil) {
        self.id = id ?? Manifest.slug(name)
        self.name = name
        self.quit = quit
        self.open = open
        self.openHidden = openHidden
        self.hide = hide
        self.browser = browser
        self.github = github
        self.shortcut = shortcut
    }

    /// What one app does in this routine. An app appears under one action.
    public enum Action: String, CaseIterable, Identifiable {
        case open, openHidden = "open_hidden", hide, quit
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .open: return "Open"
            case .openHidden: return "Open hidden"
            case .hide: return "Hide"
            case .quit: return "Quit"
            }
        }
    }

    /// Every app with its action, in the order they run: quit first (so a
    /// routine that swaps one app for another never has both open), then
    /// open, open hidden, and hide.
    public var steps: [(app: String, action: Action)] {
        quit.map { ($0, .quit) } + open.map { ($0, .open) } + openHidden.map { ($0, .openHidden) } + hide.map { ($0, .hide) }
    }

    public mutating func setSteps(_ steps: [(app: String, action: Action)]) {
        quit = steps.filter { $0.action == .quit }.map(\.app)
        open = steps.filter { $0.action == .open }.map(\.app)
        openHidden = steps.filter { $0.action == .openHidden }.map(\.app)
        hide = steps.filter { $0.action == .hide }.map(\.app)
    }

    public var isEmpty: Bool { steps.isEmpty && browser == nil && github == nil && shortcut == nil }

    /// The link that runs it: from Shortcuts' "Open URL", a Focus automation,
    /// Raycast, a desktop button.
    public var link: URL { URL(string: "tideline://routine/\(id)")! }
}

extension Manifest {
    static let routineKeys: Set<String> = ["name", "id", "quit", "open", "open_hidden", "hide", "browser", "github", "shortcut"]

    static func parseRoutines(_ node: YAMLNode?, issues: inout [ManifestIssue]) throws -> [Routine] {
        guard let node, !node.isNull else { return [] }
        guard let items = node.array else {
            throw ManifestError.structure("'routines' should be a list of entries starting with '-', but it is \(node.kindName)")
        }
        var routines: [Routine] = []
        for (index, item) in items.enumerated() {
            let label = item["name"]?.string
            let path = "routines[\(index)]" + (label.map { " (\($0))" } ?? "") + " line \(item.line)"
            func fail(_ message: String) { issues.append(ManifestIssue(severity: .error, path: path, message: message + "; routine skipped")) }

            guard let pairs = item.pairs else { fail("should be a set of keys such as 'name:'"); continue }
            guard let name = label?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { fail("needs a 'name'"); continue }
            var routine = Routine(id: item["id"]?.string, name: name)
            if routines.contains(where: { $0.id == routine.id }) { fail("id '\(routine.id)' is already used"); continue }

            var problem: String?
            func list(_ key: String) -> [String] {
                guard let value = item[key], !value.isNull else { return [] }
                if let text = value.string { return [text.trimmingCharacters(in: .whitespaces)] }
                guard let values = value.array, values.allSatisfy({ $0.string != nil }) else {
                    problem = "'\(key)' should be a list of app names"
                    return []
                }
                return values.compactMap { $0.string?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            routine.quit = list("quit")
            routine.open = list("open")
            routine.openHidden = list("open_hidden")
            routine.hide = list("hide")
            routine.browser = item["browser"]?.string
            routine.github = item["github"]?.string
            routine.shortcut = item["shortcut"]?.string
            if let problem { fail(problem); continue }

            for (key, _) in pairs where !routineKeys.contains(key) {
                issues.append(ManifestIssue(severity: .warning, path: path, message: "unknown key '\(key)', ignored"))
            }
            routines.append(routine)
        }
        return routines
    }
}

extension ManifestWriter {
    /// Replaces the whole `routines:` section with `routines`, or adds one at
    /// the end. Everything else in the file stays as it was; comments inside
    /// the old routines section are not kept, so the section says so.
    public static func replacingRoutines(_ routines: [Routine], in text: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        var section = ["routines:", "  # Edited in Tideline (Settings > Routines), which rewrites this section."]
        for routine in routines { section += routineYAML(routine) }
        if routines.isEmpty { section[0] = "routines: []" }

        if let header = lines.firstIndex(where: { $0 == "routines:" || $0.hasPrefix("routines:") && ($0.dropFirst(9).first == " " || $0.dropFirst(9).first == "#") }) {
            var end = header + 1
            while end < lines.count && (lines[end].isEmpty || isPartOfSection(lines[end])) { end += 1 }
            // Leave the blank lines and comments that lead into what follows.
            while end > header + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty || lines[end - 1].hasPrefix("#") { end -= 1 }
            lines.replaceSubrange(header..<end, with: section)
        } else {
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            lines += [""] + section + [""]
        }

        let result = lines.joined(separator: "\n")
        let parsed = try Manifest.parse(result)
        guard parsed.manifest.routines == routines else {
            throw WriteError.unexpectedResult("the routines read back differently")
        }
        return result
    }

    /// A value inside `[...]`, where commas and brackets end it, so names
    /// containing them are quoted.
    static func flowScalar(_ value: String) -> String {
        value.contains(where: { ",[]{}#:\"'".contains($0) }) ? quoted(value) : scalar(value)
    }

    /// Lines inside a section: indented, list items level with the key, and
    /// comments. A top-level key ends it.
    private static func isPartOfSection(_ line: String) -> Bool {
        guard let first = line.first else { return true }
        return first == " " || first == "-" || first == "#"
    }

    static func routineYAML(_ routine: Routine) -> [String] {
        var lines = ["  - name: \(scalar(routine.name))"]
        if routine.id != Manifest.slug(routine.name) { lines.append("    id: \(scalar(routine.id))") }
        func list(_ key: String, _ values: [String]) {
            guard !values.isEmpty else { return }
            lines.append("    \(key): [" + values.map(flowScalar).joined(separator: ", ") + "]")
        }
        list("quit", routine.quit)
        list("open", routine.open)
        list("open_hidden", routine.openHidden)
        list("hide", routine.hide)
        if let browser = routine.browser { lines.append("    browser: \(scalar(browser))") }
        if let github = routine.github { lines.append("    github: \(scalar(github))") }
        if let shortcut = routine.shortcut { lines.append("    shortcut: \(scalar(shortcut))") }
        return lines
    }
}
