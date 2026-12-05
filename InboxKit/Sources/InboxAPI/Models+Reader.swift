import Foundation

/// A conversation as the reader shows it (`inbox_api::ReaderPage`).
public struct ReaderPage: Sendable, Hashable, Decodable {
    /// ReaderTail/ReaderEarlier: the cursor for the messages before this page.
    public var earlier: String?
    public var failure: Fault?
    public var failed: Int
    public var ready: Int
    public var start: String?
    public var focus: String?
    public var key: ConversationKey
    public var title: String
    public var revision: UInt64
    public var total: Int
    public var messages: [ReaderMessage]
    public var next: String?
    /// The key that was asked for, when the Mac followed it to where the mail is now (`key`):
    /// a reply that landed in a short-lived thread and was merged. Absent otherwise.
    public var movedFrom: ConversationKey?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        movedFrom = try c.opt("moved_from")
        earlier = try c.opt("earlier")
        failure = try c.opt("failure")
        failed = try c.get("failed", 0)
        ready = try c.get("ready", 0)
        start = try c.opt("start")
        focus = try c.opt("focus")
        key = try c.req("key")
        title = try c.get("title", "")
        revision = try c.get("revision", 0)
        total = try c.get("total", 0)
        messages = try c.get("messages", [])
        next = try c.opt("next")
    }

    /// Messages whose text is not downloaded yet: `Hydrate` each, then read again.
    public var messagesNeedingHydrate: [MessageID] {
        messages.filter { $0.text.isNotFetched && $0.header.fetchable }.map(\.header.id)
    }
}

/// One message in the reader.
public struct ReaderMessage: Sendable, Hashable, Decodable, Identifiable {
    /// Only the beginning of the text is shown (over 8 MB).
    public var textCut: TextCut?
    public var fromRaw: String
    /// Whether `header.text` holds the text. Not the text itself.
    public var text: TextState
    public var fromMe: Bool
    public var header: Header
    public var content: ContentState
    public var markup: [Markup]
    public var authenticatedDomain: String?

    public var id: MessageID { header.id }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        textCut = try c.opt("text_cut")
        fromRaw = try c.get("from_raw", "")
        text = try c.get("text", .unknown(name: "", data: nil))
        fromMe = try c.get("from_me", false)
        header = try c.req("header")
        content = try c.get("content", .unknown(name: "", data: nil))
        markup = try c.get("markup", [])
        authenticatedDomain = try c.opt("authenticated_domain")
    }
}

/// What the reader can show of a message's text (`inbox_api::TextState`). `"Here"` means
/// `header.text` has it; it is not the text.
public enum TextState: Sendable, Hashable, Decodable {
    case here
    /// Not downloaded: show `header.preview` and `Hydrate` it. `partsKnown` is false while even
    /// its attachments are unknown.
    case notFetched(partsKnown: Bool)
    case noText
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Here": self = .here
        case "NoText": self = .noText
        case "NotFetched":
            self = .notFetched(partsKnown: v.isUnit ? false : try v.fields().get("parts_known", false))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }

    public var isNotFetched: Bool {
        if case .notFetched = self { return true }
        return false
    }
}

/// Whether the message's content is loaded (`inbox_api::ContentState`).
public enum ContentState: Sendable, Hashable, Decodable {
    case notLoaded, loading, loaded
    case failed(Fault)
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "NotLoaded": self = .notLoaded
        case "Loading": self = .loading
        case "Loaded": self = .loaded
        case "Failed" where !v.isUnit: self = .failed(try v.value(Fault.self))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// A message's header and text (`mail::Header`). `id` is the message id.
public struct Header: Sendable, Hashable, Decodable {
    /// Why a program sent it ("list", "bulk", "noReply"…), or nil.
    public var automated: String?
    public var imagesAllowed: Bool
    public var unsubscribe: Unsubscribe?
    /// "headerTooLarge", "unreadableHeader"… when read only in part.
    public var problem: String?
    public var arrivedAt: String?
    public var starred: Bool
    public var sizeEstimate: Int?
    public var unread: Bool
    public var parts: [PartMeta]
    public var mailboxes: [BoxID]
    public var id: MessageID
    /// Unix ms.
    public var date: Int64
    public var from: Person
    public var to: [Person]
    public var cc: [Person]
    public var preview: String
    /// The quoted part, split off (`(String, String)` on the wire).
    public var quoted: [String]?
    public var invite: InvitationSummary?
    /// The files, each with the `id` to pass to `Attachment`.
    public var attachments: [FileInfo]
    public var mime: String?
    public var fetchable: Bool
    /// The display text, once fetched (`TextState.here`).
    public var text: String?
    public var clipped: Bool

    public var dateValue: Date { Date(unixMilliseconds: date) }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        automated = try c.opt("automated")
        imagesAllowed = try c.get("images_allowed", false)
        unsubscribe = try c.opt("unsubscribe")
        problem = try c.opt("problem")
        arrivedAt = try c.opt("arrived_at")
        starred = try c.get("starred", false)
        sizeEstimate = try c.opt("size_estimate")
        unread = try c.get("unread", false)
        parts = try c.get("parts", [])
        mailboxes = try c.get("mailboxes", [])
        id = try c.req("id")
        date = try c.get("date", 0)
        from = try c.req("from")
        to = try c.get("to", [])
        cc = try c.get("cc", [])
        preview = try c.get("preview", "")
        quoted = try c.opt("quoted")
        invite = try c.opt("invite")
        attachments = try c.get("attachments", [])
        mime = try c.opt("mime")
        fetchable = try c.get("fetchable", false)
        text = try c.opt("text")
        clipped = try c.get("clipped", false)
    }
}

public struct PartMeta: Sendable, Hashable, Decodable {
    public var id: PartID
    public var mime: String
    public var bytes: UInt64
    public var attachment: Bool
    public var cached: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        mime = try c.get("mime", "")
        bytes = try c.get("bytes", 0)
        attachment = try c.get("attachment", false)
        cached = try c.get("cached", false)
    }
}

/// One attachment (`mail::FileInfo`).
public struct FileInfo: Sendable, Hashable, Decodable, Identifiable {
    /// The part to pass to `Attachment`.
    public var id: PartID
    public var name: String
    public var size: UInt64
    public var mime: String
    public var downloadable: Bool
    /// Shown in place by the HTML: leave it out of the list.
    public var inline: Bool
    public var cached: Bool
    public var detected: String?
    public var sizeEstimated: Bool
    /// Over 64 MiB: cannot be fetched.
    public var tooLarge: Bool
    public var originalName: String?
    /// A calendar file's or message file's facts once fetched, as sent.
    public var calendar: JSONValue?
    public var message: JSONValue?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        name = try c.get("name", "")
        size = try c.get("size", 0)
        mime = try c.get("mime", "application/octet-stream")
        downloadable = try c.get("downloadable", false)
        inline = try c.get("inline", false)
        cached = try c.get("cached", false)
        detected = try c.opt("detected")
        sizeEstimated = try c.get("size_estimated", false)
        tooLarge = try c.get("too_large", false)
        originalName = try c.opt("original_name")
        calendar = try c.opt("calendar")
        message = try c.opt("message")
    }
}

public struct InvitationSummary: Sendable, Hashable, Decodable {
    public var title: String
    public var start: Int64
    public var end: Int64
    public var location: String
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        title = try c.get("title", "")
        start = try c.get("start", 0)
        end = try c.get("end", 0)
        location = try c.get("location", "")
    }
}

public struct TextCut: Sendable, Hashable, Decodable {
    /// Pass to `Attachment` to fetch the whole text as a file.
    public var part: PartID
    public var shownBytes: UInt64
    public var totalBytes: UInt64
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        part = try c.req("part")
        shownBytes = try c.get("shown_bytes", 0)
        totalBytes = try c.get("total_bytes", 0)
    }
}

/// A schema.org fact. Only `senderMatch == true` may be offered as a link.
public struct Markup: Sendable, Hashable, Decodable {
    public var kind: String
    public var name: String?
    public var target: String?
    public var domain: String?
    public var senderMatch: Bool?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        kind = try c.get("kind", "")
        name = try c.opt("name")
        target = try c.opt("target")
        domain = try c.opt("domain")
        senderMatch = try c.opt("sender_match")
    }
}

public struct Unsubscribe: Sendable, Hashable, Decodable {
    public var https: [String]
    public var mailto: [UnsubscribeMail]
    public var oneClick: Bool
    public var doneMs: Int64?
    public var doneHow: String?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        https = try c.get("https", [])
        mailto = try c.get("mailto", [])
        oneClick = try c.get("one_click", false)
        doneMs = try c.opt("done_ms")
        doneHow = try c.opt("done_how")
    }
}

public struct UnsubscribeMail: Sendable, Hashable, Decodable {
    public var to: String
    public var subject: String
    public var body: String
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        to = try c.get("to", "")
        subject = try c.get("subject", "")
        body = try c.get("body", "")
    }
}

/// A message's formatted body (`mail::HtmlBody`). Render it sandboxed; never load remote
/// content without the person's say.
public struct HtmlBody: Sendable, Hashable, Decodable {
    public var html: String
    public var inlineImages: [InlineImage]
    public var legacyMetadata: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        html = try c.get("html", "")
        inlineImages = try c.get("inline_images", [])
        legacyMetadata = try c.get("legacy_metadata", false)
    }
}

/// A picture the HTML refers to by Content-ID.
public struct InlineImage: Sendable, Hashable, Decodable {
    public var contentID: String
    public var mime: String
    public var bytes: Data
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        contentID = try c.get("content_id", "")
        mime = try c.get("mime", "")
        bytes = try Base64Bytes.decode(try c.get("bytes", ""), codingPath: c.codingPath)
    }
}

/// `ReaderWithBodies`' answer: the page and, per message asked, its HTML body (nil when it
/// has none or its text is not here yet: see `Hydrate`).
public struct ReaderWithBodies: Sendable, Hashable, Decodable {
    public var page: ReaderPage
    public var bodies: [MessageBody]
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        page = try c.req("page")
        bodies = try c.get("bodies", [])
    }
    public func body(for message: MessageID) -> HtmlBody? {
        bodies.first { $0.message == message }?.html
    }
}

/// One `[message id, HtmlBody | null]` pair.
public struct MessageBody: Sendable, Hashable, Decodable {
    public var message: MessageID
    public var html: HtmlBody?
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        message = try c.decode(MessageID.self)
        html = try c.decodeIfPresent(HtmlBody.self)
    }
}

/// `Open`'s answer: the reader and the undo for marking it read, if it did.
public struct Opened: Sendable, Hashable, Decodable {
    public var reader: ReaderPage
    public var undo: OperationID?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        reader = try c.req("reader")
        undo = try c.opt("undo")
    }
}

/// `Attachment`'s answer (`inbox_api::AttachmentFile`). For a client that is not local,
/// `path` is a one-time relative `/api/files/<id>` URL path (five minutes, one GET), not a
/// filesystem path: use `InboxClient.download(_:)`.
public struct AttachmentFile: Sendable, Hashable, Decodable {
    public var name: String
    public var mime: String
    public var detected: String?
    public var bytes: UInt64
    public var path: String
    public var savedTo: String?

    /// The type to trust: what the bytes say, else what was declared.
    public var effectiveMime: String { detected ?? mime }

    /// True when `path` is a service download (`/api/files/…`) rather than a Mac path.
    public var isServiceDownload: Bool { path.hasPrefix("/api/files/") }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = try c.get("name", "attachment")
        mime = try c.get("mime", "application/octet-stream")
        detected = try c.opt("detected")
        bytes = try c.get("bytes", 0)
        path = try c.req("path")
        savedTo = try c.opt("saved_to")
    }
}
