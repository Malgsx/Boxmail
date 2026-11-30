import Foundation

/// A day heading and its rows.
public struct ListSection: Identifiable, Sendable, Hashable {
    public var title: String
    public var rows: [ListRow]
    public var id: String { title }
}

/// A tab as the band shows it.
public struct TabDisplay: Identifiable, Sendable, Hashable {
    public var tab: ListTab
    public var title: String
    /// Nil when no count is true to show.
    public var count: Int?
    public var isCurrent: Bool
    public var id: ListTab { tab }
}

public enum ListRules {
    /// Rows (newest first) under their day headings, in order.
    public static func sections(_ rows: [ListRow], clock: MailClock) -> [ListSection] {
        var out: [ListSection] = []
        for row in rows {
            let title = clock.dayHeading(row.date)
            if out.last?.title == title {
                out[out.count - 1].rows.append(row)
            } else if let i = out.firstIndex(where: { $0.title == title }) {
                // Out-of-order dates (a sender's clock): keep one section per heading.
                out[i].rows.append(row)
            } else {
                out.append(ListSection(title: title, rows: [row]))
            }
        }
        return out
    }

    /// style.md "Tabs": the current tab is stronger text only; counts are unread, quiet and only
    /// when true: none during a first download, none beside the splits while a pinned label is
    /// on screen, never zero. A split with nothing in it hides unless it's on screen.
    public static func tabs(_ tabs: [TabInfo], current: ListTab, firstDownload: Bool) -> [TabDisplay] {
        let labelOnScreen = !current.isSplit
        return tabs.compactMap { info in
            let isCurrent = info.tab == current
            if info.tab.isSplit && info.total == 0 && !isCurrent { return nil }
            var count: Int? = info.unread > 0 ? info.unread : nil
            if firstDownload { count = nil }
            if labelOnScreen && info.tab.isSplit { count = nil }
            return TabDisplay(tab: info.tab, title: info.title, count: count, isCurrent: isCurrent)
        }
    }

    /// The account letter shows only where several accounts' mail is listed.
    public static func showsAccountLetters(_ rows: [ListRow]) -> Bool {
        Set(rows.map(\.accountID)).count > 1
    }

    /// The one quiet line of an empty list (mail/dir.rs `empty_note`, parts/list.rs): first
    /// syncs say so, the Mac offline says why, else "Nothing in …".
    public static func emptyLine(placeName: String, accounts: [Account], connection: ConnectionState.Status) -> String {
        let first = accounts.filter(\.firstSync)
        func named(_ list: [Account]) -> String { list.count == 1 ? list[0].name : "\(list.count) accounts" }
        let syncing = first.filter { $0.sync == .syncing }
        if !syncing.isEmpty { return "Syncing \(named(syncing))…" }
        let waiting = first.filter { $0.sync == .retrying }
        if !waiting.isEmpty { return "Waiting for \(named(waiting)) to be reachable." }
        let signIn = first.filter { $0.sync == .signInNeeded }
        if !signIn.isEmpty { return "\(named(signIn)) needs to be signed in again." }
        if case .offline = connection, !first.isEmpty { return Words.offlineLine }
        return Words.nothingIn(placeName)
    }

    /// The accounts whose trouble shows as a line under the band (offline is the Mac's, said once
    /// by the offline line instead).
    public static func troubled(_ accounts: [Account]) -> [Account] {
        accounts.filter { a in
            guard let t = a.trouble else { return false }
            return t.kind != .offline
        }
    }
}

/// Which messages of a conversation show in full (style.md "a message's text").
public enum ConversationRules {
    /// The newest, the newest unread (the one the engine reads first) and any the person
    /// unfolded show in full; the rest fold to a line.
    public static func openMessages(_ messages: [Message], unfolded: Set<MessageID>) -> Set<MessageID> {
        var open = unfolded
        if let last = messages.last { open.insert(last.id) }
        if let newestUnread = messages.last(where: \.unread) { open.insert(newestUnread.id) }
        return open
    }

    /// Where "New" goes: before the first unread message, if any comes after a read one.
    public static func firstNewIndex(_ messages: [Message]) -> Int? {
        guard let i = messages.firstIndex(where: \.unread), i > 0 else { return nil }
        return i
    }

    /// With six or more messages before the one read first, the conversation opens on it, with
    /// the folded message before it just under the band: that's the one to scroll to.
    public static func scrollAnchor(_ messages: [Message]) -> MessageID? {
        guard let target = messages.lastIndex(where: \.unread) ?? (messages.isEmpty ? nil : messages.count - 1) else { return nil }
        guard target >= 6 else { return nil }
        return messages[target - 1].id
    }

    // MARK: Order

    /// The messages in the order the reader shows them: newest on top (Apple Mail's "Most recent
    /// message on top"), or oldest first. Folding doesn't change with the order.
    public static func displayed(_ messages: [Message], newestFirst: Bool) -> [Message] {
        newestFirst ? Array(messages.reversed()) : messages
    }

    /// Where "New" goes in the shown order. Oldest first: before the first unread, if a read one
    /// comes before it. Newest first: above the newest unread (the new ones are on top), when
    /// there are read ones too.
    public static func firstNewIndex(_ messages: [Message], newestFirst: Bool) -> Int? {
        guard newestFirst else { return firstNewIndex(messages) }
        let shown = displayed(messages, newestFirst: true)
        guard let i = shown.firstIndex(where: \.unread), shown.contains(where: { !$0.unread }) else { return nil }
        return i
    }

    /// Where the conversation opens. Newest first, at the top: what's newest is already there.
    public static func scrollAnchor(_ messages: [Message], newestFirst: Bool) -> MessageID? {
        newestFirst ? nil : scrollAnchor(messages)
    }

    /// Quiet bars while a body loads: as many as its size suggests, three when unknown, at most
    /// twelve.
    public static func loadingBars(_ expected: Int?) -> Int {
        min(12, max(1, expected ?? 3))
    }
}
