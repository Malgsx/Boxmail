import Foundation
import Observation

/// The Ask bar's one request at a time: sent to the Mac (with what's on screen), followed every
/// 0.4 s until it's done or failed (or six minutes pass). Every exchange goes into the history the
/// Ask window shows, kept on this iPhone (`AskHistoryStore`, the last 20).
///
/// The screen runs `follow()` in a task keyed on `followKey`, so following stops when the screen
/// goes away and picks up again when it's back.
@MainActor @Observable
public final class AskModel {
    public struct Request: Equatable, Sendable {
        public let id: UUID
        public let text: String
        public let started: ContinuousClock.Instant
    }

    public enum Phase: Equatable, Sendable {
        /// Nothing asked, or the last one dismissed.
        case idle
        /// Being handed to the Mac.
        case sending(Request)
        case waiting(Request)
        case working(Request)
        case answered(Request, String)
        case failed(Request, String)
    }

    /// How the latest exchange shows over the list.
    public enum Card: Equatable, Sendable {
        case hidden
        case expanded
        case minimized
    }

    public private(set) var phase: Phase = .idle
    public private(set) var card: Card = .hidden
    /// The answer (or failure) came while the card was minimized and the window closed.
    public private(set) var unseen = false
    /// The Ask window is open.
    public private(set) var showingThread = false
    /// Oldest first; the running request (if any) is the last, with no outcome yet.
    public private(set) var history: [AskExchange] = []
    /// What's typed in the bar under the list and not sent yet: kept while a conversation is open
    /// over the list (the bar goes away then), for this session.
    public var draft = ""

    @ObservationIgnored let asker: any MacAsker
    @ObservationIgnored private let store: AskHistoryStore
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let onFinished: @MainActor () async -> Void
    @ObservationIgnored private let makeID: () -> UUID
    /// What's on screen, asked for as each request goes (set by the mailbox).
    @ObservationIgnored public var context: @MainActor () -> AskContext? = { nil }
    /// Once the Mac has taken a request (the mailbox ends its selection: it went with it).
    @ObservationIgnored public var onAccepted: @MainActor () -> Void = {}
    /// What was on screen when the window opened: requests sent from the window go with it.
    @ObservationIgnored private(set) var threadContext: AskContext?

    /// - Parameters:
    ///   - history: where the exchanges are kept (in memory by default).
    ///   - interval: between looks at the request (0.4 s: someone is waiting).
    ///   - timeout: from sending, after which "Your Mac didn't answer" (six minutes).
    ///   - onFinished: once the request is done or failed (the list reloads: mail may have moved).
    public init(asker: any MacAsker, history: AskHistoryStore = .inMemory(), interval: Duration = .milliseconds(400),
                timeout: Duration = .seconds(360), now: @escaping () -> Date = { Date() },
                makeID: @escaping () -> UUID = { UUID() },
                onFinished: @escaping @MainActor () async -> Void = {}) {
        self.asker = asker
        self.store = history
        self.interval = interval
        self.timeout = timeout
        self.now = now
        self.makeID = makeID
        self.onFinished = onFinished
        restore()
    }

    /// The kept history; a request still open when the app last closed is followed again if it's
    /// young enough, else marked as not answered.
    private func restore() {
        history = store.load()
        var changed = false
        let limit = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        for i in history.indices where history[i].outcome == nil {
            let age = now().timeIntervalSince(history[i].asked)
            if i == history.indices.last, age >= 0, age < limit {
                let r = Request(id: history[i].id, text: history[i].request, started: clock.now.advanced(by: .seconds(-age)))
                phase = .waiting(r)
                card = .minimized
            } else {
                history[i].outcome = .failed(Words.askNoAnswer)
                history[i].finished = now()
                changed = true
            }
        }
        if changed { store.save(history) }
    }

    public var request: Request? {
        switch phase {
        case .idle: nil
        case .sending(let r), .waiting(let r), .working(let r), .answered(let r, _), .failed(let r, _): r
        }
    }

    /// A request is with the Mac: the bar takes nothing new.
    public var isRunning: Bool {
        switch phase {
        case .sending, .waiting, .working: true
        default: false
        }
    }

    /// Changes when there's a different request to follow (nil: nothing to follow).
    public var followKey: UUID? {
        switch phase {
        case .waiting(let r), .working(let r): r.id
        default: nil
        }
    }

    /// The card over the list is showing.
    public var showsCard: Bool { card == .expanded && phase != .idle }
    /// The minimized form is showing.
    public var showsMinimized: Bool { card == .minimized && phase != .idle }

    /// What the window shows in place of an answer that hasn't come: "Waiting for your Mac" or
    /// "Working"; nil once it has.
    public func pendingStatus(of exchange: AskExchange) -> String? {
        guard exchange.outcome == nil else { return nil }
        if case .working(let r) = phase, r.id == exchange.id { return Words.askWorking }
        return Words.askWaiting
    }

    /// What a send that didn't go hands back to the field (`takeReturned()`).
    public private(set) var returned: String?

    /// Hands the request to the Mac, with what's on screen (or, from the window, what was on
    /// screen when it opened). True when the field should clear: the request went, or it couldn't
    /// go and the card says why (the words come back through `takeReturned()`). False, with
    /// nothing done, for empty or overlong text or while a request is running.
    @discardableResult
    public func submit(_ text: String, fromThread: Bool = false) async -> Bool {
        guard !isRunning, let prepared = AskLimit.prepared(text) else { return false }
        let r = Request(id: makeID(), text: prepared, started: clock.now)
        let screen = fromThread ? threadContext : context()
        returned = nil
        phase = .sending(r)
        card = .expanded
        unseen = false
        record(AskExchange(id: r.id, request: prepared, asked: now()))
        do {
            try await asker.send(id: r.id, text: prepared, context: screen)
            guard phase == .sending(r) else { return true }
            phase = .waiting(r)
            onAccepted()
        } catch {
            guard phase == .sending(r) else { return true }
            // Not taken: the words go back in the field to try again.
            returned = text
            finish(r, .failed(r, Self.sentence(for: error, sending: true)))
        }
        return true
    }

    /// The text a failed send gave back, taken once.
    public func takeReturned() -> String? {
        defer { returned = nil }
        return returned
    }

    /// Looks at the request periodically until it ends, the time runs out, or the task is
    /// cancelled (the screen went away).
    public func follow() async {
        func notifyFinished() async {
            let done = onFinished
            let task = Task { @MainActor in await done() }
            await task.value
        }
        while let key = followKey, let r = request, r.id == key, !Task.isCancelled {
            if clock.now - r.started >= timeout {
                finish(r, .failed(r, Words.askNoAnswer))
                await notifyFinished()
                return
            }
            do {
                let status = try await asker.status(id: r.id)
                guard followKey == r.id else { return }
                switch status.state {
                case .waiting:
                    phase = .waiting(r)
                case .working:
                    phase = .working(r)
                case .done:
                    let said = status.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(r, .answered(r, said.flatMap { $0.isEmpty ? nil : $0 } ?? Words.askDoneQuietly))
                    await notifyFinished()
                    return
                case .failed:
                    let said = status.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(r, .failed(r, said.flatMap { $0.isEmpty ? nil : $0 } ?? Words.askFailed))
                    await notifyFinished()
                    return
                }
            } catch let error as AskError where error != .busy {
                // The Mac answered and the request is gone (or this iPhone isn't let in): over.
                guard followKey == r.id else { return }
                finish(r, .failed(r, Self.sentence(for: error, sending: false)))
                await notifyFinished()
                return
            } catch {
                // Cancelled, or a dropped connection: try again on the next poll (until timeout).
                if Task.isCancelled { return }
            }
            try? await clock.sleep(for: interval)
        }
    }

    private func finish(_ r: Request, _ next: Phase) {
        guard request?.id == r.id else { return }
        phase = next
        let outcome: AskExchange.Outcome? = switch next {
        case .answered(_, let said): .answered(said)
        case .failed(_, let said): .failed(said)
        default: nil
        }
        if let i = history.lastIndex(where: { $0.id == r.id }) {
            history[i].outcome = outcome
            history[i].finished = now()
            store.save(history)
        }
        if card != .expanded && !showingThread { unseen = true }
    }

    private func record(_ exchange: AskExchange) {
        history.append(exchange)
        history = AskHistoryStore.trimmed(history)
        store.save(history)
    }

    /// The words of a request the Mac is working on, or finished in the last few seconds (the
    /// answer first): what a move seen in the list meanwhile is matched against. Nil otherwise.
    public func moveHints(within seconds: TimeInterval = 8) -> [String]? {
        if isRunning, let r = request { return [r.text] }
        guard let last = history.last, let finished = last.finished, now().timeIntervalSince(finished) < seconds else { return nil }
        if case .answered(let said)? = last.outcome { return [said, last.request] }
        return [last.request]
    }

    // MARK: The card and the window

    /// The ×: puts the card away (the history stays). A request still running can't vanish, so
    /// it minimizes instead.
    public func dismiss() {
        returned = nil
        if isRunning {
            card = .minimized
        } else {
            card = .hidden
            phase = .idle
            unseen = false
        }
    }

    public func minimize() {
        guard phase != .idle else { return }
        card = .minimized
    }

    public func expand() {
        guard phase != .idle else { return }
        card = .expanded
        unseen = false
    }

    /// Opens the Ask window, keeping what's on screen under it for requests sent from it.
    public func openThread() {
        threadContext = context()
        showingThread = true
        unseen = false
    }

    public func closeThread() {
        showingThread = false
    }

    /// Forgets the history on this iPhone (a request still running stays, to be answered).
    public func clear() {
        let running = isRunning ? request?.id : nil
        history = history.filter { $0.id == running }
        if history.isEmpty { store.clear() } else { store.save(history) }
        if !isRunning {
            phase = .idle
            card = .hidden
            unseen = false
        }
    }

    static func sentence(for error: any Error, sending: Bool) -> String {
        switch error as? AskError {
        case .unsupported?: Words.askUnsupported
        case .busy?: Words.askBusy
        case .unauthorized?: Words.askUnauthorized
        case .expired?: Words.askExpired
        case .invalidText?: Words.askInvalid
        case .context?: Words.askUnreachable
        case .refused?: sending ? Words.askUnreachable : Words.askFailed
        case nil: Words.askUnreachable
        }
    }
}