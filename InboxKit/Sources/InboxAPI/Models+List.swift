import Foundation

/// A layout (`inbox_core::PresetId`, lowercase on the wire). A phone list usually asks for
/// `.runway` (one list of splits) or `.column`.
public enum PresetID: OpenStringEnum {
    case column, runway, editorial, shelf, splits, triage, list, classic
    case other(String)
    public init(wire: String) {
        switch wire {
        case "column", "calm": self = .column
        case "runway": self = .runway
        case "editorial": self = .editorial
        case "shelf": self = .shelf
        case "splits": self = .splits
        case "triage": self = .triage
        case "list": self = .list
        case "classic": self = .classic
        default: self = .other(wire)
        }
    }
    public var wire: String {
        switch self {
        case .column: return "column"
        case .runway: return "runway"
        case .editorial: return "editorial"
        case .shelf: return "shelf"
        case .splits: return "splits"
        case .triage: return "triage"
        case .list: return "list"
        case .classic: return "classic"
        case .other(let s): return s
        }
    }
}

/// Which mail a list shows (`inbox_core::MailScope`): `"Inboxes"`, `"Starred"` or
/// `{"Mailbox":"<box id>"}` (a unified id works there too).
public enum MailScope: Sendable, Hashable, Codable {
    case inboxes
    case starred
    case mailbox(BoxID)
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Inboxes": self = .inboxes
        case "Starred": self = .starred
        case "Mailbox" where !v.isUnit: self = .mailbox(try v.value(BoxID.self))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .inboxes: try encoder.encodeUnit("Inboxes")
        case .starred: try encoder.encodeUnit("Starred")
        case .mailbox(let id): try encoder.encodeVariant("Mailbox", id)
        case .unknown(let name, let data):
            if let data { try encoder.encodeVariant(name, data) } else { try encoder.encodeUnit(name) }
        }
    }

    /// The scope for `SubmitMail.scope` and `SearchMail.scope` that names the same list.
    public var boxID: BoxID? {
        switch self {
        case .inboxes: return .inboxes
        case .starred: return .starred
        case .mailbox(let id): return id
        case .unknown: return nil
        }
    }
}

/// Where the list is (`inbox_core::Route`).
public struct Route: Sendable, Hashable, Codable {
    public var scope: MailScope
    /// An open stack (bundle) id.
    public var stack: String?
    public var all: Bool
    public var tab: String?
    public var more: Bool
    /// Bundles open in place (Shelf).
    public var open: [String]

    public init(scope: MailScope = .inboxes, stack: String? = nil, all: Bool = false, tab: String? = nil, more: Bool = false, open: [String] = []) {
        self.scope = scope; self.stack = stack; self.all = all; self.tab = tab; self.more = more; self.open = open
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        scope = try c.get("scope", .inboxes)
        stack = try c.opt("stack")
        all = try c.get("all", false)
        tab = try c.opt("tab")
        more = try c.get("more", false)
        open = try c.get("open", [])
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(scope, "scope")
        try c.put(stack, "stack")
        try c.put(all, "all")
        try c.put(tab, "tab")
        try c.put(more, "more")
        try c.put(open, "open")
    }
}

/// What to list (`inbox_api::ViewQuery`).
public struct ViewQuery: Sendable, Hashable, Codable {
    public var preset: PresetID
    public var route: Route
    /// The client's own navigation counter, echoed in the page.
    public var epoch: UInt64
    /// The previous page's `next`, with the same epoch. A cursor from another revision is `Stale`.
    public var after: String?
    /// 1–100 (the service clamps it; so does this initialiser).
    public var limit: Int
    /// Demand this exact revision, else `Stale`.
    public var atRevision: UInt64?

    public init(preset: PresetID = .runway, route: Route = Route(), epoch: UInt64 = 0, after: String? = nil, limit: Int = 50, atRevision: UInt64? = nil) {
        self.preset = preset
        self.route = route
        self.epoch = epoch
        self.after = after
        self.limit = min(max(limit, InboxLimits.viewLimit.lowerBound), InboxLimits.viewLimit.upperBound)
        self.atRevision = atRevision
    }

    /// The same query for the page after `page`, or nil at the end.
    public func next(after page: ListPage) -> ViewQuery? {
        guard let cursor = page.next else { return nil }
        var q = self
        q.after = cursor
        return q
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        preset = try c.get("preset", .runway)
        route = try c.get("route", Route())
        epoch = try c.get("epoch", 0)
        after = try c.opt("after")
        limit = try c.get("limit", 50)
        atRevision = try c.opt("at_revision")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(preset, "preset")
        try c.put(route, "route")
        try c.put(epoch, "epoch")
        try c.put(after, "after")
        try c.put(limit, "limit")
        try c.put(atRevision, "at_revision")
    }
}

/// The service's clock, for date headings (`inbox_core::LocalClock`).
public struct LocalClock: Sendable, Hashable, Decodable {
    public var nowMs: Int64
    public var offsetS: Int
    /// `"System"`, or a fixed offset in seconds.
    public var fixedOffset: Int?
    public var hour12: Bool

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        nowMs = try c.get("now_ms", 0)
        offsetS = try c.get("offset_s", 0)
        hour12 = try c.get("hour12", false)
        fixedOffset = nil
        if c.contains(AnyKey("zone")), let zone = try? c.decode(JSONValue.self, forKey: AnyKey("zone")),
           let fixed = zone["Fixed"]?.intValue {
            fixedOffset = Int(fixed)
        }
    }
}

/// A list page (`inbox_api::ListPage`).
public struct ListPage: Sendable, Hashable, Decodable {
    /// Position of `rows[0]` in the whole list.
    public var firstOrdinal: Int
    /// Conversations above `rows[0]`: with `count.total`, "3 of 401".
    public var firstConversation: Int
    public var revision: UInt64
    public var epoch: UInt64
    public var clock: LocalClock?
    public var title: String
    public var rowsTotal: Int
    /// The whole mailbox, not the page.
    public var count: Count
    public var rows: [Row]
    /// Pass back as `ViewQuery.after` with the same epoch.
    public var next: String?
    public var sections: [Section]
    public var tabs: [Tab]
    public var activeTab: String?

    /// Only the conversation rows (threads and bundle members), in order.
    public var conversations: [Summary] {
        rows.compactMap {
            switch $0 {
            case .thread(let s): return s
            case .member(let s, _, _): return s
            default: return nil
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        firstOrdinal = try c.get("first_ordinal", 0)
        firstConversation = try c.get("first_conversation", 0)
        revision = try c.req("revision")
        epoch = try c.get("epoch", 0)
        clock = try c.opt("clock")
        title = try c.get("title", "")
        rowsTotal = try c.get("rows_total", 0)
        count = try c.get("count", Count())
        rows = try c.get("rows", [])
        next = try c.opt("next")
        sections = try c.get("sections", [])
        tabs = try c.get("tabs", [])
        activeTab = try c.opt("active_tab")
    }
}

/// One list row (`inbox_api::Row`). Only `.thread` and `.member` are conversations.
public enum Row: Sendable, Hashable, Decodable {
    case heading(key: String, label: String, count: Int)
    case thread(Summary)
    case stack(Stack)
    /// The rest of a section, held back.
    case more(section: String, hidden: Count)
    /// A conversation shown under its open bundle; `last` closes the bundle.
    case member(Summary, stack: String, last: Bool)
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Heading" where !v.isUnit:
            let f = try v.fields()
            self = .heading(key: try f.get("key", ""), label: try f.get("label", ""), count: try f.get("count", 0))
        case "Thread" where !v.isUnit: self = .thread(try v.value(Summary.self))
        case "Stack" where !v.isUnit: self = .stack(try v.value(Stack.self))
        case "More" where !v.isUnit:
            let f = try v.fields()
            self = .more(section: try f.get("section", ""), hidden: try f.get("hidden", Count()))
        case "Member" where !v.isUnit:
            let f = try v.fields()
            self = .member(try f.req("row"), stack: try f.get("stack", ""), last: try f.get("last", false))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// A conversation as a list row (`inbox_api::Summary`).
public struct Summary: Sendable, Hashable, Decodable, Identifiable {
    public var key: ConversationKey
    public var facts: Card
    public var participants: String
    public var people: [Participant]
    public var lead: String
    public var mailboxes: [BoxID]
    public var fresh: Bool

    public var id: ConversationKey { key }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.req("key")
        facts = try c.req("facts")
        participants = try c.get("participants", "")
        people = try c.get("people", [])
        lead = try c.get("lead", "")
        mailboxes = try c.get("mailboxes", [])
        fresh = try c.get("fresh", false)
    }
}

/// A row's facts (`mail::Card`). `id` is the conversation id, the same as the key's.
public struct Card: Sendable, Hashable, Decodable {
    public var account: AccountID
    public var id: ConversationID
    public var subject: String
    /// The newest message, Unix ms.
    public var date: Int64
    public var category: String
    public var team: Bool
    public var unread: Bool
    public var starred: Bool
    public var attachment: Bool
    public var invite: Bool
    public var messages: Int
    public var sender: String
    public var preview: String
    public var senderAddress: String?
    public var unreadCount: Int
    public var draft: Bool
    public var basis: String
    public var arrivedAt: String?

    public var dateValue: Date { Date(unixMilliseconds: date) }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        account = try c.req("account")
        id = try c.req("id")
        subject = try c.get("subject", "")
        date = try c.get("date", 0)
        category = try c.get("category", "")
        team = try c.get("team", false)
        unread = try c.get("unread", false)
        starred = try c.get("starred", false)
        attachment = try c.get("attachment", false)
        invite = try c.get("invite", false)
        messages = try c.get("messages", 0)
        sender = try c.get("sender", "")
        preview = try c.get("preview", "")
        senderAddress = try c.opt("sender_address")
        unreadCount = try c.get("unread_count", 0)
        draft = try c.get("draft", false)
        basis = try c.get("basis", "")
        arrivedAt = try c.opt("arrived_at")
    }
}

/// A person on a list row.
public struct Participant: Sendable, Hashable, Decodable {
    public var name: String
    public var address: String?
    /// One of the account's own addresses: word it "me".
    public var me: Bool
    public var sender: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = try c.get("name", "")
        address = try c.opt("address")
        me = try c.get("me", false)
        sender = try c.get("sender", false)
    }
}

/// A bundle row.
public struct Stack: Sendable, Hashable, Decodable {
    public var id: String
    public var name: String
    public var count: Count
    public var senders: [String]
    public var newest: Int64
    public var archivable: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        name = try c.get("name", "")
        count = try c.get("count", Count())
        senders = try c.get("senders", [])
        newest = try c.get("newest", 0)
        archivable = try c.get("archivable", false)
    }
}

public struct Section: Sendable, Hashable, Decodable {
    public var id: String
    public var name: String
    public var count: Count
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        name = try c.get("name", "")
        count = try c.get("count", Count())
    }
}

public struct Tab: Sendable, Hashable, Decodable {
    public var id: String
    public var name: String
    public var unread: Int
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        name = try c.get("name", "")
        unread = try c.get("unread", 0)
    }
}

// MARK: Search

/// `SearchMail`'s answer (`inbox_api::SearchPage`).
public struct SearchPage: Sendable, Hashable, Decodable {
    public var revision: UInt64
    /// The first `top` hits of the first page are top results, listed again in date order.
    public var top: Int
    public var hits: [SearchHit]
    /// Matching conversations, counted up to 1,000 (`more`: there were more).
    public var total: Int
    public var more: Bool
    /// The cursor for `SearchMail.after`.
    public var next: String?
    /// Messages not yet indexed: results may be incomplete.
    public var indexing: Int
    public var changed: Bool
    public var rejected: [RejectedOperator]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        revision = try c.get("revision", 0)
        top = try c.get("top", 0)
        hits = try c.get("hits", [])
        total = try c.get("total", 0)
        more = try c.get("more", false)
        next = try c.opt("next")
        indexing = try c.get("indexing", 0)
        changed = try c.get("changed", false)
        rejected = try c.get("rejected", [])
    }
}

public struct SearchHit: Sendable, Hashable, Decodable {
    public var row: Summary
    public var matches: Matches
    /// Found by the provider's own search (SearchServer).
    public var server: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        row = try c.req("row")
        matches = try c.get("matches", Matches())
        server = try c.get("server", false)
    }
}

/// Where a search matched, as UTF-8 byte ranges into the row's own strings.
public struct Matches: Sendable, Hashable, Decodable {
    public var subject: [ByteRange] = []
    public var sender: [ByteRange] = []
    public var participants: [ByteRange] = []
    public var preview: [ByteRange] = []
    public var addresses: [AddressMatch] = []
    public var body: Excerpt?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        subject = try c.get("subject", [])
        sender = try c.get("sender", [])
        participants = try c.get("participants", [])
        preview = try c.get("preview", [])
        addresses = try c.get("addresses", [])
        body = try c.opt("body")
    }
}

public struct AddressMatch: Sendable, Hashable, Decodable {
    public var name: String
    public var address: String
    public var ranges: [ByteRange]
    public var sender: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = try c.get("name", "")
        address = try c.get("address", "")
        ranges = try c.get("ranges", [])
        sender = try c.get("sender", false)
    }
}

public struct Excerpt: Sendable, Hashable, Decodable {
    public var text: String
    public var ranges: [ByteRange]
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        text = try c.get("text", "")
        ranges = try c.get("ranges", [])
    }
}

/// A search operator that was not used, and why ("badDate", "badAge", "unknownIs"…).
public struct RejectedOperator: Sendable, Hashable, Decodable {
    public var token: String
    public var reason: String
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        token = try c.get("token", "")
        reason = try c.get("reason", "")
    }
}

// MARK: New mail

/// `NewMail`'s answer: keep `last` and ask again with it.
public struct ArrivalPage: Sendable, Hashable, Decodable {
    public var items: [Arrival]
    public var last: Int64
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        items = try c.get("items", [])
        last = try c.req("last")
    }
}

/// One unread inbox arrival.
public struct Arrival: Sendable, Hashable, Decodable {
    public var seq: Int64
    /// The conversation: open it with this key.
    public var key: ConversationKey
    public var message: MessageID
    public var from: String
    public var address: String?
    public var subject: String
    public var preview: String
    public var arrivedMs: Int64
    public var dateMs: Int64
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        seq = try c.req("seq")
        key = try c.req("key")
        message = try c.req("message")
        from = try c.get("from", "")
        address = try c.opt("address")
        subject = try c.get("subject", "")
        preview = try c.get("preview", "")
        arrivedMs = try c.get("arrived_ms", 0)
        dateMs = try c.get("date_ms", 0)
    }
}
