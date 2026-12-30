import Foundation
import Testing
@testable import InboxUI

@Suite struct NoticeQueueTests {
    let t0 = fixedNow
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    let doneA = Notice("Marked done", subject: "Lunch?", undo: .action("a"))
    let doneB = Notice("Marked done", subject: "Saturday?", undo: .action("b"))
    let news = Notice("Older mail is in", duration: .news, origin: .external)

    @Test func durations() {
        #expect(Notice.Duration.standard.seconds == 5)
        #expect(Notice.Duration.hold.seconds == SendHold.seconds)
        #expect(Notice.Duration.changedElsewhere.seconds == 10)
        #expect(Notice.Duration.draftSaved.seconds == 3)
        #expect(Notice.Duration.news.seconds == 8)
    }

    @Test func aNoticeStaysItsTimeThenGoes() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.tick(now: at(4.9))
        #expect(q.current?.notice == doneA)
        #expect(abs((q.current?.remaining(at: at(2.5)) ?? 0) - 0.5) < 1e-9)
        q.tick(now: at(5))
        #expect(q.current == nil)
    }

    @Test func thePersonsNewestActionTakesThePlace() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(doneB, now: at(1))
        #expect(q.current?.notice == doneB)
        #expect(q.history.map(\.undo) == [.action("a"), .action("b")])
    }

    @Test func newsWaitsBehindAnUndoThenShowsForItsOwnTime() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(news, now: at(1))
        #expect(q.current?.notice == doneA)
        #expect(q.waitingNotice == news)
        q.tick(now: at(5))
        #expect(q.current?.notice == news)
        #expect(q.current?.endsAt == at(13))
    }

    @Test func newsNeverReplacesThePersonsNewestEvenWithoutUndo() {
        var q = NoticeQueue()
        q.post(Notice(Words.draftSaved, duration: .draftSaved), now: t0)
        q.post(news, now: at(1))
        #expect(q.current?.notice.text == Words.draftSaved)
        q.tick(now: at(3))
        #expect(q.current?.notice == news)
    }

    @Test func newsReplacesOtherNews() {
        var q = NoticeQueue()
        q.post(news, now: t0)
        let later = Notice("Changed elsewhere", duration: .changedElsewhere, origin: .external)
        q.post(later, now: at(1))
        #expect(q.current?.notice == later)
    }

    @Test func onlyTheNewestWaits() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(news, now: at(1))
        let second = Notice("Second news", origin: .external)
        q.post(second, now: at(2))
        #expect(q.waitingNotice == second)
    }

    @Test func aRefusalOfTheShownActionReplacesItAtOnce() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(Notice("Gmail didn't accept it.", origin: .refusal(of: .action("a"))), now: at(1))
        #expect(q.current?.notice.text == "Gmail didn't accept it.")
        #expect(q.history.isEmpty)
    }

    @Test func aRefusalOfAnEarlierActionWaits() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(doneB, now: at(1))
        q.post(Notice("Refused", origin: .refusal(of: .action("a"))), now: at(2))
        #expect(q.current?.notice == doneB)
        #expect(q.waitingNotice?.text == "Refused")
        #expect(q.history.map(\.undo) == [.action("b")])
    }

    @Test func underASheetEveryNoticeWaits() {
        var q = NoticeQueue()
        q.setSheet(open: true, now: t0)
        q.post(doneA, now: at(1))
        q.post(news, now: at(2))
        #expect(q.current == nil)
        #expect(q.waitingNotice == news)
        q.setSheet(open: false, now: at(3))
        #expect(q.current?.notice == news)
        // Its undo still reaches Z though it never showed.
        #expect(q.history.map(\.undo) == [.action("a")])
    }

    @Test func asASheetClosesTheWaitingOneTakesAPlaceWithNoUndoButNotOneWithUndo() {
        var q = NoticeQueue()
        q.post(Notice("Info", origin: .external), now: t0)
        q.setSheet(open: true, now: at(1))
        q.post(news, now: at(2))
        q.setSheet(open: false, now: at(3))
        #expect(q.current?.notice == news)

        var r = NoticeQueue()
        r.post(doneA, now: t0)
        r.setSheet(open: true, now: at(1))
        r.post(news, now: at(2))
        r.setSheet(open: false, now: at(3))
        #expect(r.current?.notice == doneA)
        r.tick(now: at(5))
        #expect(r.current?.notice == news)
    }

    @Test func aWaitingHoldKeepsItsDeadline() {
        var q = NoticeQueue()
        q.setSheet(open: true, now: t0)
        q.post(Notice(Words.sending, subject: "Re: Lunch?", undo: .send("o1"), duration: .hold), now: t0)
        q.setSheet(open: false, now: at(1))
        #expect(q.current?.endsAt == at(SendHold.seconds))

        var r = NoticeQueue()
        r.setSheet(open: true, now: t0)
        r.post(Notice(Words.sending, undo: .send("o1"), duration: .hold), now: t0)
        r.tick(now: at(SendHold.seconds + 1))
        r.setSheet(open: false, now: at(SendHold.seconds + 1))
        #expect(r.current == nil)
        #expect(r.history.isEmpty)
    }

    @Test func zReachesEarlierUndosNewestFirst() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(doneB, now: at(1))
        #expect(q.undoLatest(now: at(2)) == .action("b"))
        #expect(q.current == nil)
        #expect(q.undoLatest(now: at(3)) == .action("a"))
        #expect(q.undoLatest(now: at(4)) == nil)
    }

    @Test func aHoldsUndoMovesToHistoryGoodUntilItsTimeWasUp() {
        var q = NoticeQueue()
        q.post(Notice(Words.sending, undo: .send("o1"), duration: .hold), now: t0)
        q.post(doneA, now: at(1))
        #expect(q.history.count == 2)
        q.tick(now: at(SendHold.seconds))
        #expect(q.history.map(\.undo) == [.action("a")])
    }

    @Test func undoOnTheNoticeTakesItsEntryAndTheNotice() {
        var q = NoticeQueue()
        q.post(doneA, now: t0)
        q.post(news, now: at(1))
        #expect(q.undoCurrent(now: at(2)) == .action("a"))
        #expect(q.history.isEmpty)
        #expect(q.current?.notice == news)
    }

    @Test func nothingToUndoOnANoticeWithout() {
        var q = NoticeQueue()
        q.post(news, now: t0)
        #expect(q.undoCurrent(now: at(1)) == nil)
        #expect(q.current?.notice == news)
    }

    @Test func nextDeadlineIsTheSoonest() {
        var q = NoticeQueue()
        q.post(Notice(Words.sending, undo: .send("o"), duration: .hold), now: t0)
        q.post(doneA, now: at(1))
        #expect(q.nextDeadline == min(at(SendHold.seconds), at(6)))
    }

    @Test func spokenWords() {
        #expect(doneA.spoken == "Marked done: Lunch?")
        #expect(news.spoken == "Older mail is in")
    }
}
