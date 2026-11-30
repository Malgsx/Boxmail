import Foundation

/// Why the engine could not do a command (`inbox_api::Fault`). Arrives as `{"fault":…}` with
/// HTTP 200 from `POST /api/command`; the client throws it as `InboxError.fault`.
public enum Fault: Error, Sendable, Hashable, Codable {
    /// This profile is open in another writer.
    case busy
    /// The mail server cannot be reached.
    case offline
    /// Sign-in is required for the mail account (not this device's session).
    case authRequired
    case certificate
    case serverRefused
    case credentials
    /// The provider asked to retry after this many seconds.
    case rateLimited(seconds: UInt64)
    case readOnly
    /// The view, draft or revision named is no longer current: read it again.
    case stale
    /// The command or target is invalid (also: a local-only command from a phone, a conversation
    /// id where a message id belongs).
    case invalid
    case storage
    /// Too much is already waiting: retry later.
    case full
    /// The engine stopped.
    case closed
    case provider(ProviderFailure)
    /// A fault this client does not know yet.
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Busy": self = .busy
        case "Offline": self = .offline
        case "AuthRequired": self = .authRequired
        case "Certificate": self = .certificate
        case "ServerRefused": self = .serverRefused
        case "Credentials": self = .credentials
        case "ReadOnly": self = .readOnly
        case "Stale": self = .stale
        case "Invalid": self = .invalid
        case "Storage": self = .storage
        case "Full": self = .full
        case "Closed": self = .closed
        case "RateLimited" where !v.isUnit: self = .rateLimited(seconds: try v.value(UInt64.self))
        case "Provider" where !v.isUnit: self = .provider(try v.value(ProviderFailure.self))
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .busy: try encoder.encodeUnit("Busy")
        case .offline: try encoder.encodeUnit("Offline")
        case .authRequired: try encoder.encodeUnit("AuthRequired")
        case .certificate: try encoder.encodeUnit("Certificate")
        case .serverRefused: try encoder.encodeUnit("ServerRefused")
        case .credentials: try encoder.encodeUnit("Credentials")
        case .readOnly: try encoder.encodeUnit("ReadOnly")
        case .stale: try encoder.encodeUnit("Stale")
        case .invalid: try encoder.encodeUnit("Invalid")
        case .storage: try encoder.encodeUnit("Storage")
        case .full: try encoder.encodeUnit("Full")
        case .closed: try encoder.encodeUnit("Closed")
        case .rateLimited(let s): try encoder.encodeVariant("RateLimited", s)
        case .provider(let p): try encoder.encodeVariant("Provider", p)
        case .unknown(let name, let data):
            if let data { try encoder.encodeVariant(name, data) } else { try encoder.encodeUnit(name) }
        }
    }

    /// Seconds to wait before retrying, when the fault says.
    public var retryAfter: UInt64? {
        switch self {
        case .rateLimited(let s): return s
        case .provider(let p) where p.kind == .rateLimited: return p.retryAfter
        default: return nil
        }
    }

    /// Worth retrying later without the person changing anything.
    public var isTransient: Bool {
        switch self {
        case .offline, .busy, .full, .rateLimited: return true
        case .provider(let p): return p.kind == .unavailable || p.kind == .rateLimited
        default: return false
        }
    }

    /// A stable code, as the engine's `Fault::code`: the provider's reason, else the kind's name.
    public var code: String {
        switch self {
        case .busy: return "busy"
        case .offline: return "offline"
        case .authRequired: return "authRequired"
        case .certificate: return "certificate"
        case .serverRefused: return "serverRefused"
        case .credentials: return "credentials"
        case .rateLimited: return "rateLimited"
        case .readOnly: return "readOnly"
        case .stale: return "stale"
        case .invalid: return "invalid"
        case .storage: return "storage"
        case .full: return "full"
        case .closed: return "closed"
        case .provider(let p): return p.reason
        case .unknown(let name, _): return name.prefix(1).lowercased() + name.dropFirst()
        }
    }
}

extension Fault: LocalizedError {
    /// The engine's own sentences (`fault.rs`).
    public var errorDescription: String? {
        switch self {
        case .busy: return "This profile is open in another writer."
        case .offline: return "The mail server cannot be reached."
        case .authRequired: return "Sign-in is required; check your credentials or authorise the account again."
        case .certificate: return "A verified TLS connection could not be established."
        case .serverRefused: return "The mail server refused the request."
        case .credentials: return "The credential store is unavailable."
        case .rateLimited(let s): return "The provider asked Inbox to retry after \(s) seconds."
        case .readOnly: return "This action is unavailable for a read-only account."
        case .stale: return "The mailbox changed. Refresh and try again."
        case .invalid: return "The command or target is invalid."
        case .storage: return "The local database could not complete the request."
        case .full: return "The engine is at capacity. Retry on a later frame."
        case .closed: return "The engine stopped."
        case .provider(let p): return p.sentence
        case .unknown(let name, _): return "The service reported \(name)."
        }
    }
}

/// A provider's refusal (`inbox_source::ProviderFailure`).
public struct ProviderFailure: Sendable, Hashable, Codable {
    public var kind: FailureKind
    public var status: Int?
    /// A stable reason code: "pendingMailActions", "attachmentTooLarge", "messageTooLarge"…
    public var reason: String
    public var domain: String
    public var retryAfter: UInt64?

    public init(kind: FailureKind, status: Int? = nil, reason: String, domain: String = "client", retryAfter: UInt64? = nil) {
        self.kind = kind; self.status = status; self.reason = reason; self.domain = domain; self.retryAfter = retryAfter
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        kind = try c.get("kind", .unknown(""))
        status = try c.opt("status")
        reason = try c.get("reason", "")
        domain = try c.get("domain", "")
        retryAfter = try c.opt("retry_after")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(kind, "kind")
        try c.put(status, "status")
        try c.put(reason, "reason")
        try c.put(domain, "domain")
        try c.put(retryAfter, "retry_after")
    }

    public var sentence: String {
        switch kind {
        case .rateLimited: return "The provider asked Inbox to slow down."
        case .permission: return "The provider denied permission for this mail request."
        case .notFound: return "The requested mail is no longer available."
        case .invalidRequest: return "The provider rejected a mail request as invalid."
        case .unavailable: return "The mail provider is temporarily unavailable."
        case .refused: return "The mail provider refused this request."
        case .invalidResponse: return "Inbox could not interpret the mail response."
        case .limit: return "The message exceeds the reader's size or nesting limit."
        case .unknown: return "The mail provider refused this request (\(reason))."
        }
    }
}

/// `inbox_source::FailureKind`.
public enum FailureKind: Sendable, Hashable, Codable {
    case rateLimited, permission, notFound, invalidRequest, refused, unavailable, invalidResponse, limit
    case unknown(String)

    public init(from decoder: any Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        switch s {
        case "RateLimited": self = .rateLimited
        case "Permission": self = .permission
        case "NotFound": self = .notFound
        case "InvalidRequest": self = .invalidRequest
        case "Refused": self = .refused
        case "Unavailable": self = .unavailable
        case "InvalidResponse": self = .invalidResponse
        case "Limit": self = .limit
        default: self = .unknown(s)
        }
    }

    public var name: String {
        switch self {
        case .rateLimited: return "RateLimited"
        case .permission: return "Permission"
        case .notFound: return "NotFound"
        case .invalidRequest: return "InvalidRequest"
        case .refused: return "Refused"
        case .unavailable: return "Unavailable"
        case .invalidResponse: return "InvalidResponse"
        case .limit: return "Limit"
        case .unknown(let s): return s
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(name)
    }
}
