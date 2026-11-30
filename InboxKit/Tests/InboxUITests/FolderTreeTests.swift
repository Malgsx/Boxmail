import Foundation
import Testing
@testable import InboxUI

@Suite struct FolderTreeTests {
    let labels = [
        MailLabel(id: "a", name: "Work", depth: 0, leaf: "Work"),
        MailLabel(id: "b", name: "Work/Clients", depth: 1, leaf: "Clients"),
        MailLabel(id: "c", name: "Work/Clients/Acme", depth: 2, leaf: "Acme"),
        MailLabel(id: "d", name: "Work/Receipts", depth: 1, leaf: "Receipts"),
        MailLabel(id: "e", name: "Travel", depth: 0, leaf: "Travel"),
    ]

    @Test func nothingFoldedShowsAll() {
        let rows = FolderTree.rows(labels, collapsed: [])
        #expect(rows.map(\.id.rawValue) == ["a", "b", "c", "d", "e"])
        #expect(rows.map(\.hasChildren) == [true, true, false, false, false])
        #expect(rows.map(\.title) == ["Work", "Clients", "Acme", "Receipts", "Travel"])
    }

    @Test func foldingAParentHidesEverythingUnderIt() {
        let rows = FolderTree.rows(labels, collapsed: ["a"])
        #expect(rows.map(\.id.rawValue) == ["a", "e"])
        #expect(rows[0].collapsed)
    }

    @Test func foldingAMiddleFolderKeepsItsSiblings() {
        let rows = FolderTree.rows(labels, collapsed: ["b"])
        #expect(rows.map(\.id.rawValue) == ["a", "b", "d", "e"])
    }

    @Test func aFolderWithNothingInsideIsNeverCollapsed() {
        let rows = FolderTree.rows(labels, collapsed: ["e"])
        #expect(rows.count == 5)
        #expect(!rows[4].collapsed)
    }

    @Test func foldedSetTogglesAndPersists() {
        let d = UserDefaults(suiteName: "foldtest-\(UUID().uuidString)")!
        var f = FoldedFolders(defaults: d)
        f.toggle("a"); f.toggle(FoldedFolders.section("work"))
        f.save(to: d)
        #expect(FoldedFolders(defaults: d).ids == ["a", "section:work"])
        f.toggle("a")
        #expect(!f.contains("a"))
    }
}
