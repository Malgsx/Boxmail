import Foundation
import Observation

/// The ask box's one request at a time: sent to the Mac, followed once a second until it's done
/// or failed (or six minutes pass), then the answer until dismissed.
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

    public private(set) var phase: Phase = .idle

    @ObservationIgnored let asker: any MacAsker
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private let onFinished: @MainActor () async -> Void
    @ObservationIgnored private let makeID: () -> UUID

    /// - Parameters:
    ///   - interval: between looks at the request (a second).
    ///   - timeout: from sending, after which "Your Mac didn't answer" (six minutes).
    ///   - onFinished: once the request is done or failed (the list reloads: mail may have moved).
    public init(asker: any MacAsker, interval: Duration = .seconds(1), timeout: Duration = .seconds(360),
                makeID: @escaping () -> UUID = { UUID() },
                onFinished: @escaping @MainActor () async -> Void = {}) {
        self.asker = asker
        self.interval = interval
        self.timeout = timeout
        self.makeID = makeID
        self.onFinished = onFinished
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

    /// What a send that didn't go hands back to the field (`takeReturned()`).
    public private(set) var returned: String?

    /// Hands the request to the Mac. True when the field should clear: the request went, or it
    /// couldn't go and the card says why (the words come back through `takeReturned()`). False,
    /// with nothing done, for empty or overlong text or while a request is running.
    @discardableResult
    public func submit(_ text: String) async -> Bool {
        guard !isRunning, let prepared = AskLimit.prepared(text) else { return false }
        let r = Request(id: makeID(), text: prepared, started: clock.now)
        returned = nil
        phase = .sending(r)
        do {
            try await asker.send(id: r.id, text: prepared)
            guard phase == .sending(r) else { return true }
            phase = .waiting(r)
        } catch {
            guard phase == .sending(r) else { return true }
            // Not taken: the words go back in the field to try again.
            returned = text
            phase = .failed(r, Self.sentence(for: error, sending: true))
        }
        return true
    }

    /// The text a failed send gave back, taken once.
    public func takeReturned() -> String? {
        defer { returned = nil }
        return returned
    }

    /// Looks at the request once a second until it ends, the time runs out, or the task is
    /// cancelled (the screen went away).
    public func follow() async {
        while let key = followKey, let r = request, r.id == key, !Task.isCancelled {
            if clock.now - r.started >= timeout {
                finish(r, .failed(r, Words.askNoAnswer))
                await onFinished()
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
                    await onFinished()
                    return
                case .failed:
                    let said = status.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(r, .failed(r, said.flatMap { $0.isEmpty ? nil : $0 } ?? Words.askFailed))
                    await onFinished()
                    return
                }
            } catch let error as AskError where error != .busy {
                // The Mac answered and the request is gone (or this iPhone isn't let in): over.
                guard followKey == r.id else { return }
                finish(r, .failed(r, Self.sentence(for: error, sending: false)))
                await onFinished()
                return
            } catch {
                // Cancelled, or a dropped connection: try again next second (until the timeout).
                if Task.isCancelled { return }
            }
            try? await clock.sleep(for: interval)
        }
    }

    private func finish(_ r: Request, _ next: Phase) {
        guard request?.id == r.id else { return }
        phase = next
    }

    /// Puts the card away and frees the bar. A request still running stays on the Mac (it may
    /// yet be carried out); this iPhone just stops following it.
    public func dismiss() {
        phase = .idle
        returned = nil
    }

    static func sentence(for error: any Error, sending: Bool) -> String {
        switch error as? AskError {
        case .unsupported?: Words.askUnsupported
        case .busy?: Words.askBusy
        case .unauthorized?: Words.askUnauthorized
        case .expired?: Words.askExpired
        case .invalidText?: Words.askInvalid
        case .refused?: sending ? Words.askUnreachable : Words.askFailed
        case nil: Words.askUnreachable
        }
    }
}