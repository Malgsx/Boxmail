import Foundation

/// A request typed (or dictated) in the ask box, carried out on the paired Mac by its agent; the
/// answer comes back as a short text. The live client is InboxLive's `AskClient`
/// (`POST /api/ask`, `GET /api/ask/<id>`); the demo has `DemoAsker`.
public protocol MacAsker: Sendable {
    /// Leaves the request on the Mac, with what's on screen (nil: nothing). Throws `AskError`
    /// when the Mac won't take it.
    func send(id: UUID, text: String, context: AskContext?) async throws
    /// Where the request is. Throws `AskError.expired` once the Mac has forgotten it.
    func status(id: UUID) async throws -> AskStatus
}

/// What the Mac says about a request.
public struct AskStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        /// Taken, not started.
        case waiting
        /// The agent is on it.
        case working
        case done
        case failed
    }

    public var state: State
    /// The agent's words: the result when done, why when failed. Nil until then.
    public var answer: String?

    public init(state: State, answer: String? = nil) {
        self.state = state
        self.answer = answer
    }
}

public enum AskError: Error, Equatable, Sendable {
    /// The Mac's service predates the ask box (404/405 on `POST /api/ask`).
    case unsupported
    /// Too many requests running on the Mac (429).
    case busy
    case unauthorized
    /// The Mac no longer knows the request (404 on `GET /api/ask/<id>`).
    case expired
    /// Empty, or longer than `AskLimit.maxCharacters`.
    case invalidText
    /// The Mac refused the screen context (400 `{"error":"context"}`).
    case context
    /// Any other status.
    case refused(Int)
}

public enum AskLimit {
    /// The most the Mac takes, in Unicode scalars (the Mac counts Rust `char`s).
    public static let maxCharacters = 2000

    /// The request as sent: trimmed; nil when empty or too long.
    public static func prepared(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= maxCharacters else { return nil }
        return trimmed
    }

    /// How far over the limit, 0 when within it.
    public static func over(_ text: String) -> Int {
        max(0, text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count - maxCharacters)
    }
}

/// The Ask bar: the prompt under the list, kept on this iPhone (UserDefaults). On by
/// default.
public enum AskBar {
    public static let key = "BoxMail.askBar"
    public static let defaultValue = true
    public static let title = "Show the Ask bar"
}