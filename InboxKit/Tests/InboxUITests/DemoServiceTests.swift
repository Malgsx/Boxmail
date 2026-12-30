import Foundation
import Testing
@testable import InboxUI

@Suite struct DemoServiceTests {
    @Test func importantOpensAsTheMockupLists() async throws {
        let s = demo()
        let page = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 11)
        #expect(page.rows.map(\.senders) == ["Parcelpath", "Sasha Ellis", "Harbor Coffee Co.", "Marcus Bell", "Priya Raman",
                                             "Marcus, Tomás", "Ana, me", "Sasha, me", "Hana, me", "Tomás Ortega", "Lena Fischer"])
        #expect(page.rows.map(\.unread) == [false, false, true, true, true, true, true, true, false, false, false])
        #expect(page.rows.map(\.accountLetter) == ["P", "F", "P", "W", "W", "W", "P", "F", "W", "W", "P"])
        let hana = page.rows[8]
        #expect(hana.starred && hana.hasAttachment && hana.messageCount == 3)
        let clock = gbClock()
        #expect(clock.rowDate(page.rows[0].date) == "11:26")
        #expect(clock.rowDate(page.rows[9].date) == "18:12")
        #expect(page.tabs.map(\.title) == ["Important", "Other", "Receipts", "Travel"])
        #expect(page.tabs.map(\.unread) == [6, 12, 0, 0])
    }

    @Test func directoryCountsAsTheDrawer() async throws {
        let d = try await demo().directory()
        #expect(d.places.map(\.name) == ["All inboxes", "Starred", "Drafts", "Sent", "All mail", "Spam", "Trash"])
        #expect(d.places[0].count == 6)
        #expect(d.places[2].count == 1)
        #expect(d.accounts.map(\.name) == ["Work", "Personal", "Family"])
        #expect(d.accounts.map(\.readOnly) == [false, true, false])
        #expect(d.accounts[0].labels.map(\.name) == ["Clients", "Receipts", "Travel"])
    }

    @Test func pagingWalksTheWholeListOnce() async throws {
        let s = demo()
        var cursor: PageCursor?
        var seen: [ConversationID] = []
        repeat {
            let page = try await s.listPage(place: .allInboxes, tab: .important, after: cursor, limit: 10)
            seen += page.rows.map(\.id)
            cursor = page.next
        } while cursor != nil
        #expect(seen.count > 40)
        #expect(Set(seen).count == seen.count)
    }

    @Test func archiveAndUndo() async throws {
        let s = demo()
        let lunch = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Lunch?" }!
        let token = try await s.archive(lunch.id)
        let after = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50)
        #expect(!after.rows.contains { $0.id == lunch.id })
        #expect(after.tabs[0].unread == 5)
        try await s.undo(token)
        let back = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50)
        #expect(back.rows.contains { $0.id == lunch.id })
        #expect(back.tabs[0].unread == 6)
        await #expect(throws: MailError.self) { try await s.undo(token) }
    }

    @Test func trashAndUndo() async throws {
        let s = demo()
        let lunch = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Lunch?" }!
        let token = try await s.trash(lunch.id)
        #expect(try await s.listPage(place: .trash, tab: nil, after: nil, limit: 50).rows.contains { $0.id == lunch.id })
        try await s.undo(token)
        #expect(try await !s.listPage(place: .trash, tab: nil, after: nil, limit: 50).rows.contains { $0.id == lunch.id })
        #expect(try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.contains { $0.id == lunch.id })
    }

    @Test func readOnlyRefusesChanges() async throws {
        let s = demo()
        let harbor = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.senders == "Harbor Coffee Co." }!
        #expect(harbor.readOnly)
        await #expect(throws: MailError.self) { _ = try await s.archive(harbor.id) }
        await #expect(throws: MailError.self) { try await s.setRead([harbor.id], read: true) }
    }

    @Test func readAndStar() async throws {
        let s = demo()
        let lunch = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Lunch?" }!
        try await s.setRead([lunch.id], read: true)
        try await s.setStarred(lunch.id, starred: true)
        let row = try await s.listPage(place: .starred, tab: nil, after: nil, limit: 50).rows.first { $0.id == lunch.id }
        #expect(row?.unread == false)
        #expect(row?.starred == true)
        try await s.setRead([lunch.id], read: false)
        #expect(try await s.conversation(lunch.id).messages.last?.unread == true)
    }

    @Test func labelsAndTabs() async throws {
        let s = demo()
        let receipts = try await s.listPage(place: .allInboxes, tab: .label(DemoData.receipts), after: nil, limit: 50)
        #expect(receipts.rows.count == 4)
        let personal = try await s.listPage(place: .inbox(DemoData.personal), tab: .important, after: nil, limit: 50)
        #expect(personal.rows.allSatisfy { $0.accountID == DemoData.personal })
        #expect(personal.tabs.count == 2)
    }

    @Test func aBodyFetchedAheadArrives() async throws {
        let s = demo()
        let flaky = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Flaky sync test on CI" }!
        let first = try await s.conversation(flaky.id)
        #expect(first.messages.last?.body == .loading(expectedLines: 4))
        let arrived = await eventually {
            if case .text = (try? await s.conversation(flaky.id))?.messages.last?.body { return true }
            return false
        }
        #expect(arrived)
    }

    @Test func aFailedBodyLoadsOnTryAgain() async throws {
        let s = demo()
        let sat = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Saturday?" }!
        let c = try await s.conversation(sat.id)
        let failed = c.messages[2]
        guard case .failed = failed.body else { Issue.record("expected a failed body"); return }
        guard case .text = try await s.reloadBody(failed.id, in: sat.id) else { Issue.record("expected text"); return }
    }

    @Test func sendHoldsThenUndoReturnsTheDraft() async throws {
        let s = demo()
        let pip = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Pip's party on Saturday" }!
        var d = try await s.newDraft(.reply(pip.id))
        #expect(d.to == ["Sasha Ellis"])
        #expect(d.subject == "Re: Pip's party on Saturday")
        #expect(d.fromName == "Family")
        d.body = "Side gate, got it."
        let hold = try await s.send(d)
        #expect(hold.until == fixedNow.addingTimeInterval(SendHold.seconds))
        #expect(await s.isHeld(hold.id))
        let back = try await s.undoSend(hold.id)
        #expect(back.body == "Side gate, got it.")
        #expect(await !s.isHeld(hold.id))
        await #expect(throws: MailError.self) { _ = try await s.undoSend(hold.id) }
    }

    @Test func aSentReplyJoinsItsConversation() async throws {
        let s = demo()
        let pip = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Pip's party on Saturday" }!
        var d = try await s.newDraft(.reply(pip.id))
        d.body = "See you at 3:30."
        let hold = try await s.send(d)
        await s.deliver(hold.id)
        let c = try await s.conversation(pip.id)
        #expect(c.messages.count == 4)
        #expect(c.messages.last?.isMe == true)
        await #expect(throws: MailError.self) { _ = try await s.undoSend(hold.id) }
    }

    @Test func forwardStartsWithNoOne() async throws {
        let s = demo()
        let pip = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Pip's party on Saturday" }!
        let d = try await s.newDraft(.forward(pip.id))
        #expect(d.to.isEmpty)
        #expect(d.subject == "Fwd: Pip's party on Saturday")
        #expect(d.replyTo == nil)
    }

    @Test func draftsSaveAndDiscard() async throws {
        let s = demo()
        var d = try await s.newDraft(.new)
        d.to = ["ana@x.example"]
        d.body = "Hello"
        _ = try await s.saveDraft(d)
        #expect(try await s.directory().places[2].count == 2)
        let rows = try await s.listPage(place: .drafts, tab: nil, after: nil, limit: 10).rows
        #expect(rows.contains { $0.draftID == d.id })
        try await s.discardDraft(d.id)
        #expect(try await s.directory().places[2].count == 1)
    }

    @Test func search() async throws {
        let s = demo()
        let found = try await s.search("ramen", limit: 10)
        #expect(found.map(\.subject) == ["Lunch?"])
        #expect(try await s.search("   ", limit: 10).isEmpty)
    }

    @Test func changesAreAnnounced() async throws {
        let s = demo()
        let stream = await s.changes()
        let lunch = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows.first { $0.subject == "Lunch?" }!
        _ = try await s.archive(lunch.id)
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == .list)
    }

    @Test func scenarios() async throws {
        #expect(try await demo(.empty).listPage(place: .allInboxes, tab: .important, after: nil, limit: 10).rows.isEmpty)
        await #expect(throws: MailError.self) { _ = try await demo(.listFails).listPage(place: .allInboxes, tab: .important, after: nil, limit: 10) }
        #expect(await demo(.notPaired).connection().status == .notPaired)
        #expect(try await demo(.signInNeeded).directory().accounts[0].trouble?.kind == .signIn)
        // One account signed out: the others are still up to date. All of them: not syncing.
        if case .upToDate = await demo(.signInNeeded).connection().status {} else { Issue.record("signInNeeded should be up to date") }
        #expect(try await demo(.allSignInNeeded).directory().accounts.allSatisfy { $0.trouble?.kind == .signIn })
        #expect(await demo(.allSignInNeeded).connection().status == .notSyncing)
        let first = try await demo(.firstSync).directory()
        #expect(first.firstDownload)
    }
}
