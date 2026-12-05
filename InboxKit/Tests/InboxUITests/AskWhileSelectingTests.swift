import Foundation
import Testing
@testable import InboxUI

/// The Ask field under the selection's actions: a request goes with the selected rows, and
/// selecting ends once the Mac has it.
@MainActor
@Suite struct AskWhileSelectingTests {
    private func setUp(_ asker: ScriptedAsker) async -> (InboxModel, AskModel) {
        let inbox = InboxModel(service: demo(.ask), pageSize: 40, clock: { gbClock() }, now: { fixedNow })
        await inbox.start()
        let ask = InboxRootView.askModel(asker, history: .inMemory(), for: inbox)!
        return (inbox, ask)
    }

    private func select(_ inbox: InboxModel, _ n: Int) -> [ListRow] {
        let picks = Array(inbox.rows.filter { inbox.canSelect($0) }.prefix(n))
        inbox.beginSelection(with: picks[0])
        for p in picks.dropFirst() { inbox.toggleSelection(of: p) }
        return picks
    }

    @Test func aRequestGoesWithTheSelectionAndSelectingEnds() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let (inbox, ask) = await setUp(asker)
        let picks = select(inbox, 3)
        #expect(await ask.submit("Move these to Technology"))
        let context = try #require(await asker.contexts.first ?? nil)
        #expect(context.selected)
        #expect(Set(context.items.map(\.conversation)) == Set(picks.map(\.id)))
        #expect(inbox.selection == nil, "selecting didn't end once the Mac had the request")
        #expect(ask.showsCard)
    }

    @Test func aSendThatFailsKeepsTheSelection() async throws {
        let asker = ScriptedAsker(sendError: AskError.busy, statuses: [.success(.init(state: .working))])
        let (inbox, ask) = await setUp(asker)
        let picks = select(inbox, 2)
        #expect(await ask.submit("Move these"))
        #expect(inbox.selection == Set(picks.map(\.id)), "a failed send ended the selection")
        #expect(ask.takeReturned() == "Move these", "the words didn't come back to try again")
    }

    @Test func outsideSelectingNothingChanges() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let (inbox, ask) = await setUp(asker)
        for row in inbox.rows.prefix(4) { inbox.rowAppeared(row.id) }
        #expect(await ask.submit("Move the emails on this screen"))
        let context = try #require(await asker.contexts.first ?? nil)
        #expect(!context.selected && context.items.count == 4)
        #expect(inbox.selection == nil)
    }
}