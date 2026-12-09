import Foundation

/// What's on screen when a request is sent, so "move the emails on this screen to Technology"
/// means exactly those. It only goes to the person's own paired Mac, over the same connection as
/// the rest of the mail; nothing else sees it.
public struct AskContext: Equatable, Sendable {
    public enum Screen: String, Sendable {
        case list, conversation, search
    }

    public struct Item: Equatable, Sendable {
        public var account: AccountID
        public var conversation: ConversationID
        public var from: String
        public var subject: String
        public var unread: Bool

        public init(account: AccountID, conversation: ConversationID, from: String, subject: String, unread: Bool) {
            self.account = account
            self.conversation = conversation
            self.from = AskContext.clip(from, to: AskContext.maxFrom)
            self.subject = AskContext.clip(subject, to: AskContext.maxSubject)
            self.unread = unread
        }

        public init(_ row: ListRow) {
            self.init(account: row.accountID, conversation: row.id, from: row.senders, subject: row.subject, unread: row.unread)
        }
    }

    public static let maxItems = 25
    /// The Mac refuses a larger `context` (400 `{"error":"context"}`).
    public static let maxBytes = 8192
    public static let maxFrom = 60
    public static let maxSubject = 80

    public var screen: Screen
    /// The header's title as shown ("All inboxes", "Work", "Receipts").
    public var title: String
    /// The place's account; nil for places across accounts ("All inboxes").
    public var account: AccountID?
    /// The current tab's name, nil where the place has no tabs.
    public var tab: String?
    /// The items are the person's selection, not just what's on screen.
    public var selected: Bool
    public var items: [Item]

    public init(screen: Screen, title: String, account: AccountID?, tab: String?, selected: Bool, items: [Item]) {
        self.screen = screen
        self.title = title
        self.account = account
        self.tab = tab
        self.selected = selected
        self.items = Array(items.prefix(Self.maxItems))
    }

    /// At most `limit` Unicode scalars (the Mac counts Rust `char`s), cut at a whole character.
    public static func clip(_ text: String, to limit: Int) -> String {
        var out = ""
        var count = 0
        for character in text {
            let n = character.unicodeScalars.count
            guard count + n <= limit else { break }
            out.append(character)
            count += n
        }
        return out
    }

    /// The context and its encoding, items dropped from the end until it's within `limit` bytes.
    /// Nil if even with no items it's too big.
    public func fitted(limit: Int = AskContext.maxBytes, encode: (AskContext) throws -> Data) rethrows -> (AskContext, Data)? {
        var trial = self
        while true {
            let data = try encode(trial)
            if data.count <= limit { return (trial, data) }
            if trial.items.isEmpty { return nil }
            trial.items.removeLast()
        }
    }
}