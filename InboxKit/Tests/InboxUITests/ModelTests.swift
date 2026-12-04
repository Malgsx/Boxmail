import Foundation
import Testing
@testable import InboxUI

@MainActor
final class TestTime {
    var now = fixedNow
}

@MainActor
func model(_ scenario: DemoMailService.Scenario = .standard, time: TestTime = TestTime()) -> InboxModel {
    InboxModel(service: demo(scenario), pageSize: 10, clock: { gbClock(now: time.now) }, now: { time.now })
}

@MainActor
@Suite struct InboxModelTests {
    @Test func startLoadsTheFirstPage() async {
        let m = model()
        await m.start()
        #expect(m.listState == .loaded)
        #expect(m.rows.count == 10)
        #expect(m.nextCursor != nil)
        #expect(m.sections.map(\.title) == ["Today", "Yesterday"])
        #expect(m.displayTabs.map(\.title) == ["Important", "Other", "Receipts", "Travel"])
        #expect(m.displayTabs.map(\.count) == [6, 12, nil, nil])
        #expect(m.showsAccountLetters)
        #expect(m.macLine.name == "Mac Studio")
        #expect(m.macLine.state == "Up to date at 11:41")
        #expect(m.placeName == "All inboxes")
    }

    @Test func loadMoreAppendsTheNextPage() async {
        let m = model()
        await m.start()
        await m.loadMore()
        #expect(m.rows.count == 20)
        #expect(Set(m.rows.map(\.id)).count == 20)
    }

    @Test func selectionSurvivesPagingAndClearsWhenChangingTabs() async throws {
        let m = model()
        await m.start()
        let first = try #require(m.rows.first { !$0.readOnly })
        m.beginSelection(with: first)
        await m.loadMore()
        let second = try #require(m.rows.dropFirst(10).first { !$0.readOnly })
        m.toggleSelection(of: second)
        #expect(m.selection == [first.id, second.id])
        await m.select(tab: .other)
        #expect(m.selection == nil)
    }

    /// Move to a label: the row leaves the inbox, shows under the label, and Undo brings it back.
    @Test func moveFilesUnderALabelAndUndoReturnsIt() async throws {
        let m = model()
        await m.start()
        let lunch = try #require(m.rows.first { $0.subject == "Lunch?" })
        let target = try #require(m.moveTargets(for: lunch.accountID).first)
        await m.move(lunch.id, to: target, subject: lunch.subject)
        #expect(!m.rows.contains { $0.id == lunch.id })
        #expect(m.notices.current?.notice.text == "Moved to \(target.name)")
        let filed = try await m.service.listPage(place: .label(lunch.accountID, target.id), tab: nil, after: nil, limit: 50)
        #expect(filed.rows.contains { $0.id == lunch.id })
        await m.notices.undoCurrent()
        #expect(m.rows.contains { $0.id == lunch.id })
    }

    /// A selection of one account's mail can be moved together, with one Undo; across accounts
    /// no folder is offered.
    @Test func bulkMoveAndUndo() async throws {
        let m = model()
        await m.start()
        let work = m.rows.filter { $0.accountID == DemoData.work && !$0.readOnly }
        let (a, b) = (try #require(work.first), try #require(work.dropFirst().first))
        m.beginSelection(with: a)
        m.toggleSelection(of: b)
        let target = try #require(m.selectionMoveTargets.first)
        await m.applySelection(.move(target))
        #expect(m.selection == nil)
        #expect(!m.rows.contains { $0.id == a.id || $0.id == b.id })
        await m.notices.undoCurrent()
        #expect(m.rows.contains { $0.id == a.id } && m.rows.contains { $0.id == b.id })
        let other = try #require(m.rows.first { $0.accountID != DemoData.work && !$0.readOnly })
        m.beginSelection(with: a)
        m.toggleSelection(of: other)
        #expect(m.selectionMoveTargets.isEmpty)
    }

    @Test func bulkDeleteAndUndoRefreshSearchResults() async throws {
        let m = model()
        await m.start()
        m.openSearch()
        m.searchQuery = "Lunch?"
        m.searchChanged(debounce: .zero)
        await m.searchSettled()
        let lunch = try #require(m.searchResults?.first { $0.subject == "Lunch?" })
        m.beginSelection(with: lunch)
        await m.applySelection(.delete)
        #expect(m.selection == nil)
        #expect(m.searchResults?.contains { $0.id == lunch.id } == false)
        await m.notices.undoCurrent()
        #expect(m.searchResults?.contains { $0.id == lunch.id } == true)
    }

    @Test func archiveRemovesTheRowAndOffersUndo() async {
        let m = model()
        await m.start()
        let lunch = m.rows.first { $0.subject == "Lunch?" }!
        await m.archive(lunch.id, subject: lunch.subject)
        #expect(!m.rows.contains { $0.id == lunch.id })
        #expect(m.notices.current?.notice.text == "Marked done")
        #expect(m.notices.current?.notice.subject == "Lunch?")
        guard case .action = m.notices.current?.notice.undo else { Issue.record("no undo"); return }
        await m.notices.undoCurrent()
        #expect(m.rows.contains { $0.id == lunch.id })
        #expect(m.notices.current == nil)
    }

    @Test func zUndoesTheLatest() async {
        let m = model()
        await m.start()
        let lunch = m.rows.first { $0.subject == "Lunch?" }!
        await m.trash(lunch.id, subject: lunch.subject)
        #expect(m.notices.current?.notice.text == "Deleted")
        await m.notices.undoLatest()
        #expect(m.rows.contains { $0.id == lunch.id })
    }

    /// A read-only account's row offers the same actions, but using one changes nothing, leaves
    /// the row, and says why in one notice with nothing to undo.
    @Test func readOnlyRowsRefuseWithOneNotice() async {
        let m = model()
        await m.start()
        let harbor = m.rows.first { $0.senders == "Harbor Coffee Co." }!
        #expect(harbor.readOnly)
        #expect(harbor.unread)
        await m.archive(harbor.id, subject: harbor.subject)
        #expect(m.rows.contains { $0.id == harbor.id })
        #expect(m.notices.current?.notice.text == Words.readOnlyLine)
        #expect(m.notices.current?.notice.undo == nil)
        await m.trash(harbor.id, subject: harbor.subject)
        #expect(m.rows.contains { $0.id == harbor.id })
        await m.setRead(harbor.id, read: true)
        #expect(m.rows.first { $0.id == harbor.id }?.unread == true)
        await m.setStarred(harbor.id, starred: true)
        #expect(m.rows.first { $0.id == harbor.id }?.starred == false)
        #expect(m.notices.current?.notice.text == Words.readOnlyLine)
        #expect(m.notices.current?.notice.undo == nil)
        // Opening it is allowed: it just isn't marked read, and says nothing.
        m.notices.tick()
        m.notices.dismiss()
        await m.open(harbor)
        #expect(m.rows.first { $0.id == harbor.id }?.unread == true)
        #expect(m.notices.current == nil)
    }

    /// Reply is offered only where the account can send.
    @Test func sendingFollowsTheAccountsReadOnlyState() async {
        let m = model()
        await m.start()
        #expect(m.canSend(from: DemoData.work))
        #expect(!m.canSend(from: DemoData.personal))
    }

    /// The demo's made-up accounts: New message writes from Work without asking.
    @Test func oneSenderOrTheDemoWritesWithoutAsking() async {
        let m = model()
        await m.start()
        #expect(m.senders.isEmpty)
        await m.newMessage()
        #expect(!m.choosingSender)
        #expect(m.compose?.draft.accountID == DemoData.work)
    }

    /// Two of the person's accounts can send: New message asks which, and the draft is that one's.
    @Test func twoSendersAskWhichBeforeWriting() async {
        let m = model(.twoSenders)
        await m.start()
        #expect(m.senders.map(\.id) == [DemoData.work, DemoData.family])
        await m.newMessage()
        #expect(m.choosingSender)
        #expect(m.compose == nil)
        await m.newMessage(from: DemoData.family)
        #expect(!m.choosingSender)
        let compose = m.compose!
        #expect(compose.draft.accountID == DemoData.family)
        #expect(compose.draft.fromAddress == "jordan@cloudbox.example")
        compose.toText = "ana@x.example"
        compose.body = "Hi"
        await compose.saveNow()
        let drafts = try? await m.service.listPage(place: .drafts, tab: nil, after: nil, limit: 10)
        #expect(drafts?.rows.first { $0.draftID == compose.draft.id }?.accountID == DemoData.family)
    }

    /// A default sender set in Settings: New message starts from it without asking; one that
    /// can't send (or is gone) is ignored and the person is asked.
    @Test func defaultSenderWritesWithoutAsking() async {
        let m = InboxModel(service: demo(.twoSenders), pageSize: 10, clock: { gbClock(now: fixedNow) }, now: { fixedNow },
                           preferredSender: { DemoData.family })
        await m.start()
        await m.newMessage()
        #expect(!m.choosingSender)
        #expect(m.compose?.draft.accountID == DemoData.family)
        let gone = InboxModel(service: demo(.twoSenders), pageSize: 10, clock: { gbClock(now: fixedNow) }, now: { fixedNow },
                              preferredSender: { AccountID("gone") })
        await gone.start()
        await gone.newMessage()
        #expect(gone.choosingSender)
        #expect(gone.compose == nil)
    }

    /// An account's signature starts its new messages and replies, follows a change of sender,
    /// and alone doesn't make a draft worth keeping.
    @Test func signatureStartsDraftsAndFollowsTheSender() async throws {
        let sigs = [DemoData.work: "Jordan\nWork", DemoData.family: "J."]
        let m = InboxModel(service: demo(.twoSenders), pageSize: 10, clock: { gbClock(now: fixedNow) }, now: { fixedNow },
                           preferredSender: { DemoData.work }, signature: { sigs[$0] ?? "" })
        await m.start()
        await m.newMessage()
        let compose = try #require(m.compose)
        #expect(compose.draft.body == "\n\nJordan\nWork")
        compose.body = "Hello there\n\nJordan\nWork"
        await m.changeSender(of: compose, to: DemoData.family)
        #expect(compose.draft.accountID == DemoData.family)
        #expect(compose.draft.body == "Hello there\n\nJ.")
        await m.discard(compose)
        await m.newMessage()
        await m.putAway(try #require(m.compose))
        #expect(m.notices.current?.notice.text != Words.draftSaved)
        let lunch = try #require(m.rows.first { $0.subject == "Lunch?" })
        await m.reply(to: lunch.id)
        #expect(m.compose?.draft.body == "\n\nJordan\nWork")
        #expect(Signature.starting("", signature: "") == "")
    }

    /// The address fields keep what was typed (a trailing comma or space isn't taken back), and
    /// Cc and Bcc are saved with the draft.
    @Test func addressFieldsKeepWhatWasTypedAndCopiesAreSaved() async throws {
        let m = model()
        await m.start()
        await m.newMessage()
        let compose = try #require(m.compose)
        #expect(!compose.showsCopies)
        compose.toText = "ana@x.example, "
        #expect(compose.toText == "ana@x.example, ")
        // A key typed leaves the draft alone until the typing pauses; Send follows at once.
        #expect(compose.draft.to.isEmpty)
        #expect(compose.canSend)
        compose.ccText = "sasha@y.example; lee@z.example"
        compose.bccText = "me@x.example"
        compose.commitTyped()
        #expect(compose.draft.to == ["ana@x.example"])
        #expect(compose.draft.cc == ["sasha@y.example", "lee@z.example"])
        await compose.saveNow()
        let saved = try await m.service.draft(compose.draft.id)
        #expect(saved.cc == ["sasha@y.example", "lee@z.example"])
        #expect(saved.bcc == ["me@x.example"])
        await m.putAway(compose)
        await m.openDraft(saved.id)
        #expect(m.compose?.showsCopies == true)
        #expect(m.compose?.ccText == "sasha@y.example, lee@z.example")
    }

    /// A reply typed in the thread goes without the composer: to the sender, with the signature,
    /// held with Undo; Undo brings it back as a draft in the composer.
    @Test func quickReplySendsFromTheThread() async throws {
        let m = InboxModel(service: demo(), pageSize: 10, clock: { gbClock(now: fixedNow) }, now: { fixedNow },
                           signature: { _ in "Jordan" })
        await m.start()
        let lunch = try #require(m.rows.first { $0.subject == "Lunch?" })
        await m.open(lunch)
        #expect(await m.quickReply(to: lunch.id, text: "   ") == false)
        #expect(await m.quickReply(to: lunch.id, text: " Thai works. "))
        #expect(m.compose == nil)
        #expect(m.notices.current?.notice.text == Words.sending)
        guard case .send = m.notices.current?.notice.undo else { Issue.record("no undo"); return }
        await m.notices.undoCurrent()
        let back = try #require(m.compose)
        #expect(back.draft.body == "Thai works.\n\nJordan")
        #expect(back.draft.replyTo == lunch.id)
        #expect(!back.draft.to.isEmpty)
    }

    /// Reply follows the account's sending, not whether its mail may be changed.
    @Test func replyFollowsSendingNotWriting() async {
        let m = model()
        await m.start()
        #expect(!m.canSend(from: DemoData.personal))
        let svc = DemoMailService(options: .instant())
        do {
            _ = try await svc.newDraft(.newFrom(DemoData.personal))
            Issue.record("Personal can't send")
        } catch let e as MailError {
            #expect(e.message == Words.cantSendFrom("Personal"))
        } catch {
            Issue.record("unexpected \(error)")
        }
        let readOnlySender = Account(id: AccountID("nm"), name: "Nightmail", address: "me@nightmail.example", kind: .imap,
                                     readOnly: true, canSend: true)
        #expect(readOnlySender.readOnly && readOnlySender.canSend)
    }

    /// Delete (to Trash) takes the row and Undo brings it back.
    @Test func deleteLeavesTheRowAndUndoBringsItBack() async {
        let m = model()
        await m.start()
        let lunch = m.rows.first { $0.subject == "Lunch?" }!
        await m.trash(lunch.id, subject: lunch.subject)
        #expect(!m.rows.contains { $0.id == lunch.id })
        #expect(m.notices.current?.notice.text == Words.deleted)
        #expect(m.notices.current?.notice.subject == "Lunch?")
        guard case .action = m.notices.current?.notice.undo else { Issue.record("no undo"); return }
        await m.notices.undoCurrent()
        #expect(m.rows.first { $0.id == lunch.id }?.subject == "Lunch?")
        #expect(m.notices.current == nil)
    }

    @Test func openingAnUnreadConversationReadsIt() async {
        let m = model()
        await m.start()
        let pip = m.rows.first { $0.subject == "Pip's party on Saturday" }!
        await m.open(pip)
        #expect(m.conversation?.conversation?.subject == "Pip's party on Saturday")
        #expect(m.rows.first { $0.id == pip.id }?.unread == false)
        #expect(m.conversation?.firstNewIndex == 2)
        m.closeConversation()
        #expect(m.conversation == nil)
    }

    @Test func newStaysWhileTheConversationIsRead() async {
        let m = model()
        await m.start()
        let pip = m.rows.first { $0.subject == "Pip's party on Saturday" }!
        await m.open(pip)
        let conv = m.conversation!
        // The read lands and the conversation is asked for again.
        await conv.load()
        #expect(conv.conversation!.messages.allSatisfy { !$0.unread })
        #expect(conv.firstNewIndex == 2)
        #expect(conv.openMessages == [conv.conversation!.messages[2].id])
    }

    @Test func markDoneFromTheConversationClosesIt() async {
        let m = model()
        await m.start()
        let lunch = m.rows.first { $0.subject == "Lunch?" }!
        await m.open(lunch)
        await m.conversation?.markDone()
        #expect(m.conversation == nil)
        #expect(!m.rows.contains { $0.id == lunch.id })
        #expect(m.notices.current?.notice.subject == "Lunch?")
    }

    @Test func starOptimisticallyAndBack() async {
        let m = model()
        await m.start()
        let lunch = m.rows.first { $0.subject == "Lunch?" }!
        await m.setStarred(lunch.id, starred: true)
        #expect(m.rows.first { $0.id == lunch.id }?.starred == true)
    }

    @Test func tabsAndPlaces() async {
        let m = model()
        await m.start()
        await m.select(tab: .other)
        #expect(m.tab == .other)
        #expect(m.rows.allSatisfy { !$0.subject.isEmpty })
        #expect(m.rows.first?.senders == "Northwind Weekly")
        await m.select(place: .starred)
        #expect(m.tab == nil)
        #expect(m.placeName == "Starred")
        #expect(m.rows.map(\.subject) == ["New empty states for the notebook view"])
        await m.select(place: .inbox(DemoData.work))
        #expect(!m.showsAccountLetters)
        #expect(m.placeName == "Work")
    }

    @Test func emptyAndFirstSyncAndFailedLines() async {
        let empty = model(.empty)
        await empty.start()
        #expect(empty.rows.isEmpty)
        #expect(empty.emptyLine == "Nothing in Important.")
        let first = model(.firstSync)
        await first.start()
        #expect(first.emptyLine == "Syncing Work…")
        #expect(first.displayTabs.allSatisfy { $0.count == nil })
        let failing = model(.listFails)
        await failing.start()
        #expect(failing.listState == .failed("Mac Studio didn't answer."))
    }

    @Test func offlineAndTroubleLines() async {
        let off = model(.offline)
        await off.start()
        #expect(off.bandLine == Words.offlineLine)
        #expect(off.troubleLines.isEmpty)
        #expect(off.macLine.state == "Offline since 11:16")
        let signIn = model(.signInNeeded)
        await signIn.start()
        #expect(signIn.troubleLines.map(\.text) == ["Needs to be signed in again"])
        #expect(signIn.troubleLines.first?.needsPerson == true)
    }

    @Test func replySendHoldUndo() async {
        let m = model()
        await m.start()
        let pip = m.rows.first { $0.subject == "Pip's party on Saturday" }!
        await m.reply(to: pip.id)
        let compose = m.compose!
        #expect(m.notices.queue.sheetOpen)
        compose.body = "Side gate, got it."
        #expect(compose.canSend)
        await compose.send()
        #expect(m.compose == nil)
        #expect(m.notices.current?.notice.text == Words.sending)
        #expect(m.notices.current?.notice.duration == .hold)
        await m.notices.undoCurrent()
        #expect(m.compose?.draft.body == "Side gate, got it.")
    }

    @Test func puttingAwayKeepsTheDraft() async {
        let m = model()
        await m.start()
        await m.newMessage()
        let compose = m.compose!
        compose.toText = "ana@x.example, sasha@y.example"
        compose.commitTyped()
        #expect(compose.draft.to == ["ana@x.example", "sasha@y.example"])
        compose.body = "Hi"
        await compose.saveNow()
        #expect(compose.statusLine == Words.draftSaved)
        await compose.putAway()
        #expect(m.compose == nil)
        #expect(m.notices.current?.notice.text == Words.draftSaved)
        #expect(m.notices.current?.notice.duration == .draftSaved)
    }

    @Test func anEmptyDraftGoesQuietly() async {
        let m = model()
        await m.start()
        await m.newMessage()
        await m.compose!.putAway()
        #expect(m.compose == nil)
        #expect(m.notices.current == nil)
    }

    @Test func discardHasUndo() async {
        let m = model()
        await m.start()
        await m.newMessage()
        let compose = m.compose!
        compose.toText = "ana@x.example"
        compose.body = "Hi"
        await compose.discard()
        #expect(m.notices.current?.notice.undo == .discardedDraft(compose.draft.id))
        await m.notices.undoCurrent()
        let drafts = try? await m.service.listPage(place: .drafts, tab: nil, after: nil, limit: 10)
        #expect(drafts?.rows.contains { $0.draftID == compose.draft.id } == true)
    }

    @Test func noticeTimesOut() async {
        let time = TestTime()
        let m = model(time: time)
        await m.start()
        let lunch = m.rows.first { $0.subject == "Lunch?" }!
        await m.archive(lunch.id, subject: lunch.subject)
        time.now = fixedNow.addingTimeInterval(5)
        m.notices.tick()
        #expect(m.notices.current == nil)
    }

    @Test func search() async {
        let m = model()
        await m.start()
        m.openSearch()
        m.searchQuery = "ramen"
        m.searchChanged(debounce: .zero)
        await m.searchSettled()
        #expect(m.searchResults?.map(\.subject) == ["Lunch?"])
        m.searchQuery = "zzzz"
        m.searchChanged(debounce: .zero)
        await m.searchSettled()
        #expect(m.searchResults?.isEmpty == true)
        m.closeSearch()
        #expect(!m.searching && m.searchResults == nil)
    }

    @Test func retryLoadsAFailedBody() async {
        let m = model()
        await m.start()
        let sat = m.rows.first { $0.subject == "Saturday?" }!
        await m.open(sat)
        let conv = m.conversation!
        let failed = conv.conversation!.messages[2]
        conv.toggle(failed.id)
        #expect(conv.openMessages.contains(failed.id))
        await conv.retry(failed.id)
        guard case .text = conv.conversation!.messages[2].body else { Issue.record("expected text"); return }
    }

    @Test func openingADraftRowOpensTheComposer() async {
        let m = model()
        await m.start()
        await m.select(place: .drafts)
        let row = m.rows.first!
        #expect(row.senders == "To Ana")
        await m.open(row)
        #expect(m.compose?.draft.subject == "Re: Saturday?")
        #expect(m.compose?.statusLine == Words.draftSaved)
    }
}
