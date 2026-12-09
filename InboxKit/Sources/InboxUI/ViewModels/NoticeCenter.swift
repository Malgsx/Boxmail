import Foundation
import Observation

/// The one notice on screen, driven by `NoticeQueue` and a timer that wakes at its next deadline.
@MainActor @Observable
public final class NoticeCenter {
    public private(set) var queue = NoticeQueue()
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Performs an undo the person asked for.
    @ObservationIgnored var perform: (@MainActor (NoticeUndo) async -> Void)?

    public init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    public var current: NoticeQueue.Shown? { queue.current }

    public func post(_ notice: Notice) {
        queue.post(notice, now: now())
        schedule()
    }

    /// Undo on the shown notice.
    public func undoCurrent() async {
        guard let undo = queue.undoCurrent(now: now()) else { return }
        schedule()
        await perform?(undo)
    }

    /// Z: the newest undo still good.
    public func undoLatest() async {
        guard let undo = queue.undoLatest(now: now()) else { return }
        schedule()
        await perform?(undo)
    }

    public func setSheet(open: Bool) {
        queue.setSheet(open: open, now: now())
        schedule()
    }

    /// Takes back a tagged notice whose state is over (`Notice.tag`).
    public func withdraw(tag: String) {
        queue.withdraw(tag: tag, now: now())
        schedule()
    }

    public func dismiss() {
        queue.dismiss(now: now())
        schedule()
    }

    /// Let time pass (the timer calls this; tests may too).
    public func tick() {
        queue.tick(now: now())
        schedule()
    }

    private func schedule() {
        ticker?.cancel()
        guard let next = queue.nextDeadline else { return }
        let wait = max(0.05, next.timeIntervalSince(now()))
        ticker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.tick()
        }
    }
}
