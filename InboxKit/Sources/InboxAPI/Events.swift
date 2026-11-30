import Foundation

/// `GET /api/info`.
public struct ServiceInfo: Sendable, Hashable, Decodable {
    public var version: String
    public var `protocol`: Int
    public var remoteEnabled: Bool
    /// `https://<route>.<tunnel-host>` while remote access is on.
    public var remoteURL: URL?
    /// Whether this client may use local-only commands. Always false for a phone.
    public var local: Bool

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        version = try c.get("version", "")
        `protocol` = try c.req("protocol")
        local = try c.get("local", false)
        if c.contains(AnyKey("remote")), let remote = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("remote")) {
            remoteEnabled = try remote.get("enabled", false)
            remoteURL = (try remote.opt("url", as: String.self)).flatMap(URL.init(string:))
        } else {
            remoteEnabled = false
            remoteURL = nil
        }
    }
}

/// The first frame of the socket and the event stream.
public struct Hello: Sendable, Hashable, Decodable {
    public var `protocol`: Int
    public var version: String
    public var local: Bool
    public var accountCount: Int
    /// Which Mac this is (`s_…`), nil on one with no id.
    public var server: String?
    public var meshRevision: UInt64?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        `protocol` = try c.req("protocol")
        version = try c.get("version", "")
        local = try c.get("local", false)
        accountCount = try c.get("account_count", 0)
        server = try c.opt("server")
        meshRevision = try c.opt("mesh_revision")
    }
}

/// A broadcast about the store (`inbox_api::Notice`).
public enum Notice: Sendable, Hashable, Decodable {
    /// Something changed: re-read what the flags name.
    case changed(Changed)
    /// An account's sync state changed.
    case account(account: AccountID, state: SyncState, delta: JSONValue?)
    case unknown(name: String, data: JSONValue?)

    public struct Changed: Sendable, Hashable, Decodable {
        public var revision: UInt64
        public var accounts: [AccountID]
        public var threads: [ConversationKey]
        /// Re-read `Directory`.
        public var directory: Bool
        /// Re-read the `View`.
        public var list: Bool
        /// Re-read an open reader (if its key is in `threads`, or `wholeAccount`).
        public var reader: Bool
        public var wholeAccount: Bool

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            revision = try c.get("revision", 0)
            accounts = try c.get("accounts", [])
            threads = try c.get("threads", [])
            directory = try c.get("directory", false)
            list = try c.get("list", false)
            reader = try c.get("reader", false)
            wholeAccount = try c.get("whole_account", false)
        }

        /// Whether an open reader on `key` should be read again.
        public func touches(_ key: ConversationKey) -> Bool {
            reader && (threads.contains(key) || (wholeAccount && accounts.contains(key.account)))
        }
    }

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Changed" where !v.isUnit: self = .changed(try v.value())
        case "Account" where !v.isUnit:
            let f = try v.fields()
            self = .account(account: try f.req("account"), state: try f.get("state", .unknown(name: "", data: nil)), delta: try f.opt("delta"))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// An outbox change (`mail::OutgoingChange`).
public struct OutgoingChange: Sendable, Hashable, Decodable {
    public var id: SubmissionID
    public var account: AccountID
    public var state: String
    public var filing: String
    public var progress: ByteProgress?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        account = try c.get("account", "")
        state = try c.get("state", "")
        filing = try c.get("filing", "")
        progress = try c.opt("progress")
    }
}

/// A draft's place on the server changed (`inbox_api::DraftChange`).
public struct DraftChange: Sendable, Hashable, Decodable {
    public var id: DraftID
    public var account: AccountID
    public var server: DraftServer
    public var other: String?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        account = try c.get("account", "")
        server = try c.get("server", .local)
        other = try c.opt("other")
    }
}

/// One frame of the event stream (`inbox_api::wire::ServerMessage`, tagged by `"type"`), plus
/// the stream's own signals (`.disconnected`).
public enum ServiceEvent: Sendable, Hashable, Decodable {
    case hello(Hello)
    case ready
    case startupFailed(Fault)
    case notice(Notice)
    /// Broadcasts were missed: reload `Directory`, the `View` and an open reader. The
    /// reconnecting stream also sends `missed: 0` after every reconnect, because SSE has no
    /// resume and anything may have changed meanwhile.
    case refreshRequired(missed: UInt64)
    case outgoing(OutgoingChange)
    case draft(DraftChange)
    /// `repair` frames: `"Repairing"` or `{"Repaired":…}`.
    case repair(JSONValue?)
    /// The service is stopping; the stream reconnects when it is back.
    case stopped
    /// Synthetic: the stream dropped and is reconnecting after `retryIn` seconds.
    case disconnected(retryIn: TimeInterval)
    /// A frame of a type this client does not know (socket-only frames included).
    case unknown(type: String, frame: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let type: String = try c.req("type")
        switch type {
        case "hello": self = .hello(try Hello(from: decoder))
        case "ready": self = .ready
        case "startup_failed": self = .startupFailed(try c.get("fault", .unknown(name: "", data: nil)))
        case "notice": self = .notice(try c.req("notice"))
        case "refresh_required": self = .refreshRequired(missed: try c.get("missed", 0))
        case "outgoing": self = .outgoing(try c.req("change"))
        case "draft": self = .draft(try c.req("change"))
        case "repair": self = .repair(try c.opt("progress"))
        case "stopped": self = .stopped
        default: self = .unknown(type: type, frame: try? JSONValue(from: decoder))
        }
    }

    /// Whether what the client shows should be read again (`Directory`, `View`, `Reader`).
    public var requiresRefresh: Bool {
        switch self {
        case .refreshRequired: return true
        case .notice(.changed(let c)): return c.directory || c.list || c.reader
        default: return false
        }
    }
}
