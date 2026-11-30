import Foundation

/// What `SubmitMail` does to a conversation's messages in its scope (`mail::MailAction`).
public enum MailAction: Sendable, Hashable, Encodable {
    case read(Bool)
    case star(Bool)
    /// "Done": out of the Inbox.
    case archive
    case trash
    /// true: to Spam; false: back to the Inbox.
    case spam(Bool)
    /// A label on or off. Use the destination label's full `BoxInfo.id`, e.g. `alpha:g:l:Label_7`.
    case label(collection: String, apply: Bool)
    /// Use the destination label or folder's full `BoxInfo.id`.
    case move(collection: String)

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .read(let b): try encoder.encodeVariant("Read", b)
        case .star(let b): try encoder.encodeVariant("Star", b)
        case .archive: try encoder.encodeUnit("Archive")
        case .trash: try encoder.encodeUnit("Trash")
        case .spam(let b): try encoder.encodeVariant("Spam", b)
        case .label(let collection, let apply):
            try encoder.encodeVariant("Label") { f in
                try f.put(collection, "collection")
                try f.put(apply, "apply")
            }
        case .move(let collection):
            try encoder.encodeVariant("Move") { f in try f.put(collection, "collection") }
        }
    }
}

/// `Act`'s edit (`mail::Edit`): the older, view-bound action command.
public enum Edit: Sendable, Hashable, Encodable {
    case read(Bool)
    case star(Bool)
    case archive
    case trash

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .read(let b): try encoder.encodeVariant("Read", b)
        case .star(let b): try encoder.encodeVariant("Star", b)
        case .archive: try encoder.encodeUnit("Archive")
        case .trash: try encoder.encodeUnit("Trash")
        }
    }
}

/// What `Act` acts on (`inbox_api::Target`).
public enum Target: Sendable, Hashable, Encodable {
    case thread(ConversationKey)
    /// A bundle, by its id.
    case stack(String)

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .thread(let key): try encoder.encodeVariant("Thread", key)
        case .stack(let id): try encoder.encodeVariant("Stack", id)
        }
    }
}
