import Foundation
import Observation

/// Read receipts: the Mac puts a tiny picture in mail sent from Box Mail and notes when it's
/// fetched. The live source is InboxLive's `ReceiptClient` (`/api/receipts`); the demo has
/// `DemoReceipts`.
public protocol ReceiptSource: Sendable {
    /// The tracked messages the person sent in this conversation (none for untracked ones).
    func receipts(for conversation: ConversationID) async throws -> [MessageReceipt]
    /// Whether the Mac tracks mail sent from now on (one setting for the whole Mac).
    func isEnabled() async throws -> Bool
    func setEnabled(_ enabled: Bool) async throws
}

public enum ReceiptError: Error, Equatable, Sendable {
    /// The Mac's service predates read receipts (404/405).
    case unsupported
    case unauthorized
    case refused(Int)
}

/// One tracked message and when it was opened.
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

    public var message: MessageID
    public var sentAt: Date
    public var count: Int
    public var first: Date?
    public var last: Date?
    public var opens: [Open]

    public init(message: MessageID, sentAt: Date, count: Int, first: Date? = nil, last: Date? = nil, opens: [Open] = []) {
        self.message = message
        self.sentAt = sentAt
        self.count = count
        self.first = first
        self.last = last
        self.opens = opens
    }

    /// Every open came through Apple Mail's own fetching: it may not have been read at all.
    public var onlyAutomatic: Bool { !opens.isEmpty && opens.allSatisfy { $0.via == .apple } }
}

/// What a receipt says, in plain words. Never more than the pixel can tell.
public enum ReceiptWords {
    public static let title = "Read receipts"
    public static let footnote = "Recipients aren't told. Some mail apps open mail by themselves or block pictures, so a receipt is a good hint, not proof."
    public static let unsupported = "Update Box Mail on your Mac to use read receipts."
    public static let couldntChange = "Your Mac couldn't change this. Try again."
    public static let notOpened = "Not opened yet"
    public static let maybeAutomatic = "Opened (may be automatic)"
    public static let opensTitle = "Opens"

    /// The status line under a sent message: "Not opened yet", "Opened 3:42 PM",
    /// "Opened 3 times · last 5:10 PM", or "Opened (may be automatic)" when Apple Mail's own
    /// fetching is all there is.
    public static func status(_ r: MessageReceipt, clock: MailClock) -> String {
        let count = max(r.count, r.opens.count)
        guard count > 0 else { return notOpened }
        if r.onlyAutomatic { return maybeAutomatic }
        let last = r.last ?? r.opens.map(\.at).max() ?? r.first
        let first = r.first ?? r.opens.map(\.at).min() ?? last
        if count == 1 {
            return first.map { "Opened \(clock.listDate($0))" } ?? "Opened"
        }
        return last.map { "Opened \(count) times · last \(clock.listDate($0))" } ?? "Opened \(count) times"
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

    /// The opens, newest first.
    public static func opens(_ r: MessageReceipt) -> [MessageReceipt.Open] {
        r.opens.sorted { $0.at > $1.at }
    }
}

/// The Settings switch for the Mac's read receipts: reads the setting, changes it at once and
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
    /// A short sentence after a change that didn't take.
    public private(set) var problem: String?
    @ObservationIgnored private let source: any ReceiptSource

    public init(source: any ReceiptSource) {
        self.source = source
    }

    public func load() async {
        do {
            enabled = try await source.isEnabled()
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
        } catch ReceiptError.unsupported {
            enabled = was
            state = .unsupported
        } catch {
            enabled = was
            problem = ReceiptWords.couldntChange
        }
    }
}