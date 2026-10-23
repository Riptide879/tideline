import Foundation

/// A small YAML reader for hand-edited config files such as the Tideline
/// manifest.
///
/// It covers what those files actually use: block mappings and lists (including
/// `- key: value` items and lists indented level with their key), plain, single-
/// and double-quoted scalars, `|` and `>` block scalars, one-line `[...]` and
/// `{...}` flow collections, and comments.
///
/// It deliberately rejects anchors, aliases, tags and multiple documents with an
/// error naming the line, rather than guessing. A config file that silently means
/// something other than what it says is worse than one that refuses to load.
public enum YAML {
    public static func parse(_ text: String) throws -> YAMLNode {
        var parser = try YAMLParser(text: text)
        return try parser.parseDocument()
    }
}

public struct YAMLError: Error, Equatable, CustomStringConvertible {
    public let line: Int
    public let message: String

    public init(line: Int, _ message: String) {
        self.line = line
        self.message = message
    }

    public var description: String { "line \(line): \(message)" }
}

/// One parsed value. Mappings keep document order, so "the first source listed
/// wins" is something a file can express.
public struct YAMLNode {
    public enum Value {
        case null
        /// `plain` is false for quoted scalars, which are never read as a
        /// number, boolean or null: `"yes"` stays the string "yes".
        case scalar(String, plain: Bool)
        case sequence([YAMLNode])
        case mapping([(key: String, value: YAMLNode)])
    }

    public let value: Value
    /// 1-based line the value starts on, for error messages.
    public let line: Int

    public init(_ value: Value, line: Int) {
        self.value = value
        self.line = line
    }
}

extension YAMLNode {
    public var isNull: Bool {
        if case .null = value { return true }
        return false
    }

    /// The scalar's text, whatever it looks like. Numbers come back as written,
    /// so a version such as `1.10` is not flattened to `1.1`.
    public var string: String? {
        if case let .scalar(text, _) = value { return text }
        return nil
    }

    public var bool: Bool? {
        guard case let .scalar(text, plain) = value, plain else { return nil }
        switch text.lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        default: return nil
        }
    }

    public var int: Int? {
        guard case let .scalar(text, plain) = value, plain else { return nil }
        return Int(text.replacingOccurrences(of: "_", with: ""))
    }

    public var double: Double? {
        guard case let .scalar(text, plain) = value, plain else { return nil }
        return Double(text.replacingOccurrences(of: "_", with: ""))
    }

    public var array: [YAMLNode]? {
        if case let .sequence(items) = value { return items }
        return nil
    }

    public var pairs: [(key: String, value: YAMLNode)]? {
        if case let .mapping(pairs) = value { return pairs }
        return nil
    }

    public subscript(key: String) -> YAMLNode? {
        pairs?.first { $0.key == key }?.value
    }

    /// What the value is, in the words an error message should use.
    public var kindName: String {
        switch value {
        case .null: return "nothing"
        case .scalar: return "a single value"
        case .sequence: return "a list"
        case .mapping: return "a set of keys"
        }
    }
}

// MARK: - Parser

private struct YAMLLine {
    let number: Int
    var indent: Int
    /// Comment-stripped, trailing whitespace removed. Empty for blank lines
    /// and comment-only lines.
    var content: String
    /// Untouched text, which block scalars read from.
    let raw: String
    /// Leading whitespace contains a tab, which YAML forbids for indentation.
    let tabIndented: Bool
}

private struct YAMLParser {
    private var lines: [YAMLLine] = []
    private var index = 0

    init(text: String) throws {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

        var sawContent = false
        for (offset, rawSub) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let raw = String(rawSub)
            let number = offset + 1
            let indent = raw.prefix { $0 == " " }.count
            let afterIndent = raw.dropFirst(indent)
            let tabIndented = afterIndent.first == "\t"
            var content = stripComment(String(afterIndent)).trimmingTrailingWhitespace()
            if tabIndented { content = content.trimmingCharacters(in: .whitespaces) }

            if indent == 0, content == "---" || content.hasPrefix("--- ") {
                if sawContent { throw YAMLError(line: number, "multiple documents ('---') are not supported") }
                let rest = content.dropFirst(3).trimmingCharacters(in: .whitespaces)
                guard rest.isEmpty else {
                    throw YAMLError(line: number, "put content on the line after '---'")
                }
                content = ""
            } else if indent == 0, content == "..." {
                break
            }
            if !content.isEmpty { sawContent = true }
            lines.append(YAMLLine(
                number: number, indent: indent, content: content, raw: raw, tabIndented: tabIndented
            ))
        }
    }

    mutating func parseDocument() throws -> YAMLNode {
        guard let first = try nextContentIndex() else { return YAMLNode(.null, line: 1) }
        index = first
        let root = try parseNode(at: lines[first].indent)
        if let extra = try nextContentIndex() {
            throw YAMLError(line: lines[extra].number, "unexpected content; check the indentation")
        }
        return root
    }

    /// Index of the next line with content, at or after `index`.
    private func nextContentIndex() throws -> Int? {
        var i = index
        while i < lines.count {
            if !lines[i].content.isEmpty {
                if lines[i].tabIndented {
                    throw YAMLError(line: lines[i].number, "indent with spaces, not tabs")
                }
                return i
            }
            i += 1
        }
        return nil
    }

    /// Parses the value that starts on the current line, which is at `indent`.
    private mutating func parseNode(at indent: Int) throws -> YAMLNode {
        let line = lines[index]
        if isSequenceItem(line.content) { return try parseSequence(at: indent) }
        if try splitKey(line.content, line: line.number) != nil { return try parseMapping(at: indent) }
        index += 1
        if isBlockScalarHeader(line.content) {
            throw YAMLError(line: line.number, "a '|' or '>' block must follow a key or '-'")
        }
        return try parseInline(line.content, line: line.number)
    }

    private mutating func parseMapping(at indent: Int) throws -> YAMLNode {
        var pairs: [(key: String, value: YAMLNode)] = []
        var seen = Set<String>()
        let startLine = lines[index].number

        while let i = try nextContentIndex() {
            let line = lines[i]
            if line.indent < indent { break }
            if line.indent > indent {
                throw YAMLError(line: line.number, "unexpected indentation")
            }
            if isSequenceItem(line.content) {
                throw YAMLError(line: line.number, "found a list item where a 'key: value' line was expected")
            }
            guard let (key, rest) = try splitKey(line.content, line: line.number) else {
                throw YAMLError(line: line.number, "expected 'key: value'")
            }
            guard seen.insert(key).inserted else {
                throw YAMLError(line: line.number, "duplicate key '\(key)'")
            }
            index = i + 1

            let value: YAMLNode
            if rest.isEmpty {
                value = try parseNestedValue(parentIndent: indent, line: line.number, allowIndentlessList: true)
            } else if isBlockScalarHeader(rest) {
                value = try parseBlockScalar(header: rest, parentIndent: indent, line: line.number)
            } else {
                value = try foldContinuation(of: try parseInline(rest, line: line.number), parentIndent: indent)
            }
            pairs.append((key, value))
        }
        return YAMLNode(.mapping(pairs), line: startLine)
    }

    private mutating func parseSequence(at indent: Int) throws -> YAMLNode {
        var items: [YAMLNode] = []
        let startLine = lines[index].number

        while let i = try nextContentIndex() {
            let line = lines[i]
            if line.indent < indent { break }
            if line.indent > indent {
                throw YAMLError(line: line.number, "unexpected indentation")
            }
            // A key at this indent ends a list that sat level with its parent key.
            guard isSequenceItem(line.content) else { break }

            let afterDash = line.content.dropFirst()
            let gap = afterDash.prefix { $0 == " " }.count
            let rest = String(afterDash.dropFirst(gap))
            let column = indent + 1 + gap

            if rest.isEmpty {
                index = i + 1
                items.append(try parseNestedValue(parentIndent: indent, line: line.number, allowIndentlessList: false))
            } else if try isSequenceItem(rest) || splitKey(rest, line: line.number) != nil {
                // `- key: value` or `- - item`: re-read the rest of the line as
                // though it started at its own column, so the lines below it
                // line up with the key.
                lines[i].indent = column
                lines[i].content = rest
                index = i
                items.append(try parseNode(at: column))
            } else if isBlockScalarHeader(rest) {
                index = i + 1
                items.append(try parseBlockScalar(header: rest, parentIndent: indent, line: line.number))
            } else {
                index = i + 1
                items.append(try parseInline(rest, line: line.number))
            }
        }
        return YAMLNode(.sequence(items), line: startLine)
    }

    /// The value for a `key:` or `-` with nothing after it: whatever is
    /// indented beneath, or null.
    private mutating func parseNestedValue(parentIndent: Int, line: Int, allowIndentlessList: Bool) throws -> YAMLNode {
        guard let j = try nextContentIndex() else { return YAMLNode(.null, line: line) }
        let next = lines[j]
        if next.indent > parentIndent {
            index = j
            return try parseNode(at: next.indent)
        }
        if allowIndentlessList, next.indent == parentIndent, isSequenceItem(next.content) {
            index = j
            return try parseSequence(at: parentIndent)
        }
        return YAMLNode(.null, line: line)
    }

    /// A plain value may wrap onto more-indented lines; they join with spaces.
    /// A more-indented line that looks like a key or list item is almost
    /// always a mis-indent, so that is reported instead of swallowed.
    private mutating func foldContinuation(of node: YAMLNode, parentIndent: Int) throws -> YAMLNode {
        guard case let .scalar(text, plain: true) = node.value else { return node }
        var folded = text
        while let j = try nextContentIndex(), lines[j].indent > parentIndent {
            let next = lines[j]
            if try isSequenceItem(next.content) || splitKey(next.content, line: next.number) != nil {
                throw YAMLError(line: next.number, "unexpected indentation")
            }
            folded += " " + next.content.trimmingCharacters(in: .whitespaces)
            index = j + 1
        }
        return YAMLNode(.scalar(folded, plain: true), line: node.line)
    }

    // MARK: Block scalars

    private func isBlockScalarHeader(_ text: String) -> Bool {
        guard let first = text.first, first == "|" || first == ">" else { return false }
        return text.dropFirst().allSatisfy { $0 == "+" || $0 == "-" || $0.isNumber }
    }

    private mutating func parseBlockScalar(header: String, parentIndent: Int, line: Int) throws -> YAMLNode {
        enum Chomp { case clip, strip, keep }
        let folded = header.first == ">"
        var chomp = Chomp.clip
        var explicitIndent: Int?
        for char in header.dropFirst() {
            switch char {
            case "+": chomp = .keep
            case "-": chomp = .strip
            default: explicitIndent = char.wholeNumberValue
            }
        }

        var contentIndent = explicitIndent.map { parentIndent + $0 }
        var collected: [String] = []
        var i = index
        while i < lines.count {
            let raw = lines[i].raw
            if raw.trimmingCharacters(in: .whitespaces).isEmpty {
                collected.append("")
                i += 1
                continue
            }
            let indent = raw.prefix { $0 == " " }.count
            if contentIndent == nil {
                if indent <= parentIndent { break }
                contentIndent = indent
            }
            guard let contentIndent, indent >= contentIndent else { break }
            collected.append(String(raw.dropFirst(contentIndent)))
            i += 1
        }
        index = i

        let trailingBlanks = collected.reversed().prefix { $0.isEmpty }.count
        let body = Array(collected.dropLast(trailingBlanks))

        var text: String
        if folded {
            text = ""
            var previousWasText = false
            for bodyLine in body {
                if bodyLine.isEmpty {
                    text += "\n"
                    previousWasText = false
                } else if bodyLine.first == " " {
                    // More-indented lines keep their line breaks.
                    if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
                    text += bodyLine + "\n"
                    previousWasText = false
                } else {
                    if previousWasText { text += " " }
                    text += bodyLine
                    previousWasText = true
                }
            }
            while text.hasSuffix("\n") { text.removeLast() }
        } else {
            text = body.joined(separator: "\n")
        }

        switch chomp {
        case .strip: break
        case .clip: if !body.isEmpty { text += "\n" }
        case .keep: if !body.isEmpty { text += "\n" + String(repeating: "\n", count: trailingBlanks) }
        }
        return YAMLNode(.scalar(text, plain: false), line: line)
    }

    // MARK: Lines

    private func isSequenceItem(_ content: String) -> Bool {
        content == "-" || content.hasPrefix("- ")
    }

    /// Splits `key: rest` at the first colon followed by a space or the end of
    /// the line. Returns nil when the text is not a mapping entry, so a URL
    /// such as `https://example.com` stays a plain value.
    private func splitKey(_ content: String, line: Int) throws -> (String, String)? {
        guard let first = content.first else { return nil }
        if first == "[" || first == "{" { return nil }
        if content == "?" || content.hasPrefix("? ") {
            throw YAMLError(line: line, "complex keys ('? ') are not supported")
        }

        if first == "\"" || first == "'" {
            let chars = Array(content)
            var pos = 0
            let key = try first == "\""
                ? parseDoubleQuoted(chars, &pos, line: line)
                : parseSingleQuoted(chars, &pos, line: line)
            let after = String(chars[pos...]).trimmingCharacters(in: .whitespaces)
            guard after.hasPrefix(":"), after.count == 1 || after.dropFirst().first == " " else { return nil }
            return (key, after.dropFirst().trimmingCharacters(in: .whitespaces))
        }

        let chars = Array(content)
        for pos in chars.indices where chars[pos] == ":" {
            let atEnd = pos == chars.count - 1
            if atEnd || chars[pos + 1] == " " {
                let key = String(chars[..<pos]).trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { return nil }
                let rest = atEnd ? "" : String(chars[(pos + 1)...]).trimmingCharacters(in: .whitespaces)
                return (key, rest)
            }
        }
        return nil
    }

    // MARK: Inline values

    private func parseInline(_ text: String, line: Int) throws -> YAMLNode {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let first = text.first else { return YAMLNode(.null, line: line) }
        let chars = Array(text)

        switch first {
        case "[", "{":
            var flow = FlowParser(chars: chars, line: line)
            let node = try flow.parseValue()
            flow.skipSpaces()
            guard flow.atEnd else { throw YAMLError(line: line, "unexpected text after the closing bracket") }
            return node
        case "\"", "'":
            var pos = 0
            let value = try first == "\""
                ? parseDoubleQuoted(chars, &pos, line: line)
                : parseSingleQuoted(chars, &pos, line: line)
            guard String(chars[pos...]).trimmingCharacters(in: .whitespaces).isEmpty else {
                throw YAMLError(line: line, "unexpected text after the closing quote")
            }
            return YAMLNode(.scalar(value, plain: false), line: line)
        case "&", "*":
            throw YAMLError(line: line, "anchors and aliases ('&', '*') are not supported")
        case "!":
            throw YAMLError(line: line, "tags ('!') are not supported; quote the value if it starts with '!'")
        case "@", "`":
            throw YAMLError(line: line, "a value cannot start with '\(first)'; put it in quotes")
        default:
            return plainScalar(text, line: line)
        }
    }
}

// MARK: - Flow collections

private struct FlowParser {
    let chars: [Character]
    let line: Int
    var pos = 0

    init(chars: [Character], line: Int) {
        self.chars = chars
        self.line = line
    }

    var atEnd: Bool { pos >= chars.count }
    private var peek: Character? { atEnd ? nil : chars[pos] }

    mutating func skipSpaces() {
        while let c = peek, c == " " || c == "\t" { pos += 1 }
    }

    mutating func parseValue() throws -> YAMLNode {
        skipSpaces()
        guard let c = peek else { throw YAMLError(line: line, "expected a value") }
        switch c {
        case "[": return try parseList()
        case "{": return try parseMap()
        case "\"": return YAMLNode(.scalar(try parseDoubleQuoted(chars, &pos, line: line), plain: false), line: line)
        case "'": return YAMLNode(.scalar(try parseSingleQuoted(chars, &pos, line: line), plain: false), line: line)
        default:
            let start = pos
            while let c = peek, !",]}".contains(c) { pos += 1 }
            let text = String(chars[start..<pos]).trimmingCharacters(in: .whitespaces)
            return plainScalar(text, line: line)
        }
    }

    private mutating func parseList() throws -> YAMLNode {
        pos += 1
        var items: [YAMLNode] = []
        while true {
            skipSpaces()
            guard let c = peek else { throw unterminated("[") }
            if c == "]" { pos += 1; break }
            items.append(try parseValue())
            skipSpaces()
            guard let next = peek else { throw unterminated("[") }
            if next == "," { pos += 1; continue }
            if next == "]" { pos += 1; break }
            throw YAMLError(line: line, "expected ',' or ']' in a list")
        }
        return YAMLNode(.sequence(items), line: line)
    }

    private mutating func parseMap() throws -> YAMLNode {
        pos += 1
        var pairs: [(key: String, value: YAMLNode)] = []
        while true {
            skipSpaces()
            guard let c = peek else { throw unterminated("{") }
            if c == "}" { pos += 1; break }

            let key = try parseKey()
            if pairs.contains(where: { $0.key == key }) {
                throw YAMLError(line: line, "duplicate key '\(key)'")
            }
            skipSpaces()
            var value = YAMLNode(.null, line: line)
            if peek == ":" {
                pos += 1
                skipSpaces()
                if let next = peek, next != ",", next != "}" { value = try parseValue() }
            }
            pairs.append((key, value))

            skipSpaces()
            guard let next = peek else { throw unterminated("{") }
            if next == "," { pos += 1; continue }
            if next == "}" { pos += 1; break }
            throw YAMLError(line: line, "expected ',' or '}' in a map")
        }
        return YAMLNode(.mapping(pairs), line: line)
    }

    private mutating func parseKey() throws -> String {
        if peek == "\"" { return try parseDoubleQuoted(chars, &pos, line: line) }
        if peek == "'" { return try parseSingleQuoted(chars, &pos, line: line) }
        let start = pos
        while let c = peek {
            if c == "," || c == "}" { break }
            if c == ":" {
                let next = pos + 1 < chars.count ? chars[pos + 1] : " "
                if next == " " || next == "," || next == "}" { break }
            }
            pos += 1
        }
        let key = String(chars[start..<pos]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { throw YAMLError(line: line, "expected a key") }
        return key
    }

    private func unterminated(_ bracket: String) -> YAMLError {
        YAMLError(line: line, "unterminated '\(bracket)'; lists and maps in brackets must fit on one line")
    }
}

// MARK: - Scalars

private func plainScalar(_ text: String, line: Int) -> YAMLNode {
    switch text {
    case "", "~", "null", "Null", "NULL": return YAMLNode(.null, line: line)
    default: return YAMLNode(.scalar(text, plain: true), line: line)
    }
}

private func parseDoubleQuoted(_ chars: [Character], _ pos: inout Int, line: Int) throws -> String {
    pos += 1
    var out = ""
    while pos < chars.count {
        let c = chars[pos]
        pos += 1
        if c == "\"" { return out }
        guard c == "\\" else { out.append(c); continue }
        guard pos < chars.count else { break }
        let e = chars[pos]
        pos += 1
        switch e {
        case "n": out.append("\n")
        case "t": out.append("\t")
        case "r": out.append("\r")
        case "0": out.append("\0")
        case "\"", "\\", "/", " ": out.append(e)
        case "u", "x":
            let length = e == "u" ? 4 : 2
            guard pos + length <= chars.count,
                  let code = UInt32(String(chars[pos..<(pos + length)]), radix: 16),
                  let scalar = Unicode.Scalar(code)
            else { throw YAMLError(line: line, "invalid '\\\(e)' escape") }
            out.unicodeScalars.append(scalar)
            pos += length
        default:
            throw YAMLError(line: line, "unknown escape '\\\(e)'; use '\\\\' for a backslash")
        }
    }
    throw YAMLError(line: line, "unterminated double-quoted string")
}

private func parseSingleQuoted(_ chars: [Character], _ pos: inout Int, line: Int) throws -> String {
    pos += 1
    var out = ""
    while pos < chars.count {
        let c = chars[pos]
        pos += 1
        if c == "'" {
            // '' is an escaped quote.
            if pos < chars.count, chars[pos] == "'" {
                out.append("'")
                pos += 1
                continue
            }
            return out
        }
        out.append(c)
    }
    throw YAMLError(line: line, "unterminated single-quoted string")
}

/// Removes a trailing `# comment`. A `#` only starts a comment at the start of
/// the text or after whitespace, and never inside quotes, so `C#` and
/// `"#hashtag"` survive. A quote only opens a string where a value can begin,
/// so the apostrophe in `it's` does not.
private func stripComment(_ text: String) -> String {
    var inSingle = false, inDouble = false
    var previous: Character = " "
    var chars = Array(text)
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if inDouble {
            if c == "\\" { i += 2; previous = "x"; continue }
            if c == "\"" { inDouble = false }
        } else if inSingle {
            if c == "'" { inSingle = false }
        } else if c == "#", previous == " " || previous == "\t" {
            chars.removeSubrange(i...)
            break
        } else if " \t[{,:".contains(previous) || i == 0 {
            if c == "\"" { inDouble = true } else if c == "'" { inSingle = true }
        }
        previous = c
        i += 1
    }
    return String(chars)
}

extension String {
    fileprivate func trimmingTrailingWhitespace() -> String {
        var s = Substring(self)
        while let last = s.last, last == " " || last == "\t" { s.removeLast() }
        return String(s)
    }
}

extension YAMLError: LocalizedError {
    public var errorDescription: String? { description }
}
