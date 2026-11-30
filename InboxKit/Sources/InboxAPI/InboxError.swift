import Foundation

/// Everything the client throws. A service fault is `.fault`; the rest are about getting there.
public enum InboxError: Error, Sendable {
    /// The engine answered with a fault (HTTP 200, `{"fault":…}`).
    case fault(Fault)
    /// The service speaks another protocol than 1 (`/api/info` or the event stream's `hello`).
    /// Final: do not retry.
    case unsupportedProtocol(Int)
    /// 401: the token is missing, expired or revoked. Final for that token; sign in again.
    case unauthorized
    /// 403: refused for this principal (a local-only route, or a session that may not do it).
    case forbidden(String?)
    /// 404 on a one-time `/api/files/<id>` download: spent or expired (five minutes). Ask for the
    /// `Attachment` again.
    case fileGone
    /// 503: too many streams or large bodies at once; retry later.
    case unavailable
    /// Any other HTTP status: 400 (malformed body), 408 (too slow), 413 (body over 32 MiB),
    /// 421 (wrong Host), and so on.
    case httpStatus(Int, body: String?)
    /// The command would be over the 32 MiB frame once encoded. Nothing was sent.
    case requestTooLarge(bytes: Int, limit: Int)
    /// The answer was not the kind the command asks for.
    case unexpectedAnswer(expected: String, got: String)
    /// The service origin is invalid or does not use HTTPS (except explicit debug loopback).
    case invalidServiceURL
    /// The body could not be read as the protocol says.
    case malformedResponse(String)
    /// A path that cannot be fetched from this client (not a relative `/api/files/…`).
    case notDownloadable(String)
    /// The network itself failed (URLError and the like).
    case transport(any Error)
    /// The token provider threw: there is no session to send. Final until it can give one.
    case tokenUnavailable(any Error)

    /// The fault, when this is one.
    public var fault: Fault? {
        if case .fault(let f) = self { return f }
        return nil
    }

    /// Whether reconnecting without changing the credential or endpoint cannot help.
    public var isFinal: Bool {
        switch self {
        case .unauthorized, .forbidden, .unsupportedProtocol, .tokenUnavailable, .invalidServiceURL: return true
        default: return false
        }
    }
}

extension InboxError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .fault(let f): return f.errorDescription
        case .unsupportedProtocol(let n): return "This Mac's Inbox speaks protocol \(n); this app speaks protocol \(InboxLimits.protocolVersion)."
        case .unauthorized: return "This device is no longer signed in."
        case .forbidden(let why): return why ?? "This device may not do that."
        case .fileGone: return "The download expired. Try again."
        case .unavailable: return "Inbox is busy. Try again in a moment."
        case .httpStatus(let s, _): return "Inbox answered HTTP \(s)."
        case .requestTooLarge(let b, let l): return "That is too large to send (\(b) bytes; the limit is \(l))."
        case .unexpectedAnswer(let e, let g): return "Expected \(e) from Inbox, got \(g)."
        case .invalidServiceURL: return "Inbox requires a valid HTTPS service address."
        case .malformedResponse(let why): return "Inbox's answer could not be read: \(why)"
        case .notDownloadable(let p): return "\(p) cannot be downloaded from this device."
        case .transport(let e): return e.localizedDescription
        case .tokenUnavailable(let e): return e.localizedDescription
        }
    }
}

/// Numbers the protocol fixes.
public enum InboxLimits {
    /// The only protocol this client speaks (`inbox_api::wire::PROTOCOL`).
    public static let protocolVersion = 1
    /// The largest frame or `/api/command` body either side takes (`FRAME_LIMIT`, 32 MiB).
    public static let frameLimit = 32 * 1024 * 1024
    /// The largest attachment the engine fetches (`ATTACHMENT_LIMIT`, 64 MiB decoded).
    public static let attachmentLimit: UInt64 = 64 * 1024 * 1024
    /// Files on one draft.
    public static let filesPerDraft = 100
    /// Room kept in a frame for the command's JSON around an `AttachBytes` payload.
    public static let attachEnvelopeAllowance = 64 * 1024
    /// The most bytes one `AttachBytes` can carry from a phone: base64 makes 3 bytes 4, and the
    /// whole command must fit in the 32 MiB frame. About 24 MiB.
    public static let maxAttachBytes = (frameLimit - attachEnvelopeAllowance) / 4 * 3
    /// How long one `AttachBytes` may take. A phone's 24 MiB becomes 32 MiB of base64, which on a
    /// slow uplink can outlast the client's usual command timeout (and a tunnel that stalls for a
    /// minute must not leave a file's fate unknown: nothing retries it by the same id).
    public static let attachTimeout: TimeInterval = 300
    /// `View.limit` is clamped to this range by the service.
    public static let viewLimit = 1...100
}
