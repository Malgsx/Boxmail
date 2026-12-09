import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A request typed (or dictated) in the ask box, carried out on the paired Mac by its agent; the
/// answer comes back as a short text. The live client is InboxLive's `AskClient`
/// (`POST /api/ask`, `GET /api/ask/<id>`); the demo has `DemoAsker`.
public protocol MacAsker: Sendable {
    /// Leaves the request on the Mac, with what's on screen (nil: nothing). Throws `AskError`
    /// when the Mac won't take it.
    func send(id: UUID, text: String, context: AskContext?) async throws
    /// The same, with the recent exchanges (and, for feedback, the app) beside the screen.
    /// Askers that don't implement it send the screen alone.
    func send(id: UUID, text: String, attachment: AskAttachment) async throws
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
/// What goes with a request besides its words, as the Mac's `context` object: the screen, the
/// Ask window's recent exchanges (so "yes" or "do it" means what the last answer proposed), and
/// for feedback what the app is. The Mac takes at most `AskContext.maxBytes` of it: the oldest
/// exchanges go first, then the screen's rows.
public struct AskAttachment: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// A request for the Mac's agent (the Ask bar).
        case ask
        /// Feedback about Box Mail, for the owner to read and approve on the Mac.
        case feedback
    }

    /// One earlier exchange: the request, what came of it, when it was asked. `failed`: it
    /// didn't happen, and `answer` says why (not something the Mac's agent said).
    public struct Earlier: Equatable, Sendable {
        public var question: String
        public var answer: String
        public var at: Date
        public var failed: Bool

        public init(question: String, answer: String, at: Date, failed: Bool = false) {
            self.question = AskContext.clip(question, to: AskAttachment.maxEarlierCharacters)
            self.answer = AskContext.clip(answer, to: AskAttachment.maxEarlierCharacters)
            self.at = at
            self.failed = failed
        }
    }

    /// The app, for feedback: its build, the iOS version, the device model.
    public struct App: Equatable, Sendable {
        public var build: String
        public var ios: String
        public var device: String

        public init(build: String, ios: String, device: String) {
            self.build = build
            self.ios = ios
            self.device = device
        }

        /// This app on this device.
        public static var current: App {
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            let v = ProcessInfo.processInfo.operatingSystemVersion
            var system = utsname()
            uname(&system)
            let machine = withUnsafeBytes(of: &system.machine) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return App(build: build, ios: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", device: machine.isEmpty ? "?" : machine)
        }
    }

    /// Each earlier request and answer is cut to this many characters.
    public static let maxEarlierCharacters = 600
    /// Exchanges that go with a request: at most this many, from the last `followUpWindow`.
    public static let maxEarlierForAsk = 4
    public static let followUpWindow: TimeInterval = 30 * 60
    /// Exchanges that go with feedback (from the same half hour).
    public static let maxEarlierForFeedback = 5

    public var kind: Kind
    public var screen: AskContext?
    /// Oldest first.
    public var earlier: [Earlier]
    public var app: App?

    public init(kind: Kind = .ask, screen: AskContext? = nil, earlier: [Earlier] = [], app: App? = nil) {
        self.kind = kind
        self.screen = screen
        self.earlier = earlier
        self.app = app
    }

    /// Nothing to send along.
    public var isEmpty: Bool { kind == .ask && screen == nil && earlier.isEmpty && app == nil }

    /// The attachment and its encoding, within \`limit\` bytes: the oldest exchanges dropped first,
    /// then the screen's rows from the end, then the screen. Nil if even that is too big.
    public func fitted(limit: Int = AskContext.maxBytes, encode: (AskAttachment) throws -> Data) rethrows -> (AskAttachment, Data)? {
        var trial = self
        while true {
            let data = try encode(trial)
            if data.count <= limit { return (trial, data) }
            if !trial.earlier.isEmpty {
                trial.earlier.removeFirst()
            } else if let screen = trial.screen, !screen.items.isEmpty {
                trial.screen?.items.removeLast()
            } else if trial.screen != nil {
                trial.screen = nil
            } else {
                return nil
            }
        }
    }
}

public extension MacAsker {
    /// A Mac asker that only knows the screen: a request goes with the screen alone. Feedback
    /// can't go this way (it would reach the Mac as an ordinary request): it's refused.
    func send(id: UUID, text: String, attachment: AskAttachment) async throws {
        guard attachment.kind == .ask else { throw AskError.unsupported }
        try await send(id: id, text: text, context: attachment.screen)
    }
}