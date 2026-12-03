import Foundation

/// A typed string identifier. The phantom `Tag` keeps an account's id from being passed as a
/// conversation's.
public struct Identifier<Tag>: Hashable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
}

public enum AccountTag {}
public enum LabelTag {}
public enum ConversationTag {}
public enum MessageTag {}
public enum DraftTag {}
public enum OutgoingTag {}
public enum UndoTag {}
public enum CursorTag {}

public typealias AccountID = Identifier<AccountTag>
public typealias LabelID = Identifier<LabelTag>
public typealias ConversationID = Identifier<ConversationTag>
public typealias MessageID = Identifier<MessageTag>
public typealias DraftID = Identifier<DraftTag>
public typealias OutgoingID = Identifier<OutgoingTag>
/// What `undo(_:)` takes back: one archive or delete.
public typealias UndoToken = Identifier<UndoTag>

public extension Identifier where Tag == UndoTag {
    /// The request succeeded without making a change that can be undone.
    static var noChange: Self { Self("none") }
}

/// Where the next page of a list starts; opaque to the screens.
public typealias PageCursor = Identifier<CursorTag>
