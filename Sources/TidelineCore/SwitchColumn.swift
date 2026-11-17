import Foundation

/// The quick switcher's columns, in the order they sit. Each can be hidden
/// on its own, and one whose component is off stays hidden whatever it is
/// set to.
public enum SwitchColumn: String, CaseIterable, Identifiable, Sendable {
    case routines, browser, github, claude

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .routines: return "Routines"
        case .browser: return "Browser"
        case .github: return "GitHub"
        case .claude: return "Claude"
        }
    }

    /// The columns to show, in strip order: those chosen whose component is on.
    public static func shown(chosen: Set<SwitchColumn>, isOn: (SwitchColumn) -> Bool) -> [SwitchColumn] {
        allCases.filter { chosen.contains($0) && isOn($0) }
    }

    /// Four columns share the bar's width, so their rows are smaller.
    public static func isCompact(columns: Int) -> Bool { columns >= 4 }
}
