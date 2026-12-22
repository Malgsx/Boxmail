import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// Spam, labels on and off, and folders and labels made, renamed and deleted, over a Mac that
/// answers as upstream's engine does.
private let work = LiveID.conversation(WireKey(account: "work", id: "t1"))
private let mail = LiveID.conversation(WireKey(account: "mail", id: "g1"))
private let home = LiveID.conversation(WireKey(account: "home", id: "t2"))

private let accounts = [
    J.account("work", name: "Work"),
    J.account("mail", name: "Mail", kind: "google"),
    J.account("home", name: "Home", kind: "google", writable: false),
]
private let boxes = J.standardBoxes + [
    J.box("mail", "mail:g:l:INBOX", "Inbox", role: "inbox"),
    J.box("mail", "mail:g:l:Label_7", "Trips", role: "custom"),
]

@Sendable private func labelled(_ name: String, _ command: JSONValue, _ bearer: String? = nil) -> FakeMac.Reply {
    switch name {
    case "Directory": return .json(J.directory(accounts: accounts, boxes: boxes))
    case "View":
        let g = J.summary("mail", "g1").replacingOccurrences(of: #""mailboxes":["mail:inbox"]"#,
                                                               with: #""mailboxes":["mail:g:l:INBOX","mail:g:l:Label_7"]"#)
        return .json(J.view(rows: [J.summary("work", "t1"), g]))
    case "SubmitMail": return .json(#"{"answer":{"Action":5}}"#)
    case "UndoMail": return .json(J.answer("Undone"))
    case "CreateLabel": return .json(#"{"answer":{"Label":{"undo":21,"label":"mail:g:l:Label_9"}}}"#)
    case "RenameLabel", "DeleteLabel": return .json(#"{"answer":{"Label":{"undo":22,"label":"mail:g:l:Label_7"}}}"#)
    case "UndoLabel": return .json(#"{"answer":{"Label":{"undo":22,"label":"mail:g:l:Label_7"}}}"#)
    default: return standard(name, command)
    }
}

private func providerFault(_ reason: String, status: Int? = nil) -> String {
    let s = status.map(String.init) ?? "null"
    return #"{"fault":{"Provider":{"kind":"Refused","status":\#(s),"reason":"\#(reason)","domain":"x","retry_after":null}}}"#
}

@Test func spamAndNotSpamAreSubmittedWithUndo() async throws {
    let mac = FakeMac(labelled)
    let live = service(mac)
    _ = try await live.listPage(place: .inbox(UIAccountID("work")), tab: .important, after: nil, limit: 20)
    let token = try await live.setSpam(work, spam: true)
    #expect(token == UndoToken("op:5"))
    let sent = try unwrap(mac.commands("SubmitMail").last)
    #expect(sent["action"] == .object(["Spam": .bool(true)]))
    #expect(sent["scope"] == .string("work:inbox"))
    try await live.undo(token)
    #expect(mac.commands("UndoMail") == [.int(5)])

    _ = try await live.setSpam(work, spam: false)
    #expect(mac.commands("SubmitMail").last?["action"] == .object(["Spam": .bool(false)]))
}

@Test func aLabelGoesOnAndOffByItsBoxID() async throws {
    let mac = FakeMac(labelled)
    let live = service(mac)
    let page = try await live.listPage(place: .inbox(UIAccountID("mail")), tab: .important, after: nil, limit: 20)
    let row = try unwrap(page.rows.first { $0.id == mail })
    // The row says which labels it has.
    #expect(row.labelIDs.contains(LabelID("mail:g:l:Label_7")))
    let token = try await live.setLabel(mail, label: LabelID("mail:g:l:Label_7"), apply: false)
    #expect(token == UndoToken("op:5"))
    #expect(mac.commands("SubmitMail").last?["action"]
        == .object(["Label": .object(["collection": .string("mail:g:l:Label_7"), "apply": .bool(false)])]))
    _ = try await live.setLabel(mail, label: LabelID("mail:g:l:Label_7"), apply: true)
    #expect(mac.commands("SubmitMail").last?["action"]?["Label"]?["apply"] == .bool(true))
}

@Test func readOnlyAccountsAreNotMarkedOrLabelled() async throws {
    let mac = FakeMac(labelled)
    let live = service(mac)
    await #expect(throws: MailError(Words.readOnlyLine)) { _ = try await live.setSpam(home, spam: true) }
    await #expect(throws: MailError(Words.readOnlyLine)) { _ = try await live.setLabel(home, label: LabelID("home:x"), apply: true) }
    await #expect(throws: MailError(Words.readOnlyLine)) { _ = try await live.createLabel(account: UIAccountID("home"), name: "New") }
    await #expect(throws: MailError(Words.readOnlyLine)) { try await live.deleteLabel(account: UIAccountID("home"), label: LabelID("home:x")) }
    #expect(mac.commands("SubmitMail").isEmpty)
    #expect(mac.commands("CreateLabel").isEmpty)
    #expect(mac.commands("DeleteLabel").isEmpty)
}

@Test func labelsAreMadeRenamedDeletedAndUndone() async throws {
    let mac = FakeMac(labelled)
    let live = service(mac)
    let made = try await live.createLabel(account: UIAccountID("mail"), name: "  Projects/2027 ")
    #expect(made.id == LabelID("mail:g:l:Label_9"))
    #expect(made.name == "Projects/2027")
    #expect(made.leaf == "2027")
    #expect(made.depth == 1)
    #expect(mac.commands("CreateLabel").last == .object(["account": .string("mail"), "name": .string("Projects/2027")]))

    let renamed = try await live.renameLabel(account: UIAccountID("mail"), label: LabelID("mail:g:l:Label_7"), to: "Journeys")
    #expect(renamed == UndoToken("label:22"))
    #expect(mac.commands("RenameLabel").last
        == .object(["account": .string("mail"), "label": .string("mail:g:l:Label_7"), "name": .string("Journeys")]))
    try await live.undo(renamed)
    #expect(mac.commands("UndoLabel") == [.int(22)])
    #expect(mac.commands("UndoMail").isEmpty)

    let deleted = try await live.deleteLabel(account: UIAccountID("mail"), label: LabelID("mail:g:l:Label_7"))
    #expect(deleted == UndoToken("label:22"))
    #expect(mac.commands("DeleteLabel").last == .object(["account": .string("mail"), "label": .string("mail:g:l:Label_7")]))
}

@Test func anIMAPFolderCanBeNested() async throws {
    let mac = FakeMac { name, command, _ in
        name == "CreateLabel" ? .json(#"{"answer":{"Label":{"undo":4,"label":"work:box:UmVjZWlwdHM"}}}"#) : labelled(name, command)
    }
    let live = service(mac)
    let made = try await live.createLabel(account: UIAccountID("work"), name: "Bills")
    #expect(made.id == LabelID("work:box:UmVjZWlwdHM"))
    #expect(made.leaf == nil)
    let child = try await live.createLabel(account: UIAccountID("work"), name: "PNA/Iphone")
    #expect(child.depth == 1 && child.leaf == "Iphone")
    await #expect(throws: MailError(Words.badLabelName(.imap))) { _ = try await live.createLabel(account: UIAccountID("work"), name: "A//B") }
    await #expect(throws: MailError(Words.badLabelName(.imap))) { _ = try await live.createLabel(account: UIAccountID("work"), name: "   ") }
    #expect(mac.commands("CreateLabel").count == 2)
}

@Test func nestedFolderSettingUsesThePairedMac() async throws {
    let mac = FakeMac { name, command, _ in
        if name == "NestedFolders" {
            return command == .object([:]) ? .json(#"{"answer":{"NestedFolders":true}}"#) : .json(#"{"answer":{"NestedFolders":false}}"#)
        }
        return labelled(name, command)
    }
    let live = service(mac)
    #expect(try await live.nestedFolders(enabled: nil))
    #expect(try await live.nestedFolders(enabled: false) == false)
}

@Test func labelFailuresSaySoPlainly() async throws {
    let reply = ReplyBox()
    let mac = FakeMac { name, command, _ in
        if ["CreateLabel", "RenameLabel", "DeleteLabel"].contains(name) { return .json(reply.value) }
        return labelled(name, command)
    }
    let live = service(mac)
    reply.value = providerFault("labelExists", status: 409)
    await #expect(throws: MailError(Words.labelExists(.imap))) { _ = try await live.createLabel(account: UIAccountID("work"), name: "Receipts") }
    await #expect(throws: MailError(Words.labelExists(.google))) { _ = try await live.createLabel(account: UIAccountID("mail"), name: "Trips") }
    reply.value = providerFault("nestedFoldersDisabled")
    await #expect(throws: MailError(Words.nestingDisabled)) {
        _ = try await live.createLabel(account: UIAccountID("work"), name: "PNA/Android")
    }
    reply.value = providerFault("labelsGmailOnly")
    await #expect(throws: MailError(Words.labelsUnsupported)) {
        try await live.renameLabel(account: UIAccountID("work"), label: LabelID("work:receipts"), to: "Bills")
    }
    reply.value = providerFault("folderNotEmpty")
    await #expect(throws: MailError(Words.folderNotEmpty)) { try await live.deleteLabel(account: UIAccountID("work"), label: LabelID("work:receipts")) }
    reply.value = J.fault("Stale")
    await #expect(throws: MailError(Words.labelGone(.google))) { try await live.deleteLabel(account: UIAccountID("mail"), label: LabelID("mail:g:l:Gone")) }
    reply.value = J.fault("Invalid")
    await #expect(throws: MailError(Words.badLabelName(.google))) { _ = try await live.createLabel(account: UIAccountID("mail"), name: "\u{7}") }
}

@MainActor
@Test func theMailboxMarksSpamAndLabelsThroughTheMac() async throws {
    let mac = FakeMac(labelled)
    let live = service(mac)
    let m = InboxModel(service: live, pageSize: 20)
    await m.reloadDirectory()
    await m.select(place: .inbox(UIAccountID("mail")))
    let g = try unwrap(m.rows.first { $0.id == mail })

    // A label off: the row stays in the Inbox; Undo takes the change back.
    let trips = try unwrap(m.directory?.account(UIAccountID("mail"))?.labels.first { $0.name == "Trips" })
    await m.toggleLabel(g.id, label: trips, currentlyApplied: true)
    #expect(m.rows.contains { $0.id == mail })
    #expect(m.notices.current?.notice.text == Words.removed("Trips"))
    await m.notices.undoCurrent()
    #expect(mac.commands("UndoMail") == [.int(5)])

    // Spam: the row leaves, with Undo.
    await m.setSpam(g.id, spam: true, subject: g.subject)
    #expect(!m.rows.contains { $0.id == mail })
    #expect(m.notices.current?.notice.text == Words.markedSpam)
    #expect(mac.commands("SubmitMail").last?["action"] == .object(["Spam": .bool(true)]))

    // A label made: the drawer reads the accounts again.
    #expect(await m.createLabel(account: UIAccountID("mail"), name: "Projects"))
    #expect(m.notices.current?.notice.text == Words.created("Projects", .google))
    // A read-only account's: refused here, nothing sent.
    #expect(await m.createLabel(account: UIAccountID("home"), name: "Projects") == false)
    #expect(mac.commands("CreateLabel").count == 1)
}

/// What a scripted reply says now.
private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = ""
    var value: String {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}