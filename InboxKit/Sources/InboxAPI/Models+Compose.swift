import Foundation

/// How a draft began (`inbox_mail::Mode`).
public enum ComposeMode: OpenStringEnum {
    case new, reply, replyAll, forward
    case other(String)
    public init(wire: String) {
        switch wire {
        case "New": self = .new
        case "Reply": self = .reply
        case "ReplyAll": self = .replyAll
        case "Forward": self = .forward
        default: self = .other(wire)
        }
    }
    public var wire: String {
        switch self {
        case .new: return "New"
        case .reply: return "Reply"
        case .replyAll: return "ReplyAll"
        case .forward: return "Forward"
        case .other(let s): return s
        }
    }
}

/// A draft's editable fields (`inbox_mail::Fields`). `SaveDraft` replaces all of them.
public struct DraftFields: Sendable, Hashable, Codable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var body: String
    /// Ask the recipient's mail app for a read receipt. Nil: not said (a Mac without read-receipt
    /// requests rejects the field, so it goes only when it was set).
    public var askReceipt: Bool?

    public init(to: [String] = [], cc: [String] = [], bcc: [String] = [], subject: String = "", body: String = "", askReceipt: Bool? = nil) {
        self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.body = body; self.askReceipt = askReceipt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        to = try c.get("to", [])
        cc = try c.get("cc", [])
        bcc = try c.get("bcc", [])
        subject = try c.get("subject", "")
        body = try c.get("body", "")
        askReceipt = try c.opt("ask_receipt")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(to, "to")
        try c.put(cc, "cc")
        try c.put(bcc, "bcc")
        try c.put(subject, "subject")
        try c.put(body, "body")
        try c.putIfPresent(askReceipt, "ask_receipt")
    }
}

/// Where a draft is saved (`inbox_mail::DraftServer`).
public enum DraftServer: Sendable, Hashable, Decodable {
    /// Only on the Mac.
    case local
    /// A newer revision waits for a quiet moment.
    case pending
    case saving
    case saved(revision: Int64, atMs: Int64)
    case waiting(reason: String, nextTryMs: Int64?)
    case off(why: String)
    case conflict(remoteAtMs: Int64)
    case deletedElsewhere
    case sentElsewhere
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Local": self = .local
        case "Pending": self = .pending
        case "Saving": self = .saving
        case "DeletedElsewhere": self = .deletedElsewhere
        case "SentElsewhere": self = .sentElsewhere
        case "Saved" where !v.isUnit:
            let f = try v.fields()
            self = .saved(revision: try f.get("revision", 0), atMs: try f.get("at_ms", 0))
        case "Waiting" where !v.isUnit:
            let f = try v.fields()
            self = .waiting(reason: try f.get("reason", ""), nextTryMs: try f.opt("next_try_ms"))
        case "Off" where !v.isUnit:
            self = .off(why: try v.fields().get("why", ""))
        case "Conflict" where !v.isUnit:
            self = .conflict(remoteAtMs: try v.fields().get("remote_at_ms", 0))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// A draft as it travels (`inbox_mail::Draft` with `server` and `other_version` beside it).
public struct Draft: Sendable, Hashable, Decodable, Identifiable {
    public var server: DraftServer
    /// On a conflict: the other version's message on the account.
    public var otherVersion: String?
    public var quote: String
    public var from: String?
    public var id: DraftID
    public var account: AccountID
    /// Pass to the next `SaveDraft`/`SendDraft`; an old one is `Stale`.
    public var revision: Int64
    public var mode: ComposeMode
    public var fields: DraftFields
    /// The conversation it replies in, if any.
    public var thread: String?
    public var parentID: String?
    public var refs: [String]
    public var attachments: [DraftAttachment]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        server = try c.get("server", .local)
        otherVersion = try c.opt("other_version")
        quote = try c.get("quote", "")
        from = try c.opt("from")
        id = try c.req("id")
        account = try c.req("account")
        revision = try c.req("revision")
        mode = try c.get("mode", .new)
        fields = try c.get("fields", DraftFields())
        thread = try c.opt("thread")
        parentID = try c.opt("parent_id")
        refs = try c.get("refs", [])
        attachments = try c.get("attachments", [])
    }
}

/// A file on a draft (`inbox_mail::DraftAttachment`).
public struct DraftAttachment: Sendable, Hashable, Decodable, Identifiable {
    /// Pass to `RemoveAttachment`.
    public var id: String
    public var name: String
    public var mime: String
    public var size: UInt64
    public var blob: String
    public var sha256: String
    public var takenMs: Int64
    public var state: AttachState
    /// The forwarded message's part it came from.
    public var sourceMessage: MessageID?
    public var sourcePart: PartID?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        name = try c.get("name", "")
        mime = try c.get("mime", "")
        size = try c.get("size", 0)
        blob = try c.get("blob", "")
        sha256 = try c.get("sha256", "")
        takenMs = try c.get("taken_ms", 0)
        state = try c.get("state", .ready)
        if let pair = try c.opt("source", as: Pair<MessageID, PartID>.self) {
            sourceMessage = pair.first
            sourcePart = pair.second
        } else {
            sourceMessage = nil
            sourcePart = nil
        }
    }
}

public enum AttachState: Sendable, Hashable, Decodable {
    case ready
    case fetching(received: UInt64, total: UInt64?)
    case failed(reason: String)
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Ready": self = .ready
        case "Fetching" where !v.isUnit:
            let f = try v.fields()
            self = .fetching(received: try f.get("received", 0), total: try f.opt("total"))
        case "Failed" where !v.isUnit:
            self = .failed(reason: try v.fields().get("reason", ""))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// `Attached`'s answer: the new file and the draft at its new revision.
public struct Attached: Sendable, Hashable, Decodable {
    public var attachment: DraftAttachment
    public var draft: Draft
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        attachment = try c.req("attachment")
        draft = try c.req("draft")
    }
}

/// A message in the outbox (`mail::Outgoing`). Held about ten seconds (`UndoSend` works),
/// then sent.
public struct Outgoing: Sendable, Hashable, Decodable, Identifiable {
    public var waiting: Waiting?
    /// Bytes the provider has, of the whole, during a large upload.
    public var progress: ByteProgress?
    public var scheduledMs: Int64?
    public var releasedMs: Int64?
    public var remoteEntry: String?
    public var failure: SendFailure?
    public var conversation: String?
    public var draft: Draft
    public var sender: String
    public var id: SubmissionID
    public var account: AccountID
    /// "held", "scheduled", "accepted", "rejected", "canceled"…
    public var state: String
    public var dueMs: Int64
    public var mid: String
    public var filing: String
    public var checkTo: String?
    public var reply: Bool
    public var confirmed: Bool

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        waiting = try c.opt("waiting")
        progress = try c.opt("progress")
        scheduledMs = try c.opt("scheduled_ms")
        releasedMs = try c.opt("released_ms")
        remoteEntry = try c.opt("remote_entry")
        failure = try c.opt("failure")
        conversation = try c.opt("conversation")
        draft = try c.req("draft")
        sender = try c.get("sender", "")
        id = try c.req("id")
        account = try c.req("account")
        state = try c.get("state", "")
        dueMs = try c.get("due_ms", 0)
        mid = try c.get("mid", "")
        filing = try c.get("filing", "")
        checkTo = try c.opt("check_to")
        reply = try c.get("reply", false)
        confirmed = try c.get("confirmed", false)
    }

    public var isHeld: Bool { state == "held" }
}

/// Why a message has not gone yet: "held", "checking", "offline", "scheduled"…
public struct Waiting: Sendable, Hashable, Decodable {
    public var reason: String
    public var nextTryMs: Int64?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        reason = try c.get("reason", "")
        nextTryMs = try c.opt("next_try_ms")
    }
}

/// `(sent, total)` bytes.
public struct ByteProgress: Sendable, Hashable, Decodable {
    public var done: UInt64
    public var total: UInt64
    public init(from decoder: any Decoder) throws {
        let p = try Pair<UInt64, UInt64>(from: decoder)
        done = p.first
        total = p.second
    }
}

/// Why a send failed (`inbox_source::SendFailure`).
public enum SendFailure: Sendable, Hashable, Decodable {
    case recipientRefused
    case messageTooLarge
    case signInNeeded
    case senderNotAllowed
    case rateLimited(retryAfter: UInt64?)
    case serverSaidNo(code: Int?, text: String)
    case sentElsewhere(entry: String?)
    case maybeSentElsewhere(entry: String?)
    case submissionDisabled
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "RecipientRefused": self = .recipientRefused
        case "MessageTooLarge": self = .messageTooLarge
        case "SignInNeeded": self = .signInNeeded
        case "SenderNotAllowed": self = .senderNotAllowed
        case "SubmissionDisabled": self = .submissionDisabled
        case "RateLimited" where !v.isUnit: self = .rateLimited(retryAfter: try v.fields().opt("retry_after"))
        case "ServerSaidNo" where !v.isUnit:
            let f = try v.fields()
            self = .serverSaidNo(code: try f.opt("code"), text: try f.get("text", ""))
        case "SentElsewhere" where !v.isUnit: self = .sentElsewhere(entry: try v.fields().opt("entry"))
        case "MaybeSentElsewhere" where !v.isUnit: self = .maybeSentElsewhere(entry: try v.fields().opt("entry"))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// One row of a Drafts list (`mail::DraftRow`).
public struct DraftRow: Sendable, Hashable, Decodable {
    public var onServer: Bool
    public var account: AccountID
    /// A local draft id (when `local`), else the provider's message id.
    public var id: String
    public var local: Bool
    public var revision: Int64
    public var conversation: String?
    public var to: [String]
    public var subject: String
    public var preview: String
    public var date: Int64
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        onServer = try c.get("on_server", false)
        account = try c.req("account")
        id = try c.req("id")
        local = try c.get("local", false)
        revision = try c.get("revision", 0)
        conversation = try c.opt("conversation")
        to = try c.get("to", [])
        subject = try c.get("subject", "")
        preview = try c.get("preview", "")
        date = try c.get("date", 0)
    }
    /// The draft id, for a draft this app can edit.
    public var draftID: DraftID? { local ? DraftID(id) : nil }
}

/// A person to suggest in To (`mail::PersonHit`).
public struct PersonHit: Sendable, Hashable, Decodable {
    public var name: String
    public var address: String
    public var writtenTo: Bool
    public var lastSeenMs: Int64
    public var writtenRecently: Int
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = try c.get("name", "")
        address = try c.req("address")
        writtenTo = try c.get("written_to", false)
        lastSeenMs = try c.get("last_seen_ms", 0)
        writtenRecently = try c.get("written_recently", 0)
    }
}

/// How an action went over every message it took (`inbox_api::ActionSummary`).
public struct ActionSummary: Sendable, Hashable, Decodable {
    public var done: Int
    public var changedElsewhere: Int
    public var refused: Int
    public var gone: Int
    public var pending: Int
    /// The same, by conversation (what "Archived 4" counts).
    public var conversations: [String: Int]
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        done = try c.get("done", 0)
        changedElsewhere = try c.get("changed_elsewhere", 0)
        refused = try c.get("refused", 0)
        gone = try c.get("gone", 0)
        pending = try c.get("pending", 0)
        conversations = try c.get("conversations", [:])
    }
}
