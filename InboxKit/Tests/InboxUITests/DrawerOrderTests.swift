import Foundation
import Testing
@testable import InboxUI

@MainActor
@Suite struct DrawerOrderTests {
    private func store() -> DrawerOrder {
        let name = "drawer-order-\(UUID().uuidString.lowercased())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return DrawerOrder(defaults: defaults)
    }

    private func label(_ id: String, depth: Int = 0) -> MailLabel {
        MailLabel(id: LabelID(id), name: id, depth: depth)
    }

    @Test func theSavedOrderThenNewOnesAtTheEndAndGoneOnesIgnored() {
        let out = DrawerOrder.apply(["a", "b", "c", "new"], saved: ["c", "gone", "a", "b"], id: { $0 })
        #expect(out == ["c", "a", "b", "new"])
        #expect(DrawerOrder.apply(["x", "y"], saved: [], id: { $0 }) == ["x", "y"])
    }

    @Test func movingPlacesKeepsAndSavesTheOrder() {
        let order = store()
        let places = [PlaceEntry(place: .allInboxes, name: "All inboxes"), PlaceEntry(place: .starred, name: "Starred"),
                      PlaceEntry(place: .trash, name: "Trash")]
        order.move("trash", to: "allInboxes", in: .places, current: places.map(\.place.orderID))
        #expect(order.places(places).map(\.name) == ["Trash", "All inboxes", "Starred"])
        // A new store over the same defaults (a relaunch) sees it.
        #expect(DrawerOrder(defaults: order.defaults).places(places).map(\.name) == ["Trash", "All inboxes", "Starred"])
        // Downward too.
        order.move("trash", to: "starred", in: .places, current: order.places(places).map(\.place.orderID))
        #expect(order.places(places).map(\.name) == ["All inboxes", "Starred", "Trash"])
    }

    @Test func eachAccountsFoldersHaveTheirOwnOrder() {
        let order = store()
        let work = [label("w1"), label("w2"), label("w3")]
        let home = [label("h1"), label("h2")]
        order.moveLabel(LabelID("w3"), to: LabelID("w1"), labels: work, of: AccountID("work"))
        #expect(order.labels(work, of: AccountID("work")).map(\.id.rawValue) == ["w3", "w1", "w2"])
        #expect(order.labels(home, of: AccountID("home")).map(\.id.rawValue) == ["h1", "h2"])
        // A folder made later goes at the end; one that's gone is skipped.
        let later = [label("w1"), label("w3"), label("w4")]
        #expect(order.labels(later, of: AccountID("work")).map(\.id.rawValue) == ["w3", "w1", "w4"])
    }

    @Test func aFolderMovesWithItsOwnFoldersAndOnlyAmongItsSiblings() {
        let order = store()
        let labels = [label("a"), label("a/1", depth: 1), label("a/2", depth: 1), label("b"), label("b/1", depth: 1)]
        order.moveLabel(LabelID("b"), to: LabelID("a"), labels: labels, of: AccountID("w"))
        let moved = order.labels(labels, of: AccountID("w"))
        #expect(moved.map(\.id.rawValue) == ["b", "b/1", "a", "a/1", "a/2"])
        order.moveLabel(LabelID("a/2"), to: LabelID("a/1"), labels: moved, of: AccountID("w"))
        #expect(order.labels(labels, of: AccountID("w")).map(\.id.rawValue) == ["b", "b/1", "a", "a/2", "a/1"])
        // Across parents: nothing happens.
        let before = order.saved(.folders(AccountID("w")))
        order.moveLabel(LabelID("b/1"), to: LabelID("a/1"), labels: order.labels(labels, of: AccountID("w")), of: AccountID("w"))
        #expect(order.saved(.folders(AccountID("w"))) == before)
        let parents = DrawerOrder.parents(labels)
        #expect(parents[LabelID("a/1")] == LabelID("a") && parents[LabelID("a")] == nil)
    }

    @Test func vanishedIDsAreForgottenOnTheNextDirectory() {
        let order = store()
        order.move("c", to: "a", in: .accounts, current: ["a", "b", "c"])
        order.moveLabel(LabelID("x2"), to: LabelID("x1"), labels: [label("x1"), label("x2")], of: AccountID("gone"))
        let directory = MailDirectory(places: [PlaceEntry(place: .allInboxes, name: "All inboxes")],
                                      accounts: [Account(id: AccountID("a"), name: "A", address: "a@example.com", kind: .imap),
                                                 Account(id: AccountID("c"), name: "C", address: "c@example.com", kind: .imap)])
        order.prune(directory)
        #expect(order.saved(.accounts) == ["c", "a"])
        #expect(order.saved(.folders(AccountID("gone"))).isEmpty, "a gone account's folder order stayed")
    }

    @Test func moveUpAndDownNeighbours() {
        #expect(DrawerOrder.neighbour(of: "b", in: ["a", "b", "c"], by: -1) == "a")
        #expect(DrawerOrder.neighbour(of: "b", in: ["a", "b", "c"], by: 1) == "c")
        #expect(DrawerOrder.neighbour(of: "a", in: ["a", "b"], by: -1) == nil)
        #expect(DrawerOrder.neighbour(of: "b", in: ["a", "b"], by: 1) == nil)
    }

    @Test func resetForgetsEverything() {
        let order = store()
        order.move("b", to: "a", in: .accounts, current: ["a", "b"])
        order.moveLabel(LabelID("2"), to: LabelID("1"), labels: [label("1"), label("2")], of: AccountID("w"))
        order.reset()
        #expect(order.saved(.accounts).isEmpty && order.saved(.folders(AccountID("w"))).isEmpty)
    }

    @Test func theDrawerReadsItThroughTheModel() async {
        let order = store()
        let m = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow }, drawerOrder: order)
        await m.start()
        let work = m.directory!.accounts.first { $0.id == DemoData.work }!
        order.moveLabel(DemoData.travel, to: DemoData.clients, labels: work.labels, of: work.id)
        #expect(m.drawerOrder.labels(work.labels, of: work.id).map(\.name) == ["Travel", "Clients", "Receipts"])
        // A directory reload keeps it.
        await m.reloadDirectory()
        #expect(m.drawerOrder.labels(work.labels, of: work.id).map(\.name) == ["Travel", "Clients", "Receipts"])
    }
}