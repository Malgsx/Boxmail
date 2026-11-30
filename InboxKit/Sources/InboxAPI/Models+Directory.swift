import Foundation

/// The answer to `Directory` (`inbox_api::DirectoryPage`): accounts, mailboxes and the unified
/// scopes, and `revision`, the store version every `View` and action is checked against.
public struct DirectoryPage: Sendable, Hashable, Decodable {
    /// Being repaired now: hold on this page.
    public var repairing: Bool
    public var network: NetworkPath
    public var downloadAnyway: Bool
    public var diskFull: Bool
    public var damaged: Bool
    /// What the last start's repair did (`mail::Repair`), kept as JSON: say it once.
    public var repaired: JSONValue?
    public var failedSignIn: FailedSignIn?
    public var revision: UInt64
    public var accounts: [Account]
    /// Every account's mailboxes, in sidebar order (nest with `parent`/`leaf`/`depth`).
    public var boxes: [BoxInfo]
    /// The cross-account scopes: @inboxes, @starred, @drafts, @sent, @live, @junk, @trash.
    public var unified: [BoxInfo]
    public var inbox: Count
    public var providerInbox: Count?
    public var providerStarred: Count?
    public var starred: Count

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        repairing = try c.get("repairing", false)
        network = try c.get("network", .unknown)
        downloadAnyway = try c.get("download_anyway", false)
        diskFull = try c.get("disk_full", false)
        damaged = try c.get("damaged", false)
        repaired = try c.opt("repaired")
        failedSignIn = try c.opt("failed_sign_in")
        revision = try c.req("revision")
        accounts = try c.get("accounts", [])
        boxes = try c.get("boxes", [])
        unified = try c.get("unified", [])
        inbox = try c.get("inbox", Count())
        providerInbox = try c.opt("provider_inbox")
        providerStarred = try c.opt("provider_starred")
        starred = try c.get("starred", Count())
    }

    /// The boxes of one account, in sidebar order.
    public func boxes(of account: AccountID) -> [BoxInfo] { boxes.filter { $0.account == account } }
}

/// This Mac's network path.
public enum NetworkPath: OpenStringEnum {
    case unknown, offline, metered, constrained, unmetered
    case other(String)
    public init(wire: String) {
        switch wire {
        case "Unknown": self = .unknown
        case "Offline": self = .offline
        case "Metered": self = .metered
        case "Constrained": self = .constrained
        case "Unmetered": self = .unmetered
        default: self = .other(wire)
        }
    }
    public var wire: String {
        switch self {
        case .unknown: return "Unknown"
        case .offline: return "Offline"
        case .metered: return "Metered"
        case .constrained: return "Constrained"
        case .unmetered: return "Unmetered"
        case .other(let s): return s
        }
    }
}

/// A sign-in to add an account that saved nothing.
public struct FailedSignIn: Sendable, Hashable, Decodable {
    public var atMs: Int64
    public var kind: String
    public var fault: String
    public var words: String
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        atMs = try c.get("at_ms", 0)
        kind = try c.get("kind", "")
        fault = try c.get("fault", "")
        words = try c.get("words", "")
    }
}

/// One account as the directory lists it (`inbox_api::Account`): the parts a phone shows.
/// Settings-only facts (Google clients, write rights, prefetch, identity checks) are kept in
/// `extra` as JSON rather than modelled.
public struct Account: Sendable, Hashable, Decodable, Identifiable {
    public var info: AccountInfo
    public var inventory: Inventory
    public var rights: Capabilities
    public var sync: SyncState
    /// Set while syncing fails: say what is true ("Offline since 9:40").
    public var trouble: Trouble?
    public var backfill: BackfillState
    public var pendingChanges: Int
    public var lastSyncedMs: Int64?
    public var lastCheckedMs: Int64?
    /// What one message may carry in files, decoded bytes; nil until known.
    public var sendLimit: UInt64?
    public var identities: [SendAs]
    /// Every other field, as sent.
    public var extra: [String: JSONValue]

    public var id: AccountID { info.id }

    static let modelled: Set<String> = ["info", "inventory", "rights", "sync", "trouble", "backfill", "pending_changes",
                                        "last_synced_ms", "last_checked_ms", "send_limit", "identities"]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        info = try c.req("info")
        inventory = try c.get("inventory", Inventory())
        rights = try c.get("rights", Capabilities())
        sync = try c.get("sync", .idle)
        trouble = try c.opt("trouble")
        backfill = try c.get("backfill", .other(""))
        pendingChanges = try c.get("pending_changes", 0)
        lastSyncedMs = try c.opt("last_synced_ms")
        lastCheckedMs = try c.opt("last_checked_ms")
        sendLimit = try c.opt("send_limit")
        identities = try c.get("identities", [])
        var rest: [String: JSONValue] = [:]
        for key in c.allKeys where !Self.modelled.contains(key.stringValue) {
            rest[key.stringValue] = try? c.decode(JSONValue.self, forKey: key)
        }
        extra = rest
    }
}

/// `mail::AccountInfo`.
public struct AccountInfo: Sendable, Hashable, Decodable {
    public var id: AccountID
    public var name: String
    /// "google", "imap", "microsoft"…
    public var kind: String
    public var owner: String
    public var address: String?
    /// The account's colour, as a hue in degrees.
    public var hue: Double
    /// "labels" or "folders".
    public var filing: String

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.req("id")
        name = try c.get("name", "")
        kind = try c.get("kind", "")
        owner = try c.get("owner", "")
        address = try c.opt("address")
        hue = try c.get("hue", 0)
        filing = try c.get("filing", "")
    }
}

/// How much of the mailbox is here.
public struct Inventory: Sendable, Hashable, Decodable {
    public var messages: Int = 0
    public var ofAbout: Int?
    public var eta: BackfillEta?
    /// "meteredNetwork" or "lowDataMode" while older mail waits.
    public var paused: String?
    public var missingSince: Int64?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        messages = try c.get("messages", 0)
        ofAbout = try c.opt("of_about")
        eta = try c.opt("eta")
        paused = try c.opt("paused")
        missingSince = try c.opt("missing_since")
    }
}

public struct BackfillEta: Sendable, Hashable, Decodable {
    public var seconds: UInt64
    public var messagesLeft: UInt64
    public var unitsLeft: UInt64
    public var updatedMs: Int64
    public var measured: Bool
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        seconds = try c.get("seconds", 0)
        messagesLeft = try c.get("messages_left", 0)
        unitsLeft = try c.get("units_left", 0)
        updatedMs = try c.get("updated_ms", 0)
        measured = try c.get("measured", false)
    }
}

/// What the account may do (`inbox_api::Capabilities`).
public struct Capabilities: Sendable, Hashable, Decodable {
    public var canSend = false
    public var open = false
    public var mark: Authority = .refused
    public var star: Authority = .refused
    public var archive: Authority = .refused
    public var trash: Authority = .refused
    public var remoteWrites = false
    public var server: [String] = []

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        canSend = try c.get("can_send", false)
        open = try c.get("open", false)
        mark = try c.get("mark", .other(""))
        star = try c.get("star", .other(""))
        archive = try c.get("archive", .other(""))
        trash = try c.get("trash", .other(""))
        remoteWrites = try c.get("remote_writes", false)
        server = try c.get("server", [])
    }
}

public enum Authority: OpenStringEnum {
    case remote, localOnly, refused
    case other(String)
    public init(wire: String) {
        switch wire {
        case "Remote": self = .remote
        case "LocalOnly": self = .localOnly
        case "Refused": self = .refused
        default: self = .other(wire)
        }
    }
    public var wire: String {
        switch self {
        case .remote: return "Remote"
        case .localOnly: return "LocalOnly"
        case .refused: return "Refused"
        case .other(let s): return s
        }
    }
}

public enum BackfillState: OpenStringEnum {
    case local, notStarted, partial, complete
    case other(String)
    public init(wire: String) {
        switch wire {
        case "Local": self = .local
        case "NotStarted": self = .notStarted
        case "Partial": self = .partial
        case "Complete": self = .complete
        default: self = .other(wire)
        }
    }
    public var wire: String {
        switch self {
        case .local: return "Local"
        case .notStarted: return "NotStarted"
        case .partial: return "Partial"
        case .complete: return "Complete"
        case .other(let s): return s
        }
    }
}

/// `inbox_api::SyncState`.
public enum SyncState: Sendable, Hashable, Decodable {
    case idle
    case removed
    case signInNeeded
    case syncing(pages: Int)
    /// Failing: why, and the wait before the next try in seconds.
    case retry(cause: Fault, delay: TimeInterval)
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Idle": self = .idle
        case "Removed": self = .removed
        case "SignInNeeded": self = .signInNeeded
        case "Syncing" where !v.isUnit:
            self = .syncing(pages: try v.fields().get("pages", 0))
        case "Retry" where !v.isUnit:
            let f = try v.fields()
            // serde writes a std::time::Duration as {"secs":u64,"nanos":u32}.
            var delay: TimeInterval = 0
            if f.contains(AnyKey("delay")) {
                let d = try f.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("delay"))
                let secs: UInt64 = try d.get("secs", 0)
                let nanos: UInt64 = try d.get("nanos", 0)
                delay = TimeInterval(secs) + TimeInterval(nanos) / 1_000_000_000
            }
            self = .retry(cause: try f.get("cause", .unknown(name: "", data: nil)), delay: delay)
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }
}

/// Why an account is not syncing.
public struct Trouble: Sendable, Hashable, Decodable {
    /// "Offline", "SignIn", "Certificate", "ServerRefusing", "RateLimited", "Unavailable",
    /// "Storage", "Other".
    public var kind: String
    public var sinceMs: Int64
    public var attempts: Int
    public var nextAttemptMs: Int64?
    public var reason: String?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        kind = try c.get("kind", "Other")
        sinceMs = try c.get("since_ms", 0)
        attempts = try c.get("attempts", 0)
        nextAttemptMs = try c.opt("next_attempt_ms")
        reason = try c.opt("reason")
    }
}

/// An address the account sends as.
public struct SendAs: Sendable, Hashable, Decodable {
    public var address: String
    public var name: String
    public var isDefault: Bool
    public var verified: Bool
    public var signatureHTML: String
    public var signature: String
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        address = try c.req("address")
        name = try c.get("name", "")
        isDefault = try c.get("default", false)
        verified = try c.get("verified", false)
        signatureHTML = try c.get("signature_html", "")
        signature = try c.get("signature", "")
    }
}

/// A mailbox, label or unified scope (`mail::BoxInfo`).
public struct BoxInfo: Sendable, Hashable, Decodable, Identifiable {
    /// Empty for a unified scope.
    public var account: AccountID
    /// The scope for `MailScope.mailbox`, `SubmitMail.scope` and `SearchMail.scope`.
    public var id: BoxID
    public var name: String
    /// "inbox", "sent", "drafts", "trash", "junk", "label"…
    public var role: String
    public var count: Count
    public var parent: BoxID?
    public var leaf: String
    public var depth: Int
    /// Not for a sidebar (Gmail categories, Unread, Important…).
    public var hidden: Bool
    /// "Complete", "Pending" or "Unknown": an empty box is empty for good only when Complete.
    public var backfill: String
    public var assigned: Bool
    public var suggestedRole: String?
    /// The label's colours on the provider (Gmail), "#rrggbb".
    public var color: LabelColor?
    /// The provider's own count while older mail is still to come.
    public var provider: Count?
    /// "conversations", "messages" or "mixed".
    public var providerUnit: String?

    public var isUnified: Bool { account.rawValue.isEmpty }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        account = try c.get("account", "")
        id = try c.req("id")
        name = try c.get("name", "")
        role = try c.get("role", "")
        count = try c.get("count", Count())
        parent = try c.opt("parent")
        leaf = try c.get("leaf", name)
        depth = try c.get("depth", 0)
        hidden = try c.get("hidden", false)
        backfill = try c.get("backfill", "Unknown")
        assigned = try c.get("assigned", false)
        suggestedRole = try c.opt("suggested_role")
        color = try c.opt("color")
        provider = try c.opt("provider")
        providerUnit = try c.opt("provider_unit")
    }
}

public struct LabelColor: Sendable, Hashable, Decodable {
    public var background: String
    public var text: String
    public init(from decoder: any Decoder) throws {
        let p = try Pair<String, String>(from: decoder)
        background = p.first
        text = p.second
    }
}
