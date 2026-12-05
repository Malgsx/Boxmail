import Foundation

/// The ask box over the demo mail: a request waits a moment, works a moment, then the demo
/// service carries it out (`DemoMailService.carryOut`) and answers.
public actor DemoAsker: MacAsker {
    private struct Asked {
        var text: String
        var context: AskContext?
        var at: ContinuousClock.Instant
        var answer: String?
    }

    private let service: DemoMailService
    private let waiting: Duration
    private let working: Duration
    private let clock = ContinuousClock()
    private var asked: [UUID: Asked] = [:]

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

    public func status(id: UUID) async throws -> AskStatus {
        guard var a = asked[id] else { throw AskError.expired }
        let elapsed = clock.now - a.at
        if let answer = a.answer { return AskStatus(state: .done, answer: answer) }
        if elapsed < waiting { return AskStatus(state: .waiting) }
        if elapsed < waiting + working { return AskStatus(state: .working) }
        let answer = await service.carryOut(a.text, context: a.context)
        a.answer = answer
        asked[id] = a
        return AskStatus(state: .done, answer: answer)
    }
}
