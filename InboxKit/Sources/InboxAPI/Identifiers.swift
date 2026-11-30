import Foundation

/// A string identifier the service hands out. Each kind is its own type so a conversation id can
/// never be passed where a message id is wanted (the service would answer `Invalid`, see
/// "Conversation ids and message ids look alike" in api.md). All of them travel as bare strings.
public protocol InboxStringID: RawRepresentable, Hashable, Sendable, Codable, Comparable,
    ExpressibleByStringLiteral, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
}

public extension InboxStringID {
    init(_ rawValue: String) { self.init(rawValue: rawValue) }
    init(stringLiteral value: String) { self.init(rawValue: value) }
    var description: String { rawValue }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// An account, such as `"alpha"` (`AccountInfo.id`, `Key.account`).
public struct AccountID: InboxStringID {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// A conversation (thread): `Key.id` and a row's `facts.id`, e.g. `"alpha:g:t:1a22…"`.
public struct ConversationID: InboxStringID {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// One message: a reader's `header.id`, an arrival's `message`, e.g. `"alpha:g:m:1a22…"`.
/// Never a conversation id.
public struct MessageID: InboxStringID {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// A mailbox or list scope: a `BoxInfo.id` (`"alpha:g:l:INBOX"`) or a unified scope
/// (`"@inboxes"`). This is what `SubmitMail.scope`, `SearchMail.scope` and
/// `MailScope.mailbox` take.
public struct BoxID: InboxStringID {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let inboxes: BoxID = "@inboxes"
    public static let starred: BoxID = "@starred"
    public static let drafts: BoxID = "@drafts"
    public static let sent: BoxID = "@sent"
    /// Everything but spam and trash.
    public static let live: BoxID = "@live"
    public static let junk: BoxID = "@junk"
    public static let trash: BoxID = "@trash"
    /// Search only: every place, spam and trash included.
    public static let everywhere: BoxID = "@everywhere"

    /// A unified, cross-account scope (`@…`) rather than one account's mailbox.
    public var isUnified: Bool { rawValue.hasPrefix("@") }
}

/// A local draft's uuid (`Draft.id`).
public struct DraftID: InboxStringID {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// A fresh client-chosen id, for `BeginDraft.id` / `PutDraft.id` (made once per intent).
    public static func make() -> DraftID { DraftID(rawValue: UUID().uuidString.lowercased()) }
}

/// A message part: `header.attachments[].id` / `header.parts[].id`, passed to `Attachment`.
public struct PartID: InboxStringID {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// A number identifier the service hands out.
public protocol InboxNumberID: RawRepresentable, Hashable, Sendable, Codable, Comparable,
    ExpressibleByIntegerLiteral, CustomStringConvertible where RawValue == Int64 {
    init(rawValue: Int64)
}

public extension InboxNumberID {
    init(_ rawValue: Int64) { self.init(rawValue: rawValue) }
    init(integerLiteral value: Int64) { self.init(rawValue: value) }
    var description: String { String(rawValue) }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(Int64.self))
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// A mail action's operation (`Answer.Action(op)`, `Bulk.op`, `Opened.undo`): pass it to
/// `UndoMail`, `MailSummary`, or (for `Act`) `Undo`.
public struct OperationID: InboxNumberID {
    public let rawValue: Int64
    public init(rawValue: Int64) { self.rawValue = rawValue }
}

/// A message handed to the outbox (`Outgoing.id`): `UndoSend`, `Outgoing`, `CancelSend`.
public struct SubmissionID: InboxNumberID {
    public let rawValue: Int64
    public init(rawValue: Int64) { self.rawValue = rawValue }
}
