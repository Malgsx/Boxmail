import Foundation
import Testing
@testable import InboxUI

/// Spam, labels kept beside the Inbox, and folders and labels made, renamed and deleted, over
/// the demo (Work: Gmail; Family: IMAP; Personal: read-only).
@MainActor
@Suite(.serialized) struct LabelsAndSpamTests {
    private func started() async -> InboxModel {
        let m = model()
        await m.start()
        return m
    }

    private func workRow(_ m: InboxModel) throws -> ListRow {
        try #require(m.rows.first { $0.accountID == DemoData.work && !$0.readOnly })
    }

    @Test func spamLeavesTheInboxAndUndoBringsItBack() async throws {
        let m = await started()
        let row = try workRow(m)
        #expect(m.spamAction(for: row) == true)
        await m.setSpam(row.id, spam: true, subject: row.subject)
        #expect(!m.rows.contains { $0.id == row.id })
        #expect(m.notices.current?.notice.text == Words.markedSpam)
        let spam = try await m.service.listPage(place: .spam, tab: nil, after: nil, limit: 50)
        #expect(spam.rows.contains { $0.id == row.id })
        await m.notices.undoCurrent()
        #expect(m.rows.contains { $0.id == row.id })
    }

    @Test func notSpamGoesBackToTheInbox() async throws {
        let m = await started()
        let row = try workRow(m)
        _ = try await m.service.setSpam(row.id, spam: true)
        await m.select(place: .spam)
        let inSpam = try #require(m.rows.first { $0.id == row.id })
        #expect(m.spamAction(for: inSpam) == false)
        await m.setSpam(inSpam.id, spam: false, subject: inSpam.subject)
        #expect(!m.rows.contains { $0.id == row.id })
        #expect(m.notices.current?.notice.text == Words.movedToInbox)
        let important = try await m.service.listPage(place: .inbox(DemoData.work), tab: .important, after: nil, limit: 100)
        let other = try await m.service.listPage(place: .inbox(DemoData.work), tab: .other, after: nil, limit: 100)
        #expect((important.rows + other.rows).contains { $0.id == row.id })
    }

    @Test func aSelectionIsMarkedAsSpamTogetherWithOneUndo() async throws {
        let m = await started()
        let work = m.rows.filter { m.canSelect($0) }
        let (a, b) = (try #require(work.first), try #require(work.dropFirst().first))
        m.beginSelection(with: a)
        m.toggleSelection(of: b)
        #expect(m.selectionSpamAction == true)
        await m.applySelection(.spam(true))
        #expect(m.selection == nil)
        #expect(!m.rows.contains { $0.id == a.id || $0.id == b.id })
        #expect(m.notices.current?.notice.text == "\(Words.markedSpam): 2 conversations")
        await m.notices.undoCurrent()
        #expect(m.rows.contains { $0.id == a.id } && m.rows.contains { $0.id == b.id })
    }

    @Test func readOnlyMailIsNeitherMarkedNorLabelled() async throws {
        let m = await started()
        let personal = try #require(m.rows.first { $0.readOnly })
        #expect(m.spamAction(for: personal) == nil)
        #expect(m.labelTargets(for: personal.accountID).isEmpty)
        await m.setSpam(personal.id, spam: true, subject: personal.subject)
        #expect(m.rows.contains { $0.id == personal.id })
        #expect(m.notices.current?.notice.text == Words.readOnlyLine)
        let anyLabel = MailLabel(id: DemoData.receipts, name: "Receipts")
        await m.toggleLabel(personal.id, label: anyLabel, currentlyApplied: false)
        #expect(m.notices.current?.notice.text == Words.readOnlyLine)
        #expect(await m.createLabel(account: DemoData.personal, name: "New") == false)
    }

    @Test func labelsAreOfferedOnlyForGmail() async throws {
        let m = await started()
        #expect(!m.labelTargets(for: DemoData.work).isEmpty)
        #expect(m.labelTargets(for: DemoData.family).isEmpty)
        #expect(m.labelTargets(for: DemoData.personal).isEmpty)
    }

    @Test func aLabelGoesOnAndOffAndTheRowStaysInTheInbox() async throws {
        let m = await started()
        let row = try workRow(m)
        let travel = try #require(m.labelTargets(for: DemoData.work).first { $0.id == DemoData.travel })
        let had = row.labelIDs.contains(travel.id)
        await m.toggleLabel(row.id, label: travel, currentlyApplied: had)
        let now = try #require(m.rows.first { $0.id == row.id })
        #expect(now.labelIDs.contains(travel.id) == !had)
        #expect(m.notices.current?.notice.text == (had ? Words.removed("Travel") : Words.added("Travel")))
        await m.notices.undoCurrent()
        let back = try #require(m.rows.first { $0.id == row.id })
        #expect(back.labelIDs.contains(travel.id) == had)
    }

    @Test func anOpenConversationShowsItsLabels() async throws {
        let m = await started()
        let row = try workRow(m)
        await m.open(row)
        let receipts = try #require(m.labelTargets(for: DemoData.work).first { $0.id == DemoData.receipts })
        let had = m.conversation?.conversation?.labelIDs.contains(receipts.id) ?? false
        await m.toggleLabel(row.id, label: receipts, currentlyApplied: had)
        #expect(m.conversation?.conversation?.labelIDs.contains(receipts.id) == !had)
        #expect(m.conversation != nil)
    }

    @Test func labelsAndFoldersAreMade() async throws {
        let m = await started()
        #expect(await m.createLabel(account: DemoData.work, name: " Projects "))
        #expect(m.notices.current?.notice.text == Words.created("Projects", .google))
        #expect(m.directory?.account(DemoData.work)?.labels.contains { $0.name == "Projects" } == true)
        #expect(await m.createLabel(account: DemoData.work, name: "projects") == false)
        #expect(m.notices.current?.notice.text == Words.labelExists(.google))

        // An IMAP account with no folders yet can have its first.
        #expect(m.directory?.account(DemoData.family)?.labels.isEmpty == true)
        #expect(m.directory?.account(DemoData.family)?.canCreateLabels == true)
        #expect(await m.createLabel(account: DemoData.family, name: "Bills"))
        #expect(m.notices.current?.notice.text == Words.created("Bills", .imap))
        #expect(m.directory?.account(DemoData.family)?.labels.map(\.name) == ["Bills"])
        #expect(await m.createLabel(account: DemoData.family, name: "Home/Bills"))
        #expect(m.directory?.account(DemoData.family)?.labels.map(\.name) == ["Bills", "Home", "Home/Bills"])
        #expect(m.directory?.account(DemoData.family)?.labels.last?.depth == 1)
        let demo = DemoMailService()
        #expect(try await demo.nestedFolders(enabled: nil))
        #expect(try await demo.nestedFolders(enabled: false) == false)
        await #expect(throws: MailError(Words.nestingDisabled)) {
            _ = try await demo.createLabel(account: DemoData.family, name: "PNA/Android")
        }
        #expect(try await demo.nestedFolders(enabled: true))
        #expect(await m.createLabel(account: DemoData.family, name: "   ") == false)
    }

    @Test func aLabelIsRenamedWithUndo() async throws {
        let m = await started()
        let travel = try #require(m.directory?.account(DemoData.work)?.labels.first { $0.id == DemoData.travel })
        #expect(await m.renameLabel(account: DemoData.work, label: travel, to: "Trips"))
        #expect(m.notices.current?.notice.text == Words.renamedTo("Trips"))
        #expect(m.directory?.account(DemoData.work)?.labels.first { $0.id == DemoData.travel }?.name == "Trips")
        await m.notices.undoCurrent()
        await m.reloadDirectory()
        #expect(m.directory?.account(DemoData.work)?.labels.first { $0.id == DemoData.travel }?.name == "Travel")
        // To a name another label has: refused.
        #expect(await m.renameLabel(account: DemoData.work, label: travel, to: "Receipts") == false)
        #expect(m.notices.current?.notice.text == Words.labelExists(.google))
    }

    @Test func deletingTheLabelOnScreenGoesToTheInboxAndUndoBringsItBack() async throws {
        let m = await started()
        let travel = try #require(m.directory?.account(DemoData.work)?.labels.first { $0.id == DemoData.travel })
        await m.select(place: .label(DemoData.work, travel.id))
        let members = Set(m.rows.map(\.id))
        #expect(await m.deleteLabel(account: DemoData.work, label: travel))
        #expect(m.place == .inbox(DemoData.work))
        #expect(m.notices.current?.notice.text == Words.deletedLabel("Travel", .google))
        #expect(m.directory?.account(DemoData.work)?.labels.contains { $0.id == travel.id } == false)
        await m.notices.undoCurrent()
        await m.reloadDirectory()
        #expect(m.directory?.account(DemoData.work)?.labels.contains { $0.id == travel.id } == true)
        let back = try await m.service.listPage(place: .label(DemoData.work, travel.id), tab: nil, after: nil, limit: 100)
        #expect(Set(back.rows.map(\.id)) == members)
    }

    @Test func imapFoldersCanBeMadeRenamedAndDeleted() async throws {
        let m = await started()
        #expect(await m.createLabel(account: DemoData.family, name: "Bills"))
        let bills = try #require(m.directory?.account(DemoData.family)?.labels.first)
        #expect(m.directory?.account(DemoData.family)?.canEditLabels == true)
        #expect(await m.renameLabel(account: DemoData.family, label: bills, to: "Home/Paid") == false)
        #expect(m.notices.current?.notice.text == Words.slashInFolder)
        #expect(await m.renameLabel(account: DemoData.family, label: bills, to: "Paid"))
        #expect(m.notices.current?.notice.text == Words.renamedTo("Paid"))
        #expect(m.notices.current?.notice.undo == nil)
        let paid = try #require(m.directory?.account(DemoData.family)?.labels.first)
        #expect(paid.name == "Paid")
        #expect(await m.deleteLabel(account: DemoData.family, label: paid))
        #expect(m.notices.current?.notice.text == Words.deletedLabel("Paid", .imap))
        #expect(m.notices.current?.notice.undo == nil)
        #expect(m.directory?.account(DemoData.family)?.labels.isEmpty == true)
    }

    @Test func theUnpairedWordsAreThePlainOnes() {
        #expect(Words.newLabel(.google) == "New label")
        #expect(Words.newLabel(.imap) == "New folder")
        #expect(Words.labelExists(.imap) == "A folder with that name already exists.")
        #expect(Words.deleteLabelLine(.google).contains("All Mail"))
    }
}