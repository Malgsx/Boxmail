import Foundation
import CoreGraphics

/// How rows filed into a folder leave the list: each lifts, shrinks into a small glass card and
/// arcs up into the folder's tab, one after another, and the tab counts them in.
public enum MoveAnimation {
    /// One row's trip, in seconds.
    public static let flight = 0.62
    /// Between one row's start and the next's.
    public static let gap = 0.08
}

/// When each row of a move sets off: the first few one after another, the rest together with the
/// last of those, so the whole move ends within `cap` however many rows go.
public enum MoveStagger {
    public static let cap = 1.2
    public static let staggered = 6

    public static func delays(count: Int, flight: Double, gap: Double, staggered: Int = staggered, cap: Double = cap) -> [Double] {
        let latest = max(0, cap - flight)
        return (0..<max(0, count)).map { i in min(Double(min(i, max(1, staggered) - 1)) * gap, latest) }
    }

    /// When the last row lands.
    public static func total(count: Int, flight: Double, gap: Double) -> Double {
        (delays(count: count, flight: flight, gap: gap).max() ?? 0) + (count > 0 ? flight : 0)
    }
}

/// After an Ask, the app learns only that the list changed. This works out where the rows that
/// left went: the folder tab whose count rose (by as many as left, if several rose), else a
/// folder tab the answer or request names. Nil when it can't tell: the rows then just leave.
public enum MoveInference {
    public static func destination(goneCount: Int, before: [TabInfo], after: [TabInfo], current: ListTab?, hints: [String]) -> ListTab? {
        guard goneCount > 0 else { return nil }
        let folders = after.filter { !$0.tab.isSplit && $0.tab != current }
        let rises: [(tab: ListTab, by: Int)] = folders.compactMap { tab in
            guard let was = before.first(where: { $0.tab == tab.tab }) else { return nil }
            let by = tab.total - was.total
            return by > 0 ? (tab.tab, by) : nil
        }
        if rises.count == 1 { return rises[0].tab }
        if rises.count > 1 {
            return (rises.first { $0.by == goneCount } ?? rises.max { $0.by < $1.by })?.tab
        }
        // No count moved (the tab's count is unread only, or the folder isn't a tab): the name.
        let text = hints.joined(separator: "\n")
        let named = folders
            .sorted { $0.title.count > $1.title.count }
            .first { folder in
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: folder.title) + "\\b"
                return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
        return named?.tab
    }
}

/// A move under way: the rows that left (as they looked, and where they were on screen) and the
/// tab they're going into.
public struct MoveFlight: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let rows: [ListRow]
    public let frames: [ConversationID: CGRect]
    public let destination: ListTab
    /// The tab's count already includes them (the list was reloaded): it's shown lower and ticks
    /// up as each lands.
    public let countsIncludeThem: Bool
}