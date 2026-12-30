import Foundation

/// What a notice's Undo takes back.
public enum NoticeUndo: Sendable, Hashable {
    /// An archive or delete; lives in the history with no deadline.
    case action(UndoToken)
    /// All successful changes from one selection, undone together.
    case batch([UndoToken])
    /// A message in its hold; lives only until its hold ends.
    case send(OutgoingID)
    /// A discarded draft; lives only as long as its notice would.
    case discardedDraft(DraftID)
    /// A draft put away that couldn't be saved: Undo opens it again, as it was.
    case unsavedDraft(DraftID)
    /// Feedback that didn't reach OpenCode: "Try again" opens the sheet with its words.
    case retryFeedback(UUID)

    /// The notice's button.
    public var label: String {
        switch self {
        case .retryFeedback: Words.tryAgain
        default: Words.undo
        }
    }

    /// Undos that live only in their notice move into the history with a deadline.
    var livesOnlyInNotice: Bool {
        switch self {
        case .action, .batch: false
        case .send, .discardedDraft, .unsavedDraft, .retryFeedback: true
        }
    }
}

/// One notice: what happened, optionally which conversation, optionally Undo.
public struct Notice: Sendable, Hashable {
    public enum Origin: Sendable, Hashable {
        /// The person's own action: always takes the place.
        case own
        /// News, "changed elsewhere", a late refusal: never replaces a notice whose Undo is up.
        case external
        /// The server refused an action; replaces that action's notice at once.
        case refusal(of: NoticeUndo)
    }

    /// style.md: five seconds; a message's hold as long as `SendHold`; "changed elsewhere" ten; "Draft saved"
    /// three; the download's news eight.
    public enum Duration: Sendable, Hashable {
        case standard, hold, changedElsewhere, draftSaved, news
        public var seconds: TimeInterval {
            switch self {
            case .standard: 5
            case .hold: SendHold.seconds
            case .changedElsewhere: 10
            case .draftSaved: 3
            case .news: 8
            }
        }
    }

    public var text: String
    public var subject: String?
    public var undo: NoticeUndo?
    public var duration: Duration
    public var origin: Origin
    /// A notice about a state that can end ("the list couldn't be read"): one at a time with the
    /// same tag (a newer one takes its place), and taken back with `withdraw(tag:)` once the state
    /// is over, rather than shown late.
    public var tag: String?

    public init(_ text: String, subject: String? = nil, undo: NoticeUndo? = nil, duration: Duration = .standard, origin: Origin = .own,
                tag: String? = nil) {
        self.text = text
        self.subject = subject
        self.undo = undo
        self.duration = duration
        self.origin = origin
        self.tag = tag
    }

    /// What VoiceOver reads as it appears: "Marked done: Lunch?"
    public var spoken: String { subject.map { "\(text): \($0)" } ?? text }
}

/// style.md "Notices, one at a time", as a value with an explicit clock so it can be tested.
///
/// - One notice shows. The person's newest action always takes the place.
/// - Every undo goes into a history (newest last) that Z reaches; an undo that lives only in its
///   notice (a held send, a discarded draft) stays good there until its time was up.
/// - Anything the person didn't just cause never replaces a notice whose Undo is up, nor the
///   person's newest: it waits for that notice's time to end, then shows for its own. A refusal
///   of the very action whose notice is up takes its place at once.
/// - Under a sheet every notice waits for it to close. One waits at a time, the newest; as the
///   sheet closes it takes an empty place or one with no Undo. A waiting hold keeps its deadline.
public struct NoticeQueue: Sendable {
    public struct Shown: Sendable, Hashable, Identifiable {
        public var id: Int
        public var notice: Notice
        public var shownAt: Date
        public var endsAt: Date
        /// 1 → 0 over its time: the countdown bar beside Undo.
        public func remaining(at now: Date) -> Double {
            let total = endsAt.timeIntervalSince(shownAt)
            guard total > 0 else { return 0 }
            return min(1, max(0, endsAt.timeIntervalSince(now) / total))
        }
    }

    struct Waiting: Sendable, Hashable {
        var id: Int
        var notice: Notice
        /// A hold's own end: it never shows past it.
        var deadline: Date?
    }

    public struct HistoryEntry: Sendable, Hashable {
        public var undo: NoticeUndo
        public var text: String
        public var subject: String?
        /// Nil: good until taken.
        public var until: Date?
    }

    public private(set) var current: Shown?
    private(set) var waiting: Waiting?
    public private(set) var history: [HistoryEntry] = []
    public private(set) var sheetOpen = false
    private var nextID = 1

    public init() {}

    public var waitingNotice: Notice? { waiting?.notice }

    /// When something next changes on its own.
    public var nextDeadline: Date? {
        let dates = [current?.endsAt, waiting?.deadline].compactMap { $0 } + history.compactMap(\.until)
        return dates.min()
    }

    public mutating func post(_ notice: Notice, now: Date) {
        tick(now: now)
        if let tag = notice.tag {
            // The same state again: the notice already up (or waiting) says it, newest words.
            if let cur = current, cur.notice.tag == tag {
                current?.notice = notice
                return
            }
            if let w = waiting, w.notice.tag == tag {
                waiting?.notice = notice
                return
            }
        }
        let id = nextID
        nextID += 1
        if let undo = notice.undo {
            let until = undo.livesOnlyInNotice ? now.addingTimeInterval(notice.duration.seconds) : nil
            history.append(HistoryEntry(undo: undo, text: notice.text, subject: notice.subject, until: until))
        }
        let holdDeadline: Date? = notice.undo?.livesOnlyInNotice == true ? now.addingTimeInterval(notice.duration.seconds) : nil
        if sheetOpen {
            waiting = Waiting(id: id, notice: notice, deadline: holdDeadline)
            return
        }
        switch notice.origin {
        case .own:
            show(id: id, notice, now: now, endsAt: nil)
        case .refusal(let of):
            if current?.notice.undo == of {
                // The refused action can't be undone anymore: its history entry goes too.
                history.removeAll { $0.undo == of }
                show(id: id, notice, now: now, endsAt: nil)
            } else {
                history.removeAll { $0.undo == of }
                placeExternal(id: id, notice, now: now, deadline: holdDeadline)
            }
        case .external:
            placeExternal(id: id, notice, now: now, deadline: holdDeadline)
        }
    }

    private mutating func placeExternal(id: Int, _ notice: Notice, now: Date, deadline: Date?) {
        guard let cur = current else {
            show(id: id, notice, now: now, endsAt: nil)
            return
        }
        if cur.notice.undo != nil || cur.notice.origin == .own {
            waiting = Waiting(id: id, notice: notice, deadline: deadline)
        } else {
            show(id: id, notice, now: now, endsAt: nil)
        }
    }

    private mutating func show(id: Int, _ notice: Notice, now: Date, endsAt: Date?) {
        current = Shown(id: id, notice: notice, shownAt: now, endsAt: endsAt ?? now.addingTimeInterval(notice.duration.seconds))
    }

    /// Let time pass: the shown notice ends, a waiting one takes the empty place, spent undos go.
    public mutating func tick(now: Date) {
        if let cur = current, now >= cur.endsAt { current = nil }
        if let w = waiting, let d = w.deadline, now >= d { waiting = nil }
        history.removeAll { e in e.until.map { now >= $0 } ?? false }
        if current == nil, !sheetOpen, let w = waiting {
            waiting = nil
            show(id: w.id, w.notice, now: now, endsAt: w.deadline)
        }
    }

    public mutating func setSheet(open: Bool, now: Date) {
        sheetOpen = open
        guard !open else { return }
        tick(now: now)
        if let w = waiting, current?.notice.undo == nil {
            waiting = nil
            show(id: w.id, w.notice, now: now, endsAt: w.deadline)
        }
    }

    /// Undo pressed on the shown notice: its entry leaves the history and the notice goes.
    public mutating func undoCurrent(now: Date) -> NoticeUndo? {
        tick(now: now)
        guard let undo = current?.notice.undo else { return nil }
        history.removeAll { $0.undo == undo }
        current = nil
        tick(now: now)
        return undo
    }

    /// Z: the newest undo still good, newest first; the notice that carried it goes if it's up.
    public mutating func undoLatest(now: Date) -> NoticeUndo? {
        tick(now: now)
        guard let entry = history.popLast() else { return nil }
        if current?.notice.undo == entry.undo { current = nil }
        tick(now: now)
        return entry.undo
    }

    /// The state a tagged notice was about is over: it goes, shown or waiting.
    public mutating func withdraw(tag: String, now: Date) {
        if waiting?.notice.tag == tag { waiting = nil }
        if current?.notice.tag == tag { current = nil }
        tick(now: now)
    }

    /// Drop the shown notice now (the person dismissed it).
    public mutating func dismiss(now: Date) {
        current = nil
        tick(now: now)
    }
}
