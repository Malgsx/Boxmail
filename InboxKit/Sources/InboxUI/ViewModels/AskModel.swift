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
    /// Feedback can be sent (paired with a Mac; the demo only when a UI test asks).
    public var feedbackEnabled = false
    /// The Feedback sheet, when it's open (from the button, or "Send as feedback" in the window).
    public var feedbackComposer: FeedbackComposer?

    /// Opens the Feedback sheet: with words to start from (an exchange's, or a failed send's), or
    /// with the draft kept from last time. `about`: the exchange the words quote.
    public func composeFeedback(_ text: String? = nil, about: UUID? = nil) {
        guard feedbackEnabled else { return }
        feedbackComposer = FeedbackComposer(text: text ?? feedbackDraft, about: about)
    }
    /// The app as feedback describes it.
    @ObservationIgnored public var app: @MainActor () -> AskAttachment.App = { .current }
    /// Feedback being followed until the Mac confirms it, by id.
    @ObservationIgnored private var feedbackFollows: [UUID: Task<Void, Never>] = [:]
    /// How long feedback is followed before it counts as not answered.
    @ObservationIgnored var feedbackTimeout: Duration = .seconds(120)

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
        let feedbackLimit = Double(feedbackTimeout.components.seconds)
        let lastAsk = history.lastIndex { $0.kind == .ask }
        for i in history.indices where history[i].outcome == nil {
            let age = now().timeIntervalSince(history[i].asked)
            if history[i].kind == .feedback {
                // Feedback has its own follow; too old to come now: not answered.
                if age >= 0, age < feedbackLimit {
                    followFeedback(history[i].id)
                } else {
                    history[i].outcome = .failed(Words.askNoAnswer)
                    history[i].finished = now()
                    changed = true
                }
                continue
            }
            if i == lastAsk, age >= 0, age < limit {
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

    /// The Mac receives one ask at a time. Keep the original screen and only answers
    /// already visible at submission: a queued "yes" cannot approve a future proposal.
    struct QueuedAsk: Identifiable, Equatable {
        let id: UUID
        let text: String
        let screen: AskContext?
        let knownAnswers: Set<UUID>
    }
    private(set) var queue: [QueuedAsk] = []

    func cancelQueued(_ id: UUID) {
        queue.removeAll { $0.id == id }
    }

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
        if exchange.kind == .feedback { return Words.feedbackSending }
        if case .working(let r) = phase, r.id == exchange.id { return Words.askWorking }
        return Words.askWaiting
    }

    /// What a send that didn't go hands back to the field (`takeReturned()`).
    public private(set) var returned: String?

    @discardableResult
    public func submit(_ text: String, fromThread: Bool = false) async -> Bool {
        guard let prepared = AskLimit.prepared(text) else { return false }
        let item = QueuedAsk(id: makeID(), text: prepared, screen: fromThread ? threadContext : context(),
                             knownAnswers: Set(history.filter { $0.outcome != nil }.map(\.id)))
        if isRunning || !queue.isEmpty {
            queue.append(item)
            if item.screen?.selected == true && item.screen == context() { onAccepted() }
        } else {
            await send(item, original: text)
        }
        return true
    }

    private func send(_ item: QueuedAsk, original: String? = nil) async {
        let r = Request(id: item.id, text: item.text, started: clock.now)
        let attachment = AskAttachment(kind: .ask, screen: item.screen, earlier: followUps(known: item.knownAnswers))
        returned = nil
        phase = .sending(r)
        card = .expanded
        unseen = false
        record(AskExchange(id: r.id, request: item.text, asked: now()))
        do {
            try await asker.send(id: r.id, text: item.text, attachment: attachment)
            guard phase == .sending(r) else { return }
            phase = .waiting(r)
            if original != nil && item.screen == context() { onAccepted() }
        } catch {
            guard phase == .sending(r) else { return }
            // Not taken: the words go back in the field to try again.
            returned = original
            finish(r, .failed(r, Self.sentence(for: error, sending: true)))
            stopQueue()
        }
    }

    /// If delivery is uncertain, never overlap work or silently replay a mail action.
    private func stopQueue() {
        for item in queue {
            record(AskExchange(id: item.id, request: item.text, asked: now(),
                               outcome: .failed("Not sent. Your Mac didn’t confirm the previous request."), finished: now()))
        }
        queue.removeAll()
    }

    /// The Ask window's finished requests from the last half hour, at most four, oldest first:
    /// what a follow-up ("yes", "do it", "undo that") is about.
    func followUps(known: Set<UUID>? = nil) -> [AskAttachment.Earlier] {
        let since = now().addingTimeInterval(-AskAttachment.followUpWindow)
        return Array(history.filter { $0.kind == .ask && $0.asked >= since && (known?.contains($0.id) ?? true) }.compactMap { $0.earlier() }
            .suffix(AskAttachment.maxEarlierForAsk))
    }

    // MARK: Feedback

    /// How it went, once the Mac has said (the mailbox shows a notice).
    public enum FeedbackOutcome: Equatable, Sendable {
        /// OpenCode has it: the Mac's line says what to do next.
        case sent(String)
        /// It didn't get there: why, and the id "Try again" brings the words back with.
        case failed(id: UUID, why: String)
    }

    /// Sends feedback about Box Mail to OpenCode on the Mac, where the owner reads its plan and
    /// approves the work. It goes beside a request the Mac is working on (it never waits for one,
    /// nor holds the bar), with, when `includeContext`, what's on screen and the asks of the last
    /// half hour (not `about`, the exchange the words already quote). It shows in the window only
    /// once the Mac has taken it. Returns nil when taken, else why not (the words stay where they
    /// were: the sheet keeps them).
    public func sendFeedback(_ text: String, includeContext: Bool, about: UUID? = nil) async -> String? {
        guard feedbackEnabled else { return Words.feedbackUnsupported }
        guard let prepared = AskLimit.prepared(text) else { return Words.askInvalid }
        let id = makeID()
        let since = now().addingTimeInterval(-AskAttachment.followUpWindow)
        let attachment = AskAttachment(
            kind: .feedback,
            screen: includeContext ? context() : nil,
            earlier: includeContext ? Array(history.filter { $0.kind == .ask && $0.id != about && $0.asked >= since }
                .compactMap { $0.earlier(failures: true) }.suffix(AskAttachment.maxEarlierForFeedback)) : [],
            app: app())
        do {
            try await asker.send(id: id, text: prepared, attachment: attachment)
        } catch {
            return Self.feedbackSentence(for: error)
        }
        record(AskExchange(id: id, request: prepared, asked: now(), kind: .feedback))
        feedbackWords[id] = prepared
        feedbackDraft = ""
        followFeedback(id)
        return nil
    }

    /// The feedback being written, kept when the sheet is cancelled (until sent or cleared).
    public var feedbackDraft = ""
    /// Sent feedback's words, for "Try again" if the Mac doesn't take it after all.
    @ObservationIgnored private var feedbackWords: [UUID: String] = [:]
    /// Told when sent feedback is confirmed or fails (the mailbox posts a notice).
    @ObservationIgnored public var onFeedbackOutcome: @MainActor (FeedbackOutcome) -> Void = { _ in }

    static func feedbackSentence(for error: any Error) -> String {
        if let e = error as? AskError, e == .unsupported { return Words.feedbackUnsupported }
        return sentence(for: error, sending: true)
    }

    /// "Try again" on a failure notice: the sheet with the words it had.
    public func retryFeedback(_ id: UUID) {
        guard let words = feedbackWords[id] else { return }
        composeFeedback(words)
    }

    /// Looks at the feedback until the Mac confirms it (or says why not), on its own: the window
    /// shows it as it comes, whatever the bar is doing.
    private func followFeedback(_ id: UUID) {
        guard feedbackFollows[id] == nil else { return }
        let started = clock.now
        feedbackFollows[id] = Task { [weak self] in
            while let self, !Task.isCancelled {
                if self.clock.now - started >= self.feedbackTimeout {
                    self.settleFeedback(id, .failed(Words.askNoAnswer))
                    return
                }
                do {
                    let status = try await self.asker.status(id: id)
                    let trimmed = status.answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let said: String? = trimmed.isEmpty ? nil : trimmed
                    switch status.state {
                    case .done:
                        self.settleFeedback(id, .answered(said ?? Words.feedbackSent))
                        return
                    case .failed:
                        self.settleFeedback(id, .failed(said ?? Words.askFailed))
                        return
                    case .waiting, .working:
                        break
                    }
                } catch let error as AskError where error != .busy {
                    self.settleFeedback(id, .failed(Self.sentence(for: error, sending: false)))
                    return
                } catch {
                    if Task.isCancelled { return }
                }
                try? await self.clock.sleep(for: self.interval)
            }
        }
    }

    private func settleFeedback(_ id: UUID, _ outcome: AskExchange.Outcome) {
        feedbackFollows[id] = nil
        guard let i = history.lastIndex(where: { $0.id == id }), history[i].outcome == nil else { return }
        history[i].outcome = outcome
        history[i].finished = now()
        store.save(history)
        switch outcome {
        case .answered(let line):
            feedbackWords[id] = nil
            onFeedbackOutcome(.sent(line))
        case .failed(let why):
            onFeedbackOutcome(.failed(id: id, why: why))
        }
    }

    /// Waits for the feedback being followed (tests).
    func feedbackSettled() async {
        while let task = feedbackFollows.values.first { await task.value }
    }

    /// The words "Send as feedback" starts with, for an exchange in the window.
    public static func feedbackDraft(for exchange: AskExchange) -> String {
        var words = "About this ask:\nI asked: \(exchange.request)"
        switch exchange.outcome {
        case .answered(let said)?: words += "\nIt answered: \(said)"
        case .failed(let said)?: words += "\nIt didn't happen: \(said)"
        case nil: break
        }
        return AskContext.clip(words + "\n\n", to: AskLimit.maxCharacters - 200)
    }

    /// The text a failed send gave back, taken once.
    public func takeReturned() -> String? {
        defer { returned = nil }
        return returned
    }

    /// Looks at the request periodically until it ends, the time runs out, or the task is
    /// cancelled (the screen went away).
    public func follow() async {
        func notifyFinished(confirmed: Bool = false) async {
            // Changing followKey cancels the view task. Finish the handoff independently.
            let task = Task { @MainActor in
                if !confirmed { stopQueue() }
                await onFinished()
                if confirmed && !isRunning && !queue.isEmpty {
                    await send(queue.removeFirst())
                }
            }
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
                    await notifyFinished(confirmed: true)
                    return
                case .failed:
                    let said = status.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(r, .failed(r, said.flatMap { $0.isEmpty ? nil : $0 } ?? Words.askFailed))
                    await notifyFinished(confirmed: true)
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
        guard let last = history.last(where: { $0.kind == .ask }), let finished = last.finished,
              now().timeIntervalSince(finished) < seconds else { return nil }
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
        history = history.filter { $0.id == running || ($0.kind == .feedback && $0.outcome == nil) }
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