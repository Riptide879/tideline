import Foundation

/// Compares app versions the way people write them: `1.10` is newer than
/// `1.9`, a leading `v` is ignored, and missing components count as zero, so
/// `2.0` and `2.0.0` are equal. Pre-release suffixes are ignored rather than
/// guessed at.
public enum Versions {
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = numericComponents(lhs), b = numericComponents(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    public static func isAtLeast(_ version: String, _ minimum: String) -> Bool {
        compare(version, minimum) != .orderedAscending
    }

    /// The leading dotted run of numbers: `v2.0.1-beta3` gives [2, 0, 1].
    static func numericComponents(_ version: String) -> [Int] {
        var text = Substring(version.trimmingCharacters(in: .whitespaces))
        if let first = text.first, first == "v" || first == "V" { text = text.dropFirst() }
        var components: [Int] = []
        var current = ""
        for char in text {
            if char.isASCII && char.isNumber {
                current.append(char)
            } else if char == ".", !current.isEmpty {
                components.append(Int(current) ?? 0)
                current = ""
            } else {
                break
            }
        }
        if !current.isEmpty { components.append(Int(current) ?? 0) }
        return components
    }
}
