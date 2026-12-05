import Foundation
import Observation

/// Read receipts: what the Mac learns about mail sent from Box Mail. A picture in the mail says
/// when it was opened (a hint: some apps fetch pictures by themselves, others block them); a reply,
/// a standard read receipt or a bounce says more. The live source is InboxLive's `ReceiptClient`
/// (`/api/receipts`); the demo has `DemoReceipts`.
public protocol ReceiptSource: Sendable {
    /// The person's sent messages in this conversation that the Mac knows about.
    func receipts(for conversation: ConversationID) async throws -> [MessageReceipt]
    /// The Mac's setting (one for the whole Mac) and what it can do.
    func settings() async throws -> ReceiptSettings
    func setEnabled(_ enabled: Bool) async throws
    /// Whether new mail asks for a read receipt unless the person says otherwise. Only for a Mac
    /// that lists "mdn" among its signals.
    func setAskByDefault(_ ask: Bool) async throws
}

public struct ReceiptSettings: Equatable, Sendable {
    public var enabled: Bool
    /// False while the Mac's remote access for the receipt pictures is down: sent mail goes
    /// untracked until it's back.
    public var ready: Bool
    /// What the Mac can learn besides the picture: "reply", "mdn" (standard read receipts),
    /// "bounce". Empty on an older Mac.
    public var signals: [String]
    public var askByDefault: Bool

    public init(enabled: Bool, ready: Bool = true, signals: [String] = [], askByDefault: Bool = false) {
        self.enabled = enabled
        self.ready = ready
        self.signals = signals
        self.askByDefault = askByDefault
    }

    /// The Mac can ask the recipient's mail app for a read receipt.
    public var canAsk: Bool { signals.contains("mdn") }
}

public enum ReceiptError: Error, Equatable, Sendable {
    /// The Mac's service predates read receipts (404/405), or this part of them.
    case unsupported
    case unauthorized
    case refused(Int)
}

/// One sent message and what's known about it.
public struct MessageReceipt: Equatable, Sendable {
    public struct Open: Equatable, Sendable {
        public enum Via: String, Sendable {
            /// Apple Mail's privacy protection: it fetches pictures by itself, read or not.
            case apple
            /// Gmail's image proxy.
            case google
            case direct
        }

        public var at: Date
        public var via: Via

        public init(at: Date, via: Via) {
            self.at = at
            self.via = via
        }
    }

    /// What the Mac concluded about the message, all recipients considered.
    public enum Status: String, Sendable {
        case sent, delivered
        case openedMaybe = "opened_maybe"
        case opened, read, replied
        case notDelivered = "not_delivered"
    }

    /// Something a recipient's side said back.
    public struct Event: Equatable, Sendable {
        public enum Kind: String, Sendable {
            case reply, read, deleted, delivered
            case autoReply = "auto_reply"
            case bounce
        }

        public var kind: Kind
        public var at: Date
        public var who: String
        public var basis: String?
        /// The reply (or report) as a message in the mailbox, when there is one.
        public var entry: MessageID?

        public init(kind: Kind, at: Date, who: String, basis: String? = nil, entry: MessageID? = nil) {
            self.kind = kind
            self.at = at
            self.who = who
            self.basis = basis
            self.entry = entry
        }
    }

    public var message: MessageID
    public var sentAt: Date
    public var count: Int
    public var first: Date?
    public var last: Date?
    public var opens: [Open]
    /// It carries the picture. An older Mac lists only these, so absent means true.
    public var tracked: Bool
    /// A read receipt was asked for.
    public var asked: Bool
    public var recipients: Int?
    /// Nil from an older Mac, or one this build doesn't understand: worked out from the opens.
    public var status: Status?
    public var statusAt: Date?
    public var statusBy: String?
    public var events: [Event]

    public init(message: MessageID, sentAt: Date, count: Int, first: Date? = nil, last: Date? = nil, opens: [Open] = [],
                tracked: Bool = true, asked: Bool = false, recipients: Int? = nil, status: Status? = nil,
                statusAt: Date? = nil, statusBy: String? = nil, events: [Event] = []) {
        self.message = message
        self.sentAt = sentAt
        self.count = count
        self.first = first
        self.last = last
        self.opens = opens
        self.tracked = tracked
        self.asked = asked
        self.recipients = recipients
        self.status = status
        self.statusAt = statusAt
        self.statusBy = statusBy
        self.events = events
    }

    /// Every open came through Apple Mail's own fetching: it may not have been read at all.
    public var onlyAutomatic: Bool { !opens.isEmpty && opens.allSatisfy { $0.via == .apple } }

    /// There's something to list when the line is tapped.
    public var hasDetails: Bool { !opens.isEmpty || !events.isEmpty }
}

/// The line under a sent message: its words, its glyph, and whether it's a problem.
public struct ReceiptLineInfo: Equatable, Sendable {
    public var text: String
    public var symbol: String
    public var isProblem: Bool
}

/// What a receipt says, in plain words. Never more than the signals can tell.
public enum ReceiptWords {
    public static let title = "Read receipts"
    public static let footnote = "Recipients aren't told unless you ask for a read receipt. Some mail apps open pictures by themselves or block them, so an open is a hint; a reply or read receipt is confirmation."
    public static let contactsNote = "Some apps (Outlook, Thunderbird) show pictures once you're in the recipient's contacts."
    public static let askByDefault = "Ask for read receipts by default"
    public static let askToggle = "Ask for a read receipt"
    public static let askHint = "The recipient may be asked to send one."
    public static let unsupported = "Update Box Mail on your Mac to use read receipts."
    public static let couldntChange = "Your Mac couldn't change this. Try again."
    public static let notReady = "Read receipts need remote access on your Mac."
    public static let notOpened = "Not opened yet"
    public static let maybeAutomatic = "Opened (may be automatic)"
    public static let requested = "Read receipt requested"
    public static let delivered = "Delivered"
    public static let notDelivered = "Not delivered"
    public static let opensTitle = "Opens"
    public static let detailsTitle = "What's known"

    /// The line for a sent message, or nil when there's nothing to say (no picture, nothing asked,
    /// nothing heard back). `recipients` names who it went to, for "· Ana".
    public static func line(_ r: MessageReceipt, clock: MailClock, recipients: [MessageRecipient] = []) -> ReceiptLineInfo? {
        let base: ReceiptLineInfo?
        switch r.status ?? fallbackStatus(r) {
        case .replied:
            base = .init(text: when("Replied", r.statusAt ?? latest(r, .reply), clock), symbol: "arrowshape.turn.up.left", isProblem: false)
        case .read:
            base = .init(text: when("Read", r.statusAt ?? latest(r, .read), clock), symbol: "envelope.open", isProblem: false)
        case .opened:
            base = .init(text: openedWords(r, clock: clock), symbol: "eye", isProblem: false)
        case .openedMaybe:
            base = .init(text: maybeAutomatic, symbol: "eye", isProblem: false)
        case .delivered:
            base = .init(text: delivered, symbol: "checkmark", isProblem: false)
        case .notDelivered:
            base = .init(text: notDelivered, symbol: "exclamationmark.triangle", isProblem: true)
        case .sent:
            if r.tracked { base = .init(text: notOpened, symbol: "eye.slash", isProblem: false) }
            else if r.asked { base = .init(text: requested, symbol: "envelope", isProblem: false) }
            else { base = nil }
        case nil:
            base = nil
        }
        guard var info = base else { return nil }
        if (r.recipients ?? 1) > 1, let by = r.statusBy, r.status != .sent {
            info.text += " · " + name(by, among: recipients)
        }
        let bounced = Set(r.events.filter { $0.kind == .bounce }.map { $0.who.lowercased() })
        if !bounced.isEmpty, r.status != .notDelivered {
            info.text += " · not delivered to \(bounced.count)"
        }
        return info
    }

    /// What an older Mac (or an unknown status) leaves to be worked out: from the opens, or the
    /// newest thing heard back; nothing for an untracked message with nothing heard.
    static func fallbackStatus(_ r: MessageReceipt) -> MessageReceipt.Status? {
        if let newest = r.events.max(by: { $0.at < $1.at }) {
            switch newest.kind {
            case .reply: return .replied
            case .read: return .read
            case .bounce: return .notDelivered
            case .delivered, .autoReply, .deleted: return .delivered
            }
        }
        guard r.tracked else { return r.asked ? .sent : nil }
        let count = max(r.count, r.opens.count)
        if count == 0 { return .sent }
        return r.onlyAutomatic ? .openedMaybe : .opened
    }

    private static func latest(_ r: MessageReceipt, _ kind: MessageReceipt.Event.Kind) -> Date? {
        r.events.filter { $0.kind == kind }.map(\.at).max()
    }

    private static func when(_ word: String, _ date: Date?, _ clock: MailClock) -> String {
        date.map { "\(word) \(clock.listDate($0))" } ?? word
    }

    /// A recipient by the name the message gave them, else their address.
    public static func name(_ address: String, among recipients: [MessageRecipient]) -> String {
        let match = recipients.first { $0.address.caseInsensitiveCompare(address) == .orderedSame }
        guard let n = match?.name, !n.isEmpty, !n.contains("@") else { return address }
        return n.split(separator: " ").first.map(String.init) ?? n
    }

    /// The opens' words: "Opened 3:42 PM", "Opened 3 times · last 5:10 PM".
    static func openedWords(_ r: MessageReceipt, clock: MailClock) -> String {
        let count = max(r.count, r.opens.count)
        let last = r.last ?? r.opens.map(\.at).max() ?? r.first
        let first = r.first ?? r.opens.map(\.at).min() ?? last
        if count <= 1 { return first.map { "Opened \(clock.listDate($0))" } ?? "Opened" }
        return last.map { "Opened \(count) times · last \(clock.listDate($0))" } ?? "Opened \(count) times"
    }

    /// The words from the picture alone (the line before the Mac had other signals).
    public static func status(_ r: MessageReceipt, clock: MailClock) -> String {
        let count = max(r.count, r.opens.count)
        guard count > 0 else { return notOpened }
        if r.onlyAutomatic { return maybeAutomatic }
        return openedWords(r, clock: clock)
    }

    /// One open in the list: "Tue 25 Nov, 14:05", with how it came when that matters.
    public static func open(_ o: MessageReceipt.Open, clock: MailClock) -> String {
        let when = clock.fullDate(o.at)
        switch o.via {
        case .apple: return "\(when) · Apple Mail (may be automatic)"
        case .google: return "\(when) · through Gmail"
        case .direct: return when
        }
    }

    /// One thing heard back, in words.
    public static func event(_ e: MessageReceipt.Event, clock: MailClock, recipients: [MessageRecipient] = []) -> String {
        let who = name(e.who, among: recipients)
        let when = clock.fullDate(e.at)
        switch e.kind {
        case .reply: return "Replied · \(who) · \(when)"
        case .read: return "Read receipt from \(who) · \(when)"
        case .autoReply: return "Automatic reply from \(who) (delivered, not read) · \(when)"
        case .deleted: return "Deleted without reading · \(who) · \(when)"
        case .delivered: return "Delivered to \(who) · \(when)"
        case .bounce: return "Not delivered to \(e.who) · \(when)"
        }
    }

    /// Everything to list when the line is tapped, newest first: what was heard back, then the
    /// opens, by time.
    public static func details(_ r: MessageReceipt, clock: MailClock, recipients: [MessageRecipient] = []) -> [String] {
        let items: [(Date, String)] = r.events.map { ($0.at, event($0, clock: clock, recipients: recipients)) }
            + r.opens.map { ($0.at, "Opened · " + open($0, clock: clock)) }
        return items.sorted { $0.0 > $1.0 }.map(\.1)
    }

    /// The opens, newest first.
    public static func opens(_ r: MessageReceipt) -> [MessageReceipt.Open] {
        r.opens.sorted { $0.at > $1.at }
    }
}

/// The Settings switches for the Mac's read receipts: reads the setting, changes it at once and
/// puts it back with a word if the Mac refuses; says to update the Mac when it can't do this.
@MainActor @Observable
public final class ReceiptSettingModel {
    public enum State: Equatable, Sendable {
        case loading
        case ready
        /// The Mac's service doesn't have read receipts.
        case unsupported
        /// The Mac couldn't be asked (offline): the switch is off and can't be used just now.
        case unavailable
    }

    public private(set) var state: State = .loading
    public private(set) var enabled = false
    /// The Mac can track mail just now (its remote access is up).
    public private(set) var ready = true
    /// The Mac can ask for standard read receipts ("mdn" among its signals).
    public private(set) var canAsk = false
    public private(set) var askByDefault = false
    /// A short sentence after a change that didn't take.
    public private(set) var problem: String?
    @ObservationIgnored private let source: any ReceiptSource

    public init(source: any ReceiptSource) {
        self.source = source
    }

    private func take(_ s: ReceiptSettings) {
        enabled = s.enabled
        ready = s.ready
        canAsk = s.canAsk
        askByDefault = s.askByDefault
    }

    public func load() async {
        do {
            take(try await source.settings())
            state = .ready
        } catch ReceiptError.unsupported {
            state = .unsupported
        } catch {
            state = .unavailable
        }
    }

    public func set(_ on: Bool) async {
        guard state == .ready, on != enabled else { return }
        let was = enabled
        enabled = on
        problem = nil
        do {
            try await source.setEnabled(on)
            // Whether it can track just now comes with the setting: read it again, quietly.
            if let s = try? await source.settings(), state == .ready { ready = s.ready }
        } catch ReceiptError.unsupported {
            enabled = was
            state = .unsupported
        } catch {
            enabled = was
            problem = ReceiptWords.couldntChange
        }
    }

    /// "Ask for read receipts by default": only offered (and only sent) when the Mac can ask.
    public func setAskByDefault(_ on: Bool) async {
        guard state == .ready, canAsk, on != askByDefault else { return }
        askByDefault = on
        problem = nil
        do {
            try await source.setAskByDefault(on)
        } catch {
            askByDefault = !on
            problem = ReceiptWords.couldntChange
        }
    }

    /// The line under the switch saying the Mac can't track mail just now (nil when it can, or
    /// when receipts are off).
    public var notReadyLine: String? { state == .ready && enabled && !ready ? ReceiptWords.notReady : nil }
}