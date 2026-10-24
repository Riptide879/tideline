import Foundation

/// The quick switcher strip's measurements, shared by its window (which
/// sizes itself before showing, so nothing jumps) and its view (which fills
/// it). `room` is the height available, `.infinity` when nothing limits it.
public enum SwitchStripLayout {
    public static let rowHeight: CGFloat = 36
    /// How far rows shrink to fit the room before the columns scroll.
    public static let smallestRowHeight: CGFloat = 30
    public static let headerHeight: CGFloat = 24
    public static let padding: CGFloat = 10
    public static let statusHeight: CGFloat = 22
    /// Rows a column shows before it scrolls.
    public static let visibleRows = 6

    private static func rowSpace(room: CGFloat, status: Bool) -> CGFloat {
        room - padding * 2 - headerHeight - (status ? statusHeight : 0)
    }

    private static func shown(_ rows: Int) -> Int { min(max(rows, 1), visibleRows) }

    /// Full height when there is room; a little shorter so every row fits;
    /// never less than the smallest.
    public static func rowHeight(rows: Int, room: CGFloat, status: Bool) -> CGFloat {
        let space = rowSpace(room: room, status: status)
        guard space.isFinite else { return rowHeight }
        return min(rowHeight, max(smallestRowHeight, (space / CGFloat(shown(rows))).rounded(.down)))
    }

    /// Whole rows only: when they cannot all fit, the rest scroll.
    public static func columnsHeight(rows: Int, room: CGFloat, status: Bool) -> CGFloat {
        let height = rowHeight(rows: rows, room: room, status: status)
        let space = rowSpace(room: room, status: status)
        // Unlimited room fits every row; dividing it would be infinite.
        let fitting = space.isFinite ? max(1, Int(space / height)) : visibleRows
        return headerHeight + CGFloat(min(shown(rows), fitting)) * height
    }

    public static func height(rows: Int, room: CGFloat, status: Bool) -> CGFloat {
        padding * 2 + columnsHeight(rows: rows, room: room, status: status) + (status ? statusHeight : 0)
    }
}
