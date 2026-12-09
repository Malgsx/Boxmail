import Foundation

/// The ask box over the demo mail: a request waits a moment, works a moment, then the demo
/// service carries it out (`DemoMailService.carryOut`) and answers.
public actor DemoAsker: MacAsker {
    private struct Asked {
        var text: String
        var context: AskContext?
        var at: ContinuousClock.Instant
        var answer: String?
        var feedback = false
        var earlier: [AskAttachment.Earlier] = []
    }

    private let service: DemoMailService
    private let waiting: Duration
    private let working: Duration
    private let clock = ContinuousClock()
    private var asked: [UUID: Asked] = [:]
    /// UI tests: how many feedback sends fail before one goes, and how long each send takes.
    private var feedbackFailures = 0
    private var feedbackDelay: Duration = .zero

    public func configureFeedback(failures: Int, delay: Duration) {
        feedbackFailures = failures
        feedbackDelay = delay
    }

    /// - Parameters:
    ///   - waiting: how long a request shows as waiting for the Mac.
    ///   - working: then how long as working, before it's done.
    public init(service: DemoMailService, waiting: Duration = .seconds(4), working: Duration = .seconds(6)) {
        self.service = service
        self.waiting = waiting
        self.working = working
    }

    public func send(id: UUID, text: String, context: AskContext?) async throws {
        guard let text = AskLimit.prepared(text) else { throw AskError.invalidText }
        asked[id] = Asked(text: text, context: context, at: clock.now)
    }

    /// Feedback is confirmed at once, as the Mac's helper does once OpenCode has started.
    public func send(id: UUID, text: String, attachment: AskAttachment) async throws {
        guard let text = AskLimit.prepared(text) else { throw AskError.invalidText }
        if attachment.kind == .feedback {
            if feedbackDelay > .zero { try? await Task.sleep(for: feedbackDelay) }
            if feedbackFailures > 0 {
                feedbackFailures -= 1
                throw AskError.refused(503)
            }
        }
        asked[id] = Asked(text: text, context: attachment.screen, at: clock.now, feedback: attachment.kind == .feedback,
                          earlier: attachment.earlier)
    }

    public func status(id: UUID) async throws -> AskStatus {
        guard var a = asked[id] else { throw AskError.expired }
        if a.feedback {
            // As the Mac's helper titles it: the first 50 characters on one line, "…" if cut.
            let line = a.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let head = line.count > 50 ? String(line.prefix(50)) + "…" : line
            _ = head
            return AskStatus(state: .done, answer: "Sent to OpenCode on your Mac as a new “Box Mail feedback” session. To go ahead, open it, switch its agent to Build and reply “approved”.")
        }
        let elapsed = clock.now - a.at
        if let answer = a.answer { return AskStatus(state: .done, answer: answer) }
        if elapsed < waiting { return AskStatus(state: .waiting) }
        if elapsed < waiting + working { return AskStatus(state: .working) }
        let answer = await service.carryOut(a.text, context: a.context, earlier: a.earlier)
        a.answer = answer
        asked[id] = a
        return AskStatus(state: .done, answer: answer)
    }
}
