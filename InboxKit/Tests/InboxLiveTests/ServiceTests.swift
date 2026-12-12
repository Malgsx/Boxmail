import Foundation
import Testing
import InboxAPI
import InboxAuth
import InboxUI
@testable import InboxLive

private let t1 = LiveID.conversation(WireKey(account: "work", id: "t1"))

private func route(_ command: JSONValue) -> JSONValue? { command["route"] }

// MARK: Lists

@Test func inboxesListAsSplitsAndOtherPlacesAsColumn() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac, pins: ["work:receipts", "home:none"])
    let page = try await live.listPage(place: .allInboxes, tab: .important, after: nil, limit: 20)
    #expect(page.rows.map(\.id) == [t1, LiveID.conversation(WireKey(account: "home", id: "t2"))])
    #expect(page.rows[1].readOnly)
    #expect(page.rows[0].accountLetter == "W")
    // Splits with the engine's counts, then the pinned label that exists.
    #expect(page.tabs == [TabInfo(tab: .important, title: "Important", unread: 1, total: 3),
                          TabInfo(tab: .other, title: "Other", unread: 2, total: 5),
                          TabInfo(tab: .label(LabelID("work:receipts")), title: "Receipts", unread: 2, total: 4)])
    #expect(page.next == nil)
    var view = try unwrap(mac.commands("View").last)
    #expect(view["preset"] == .string("splits"))
    #expect(route(view)?["scope"] == .string("Inboxes"))
    #expect(route(view)?["tab"] == .string("important"))
    #expect(route(view)?["all"] == .bool(false))

    _ = try await live.listPage(place: .inbox(UIAccountID("work")), tab: .other, after: nil, limit: 20)
    view = try unwrap(mac.commands("View").last)
    #expect(route(view)?["scope"] == .object(["Mailbox": .string("work:inbox")]))
    #expect(route(view)?["tab"] == .string("other"))

    _ = try await live.listPage(place: .starred, tab: nil, after: nil, limit: 20)
    view = try unwrap(mac.commands("View").last)
    #expect(view["preset"] == .string("column"))
    #expect(route(view)?["scope"] == .string("Starred"))
    #expect(route(view)?["all"] == .bool(true))

    // A pinned label's tab lists the label, keeping the splits' last counts beside it.
    let pinned = try await live.listPage(place: .allInboxes, tab: .label(LabelID("work:receipts")), after: nil, limit: 20)
    view = try unwrap(mac.commands("View").last)
    #expect(route(view)?["scope"] == .object(["Mailbox": .string("work:receipts")]))
    #expect(pinned.tabs.count == 3 && pinned.tabs[0].total == 3)
}

@Test func pagingCarriesTheEpochAndRestartsAStaleCursor() async throws {
    let mac = FakeMac { name, command, _ in
        if name == "View" {
            if command["after"] == .string("page:10:1:2") { return .json(J.fault("Stale")) }
            return .json(J.view(rows: [J.summary("work", "t1")], next: "page:10:1:2"))
        }
        return standard(name, command)
    }
    let live = service(mac)
    let first = try await live.listPage(place: .allMail, tab: nil, after: nil, limit: 2)
    let cursor = try unwrap(first.next)
    #expect(cursor.rawValue.hasSuffix("|page:10:1:2"))
    let epoch = try unwrap(mac.commands("View").last?["epoch"])
    _ = try await live.listPage(place: .allMail, tab: nil, after: cursor, limit: 2)
    let views = mac.commands("View")
    #expect(views.count == 3)
    #expect(views[1]["epoch"] == epoch && views[1]["after"] == .string("page:10:1:2"))
    // Stale: from the top, as far as that page reached, and the list is to be read again.
    #expect(views[2]["after"] == .null && views[2]["limit"] == .int(4))
    #expect(await eventually { await live.pendingChanges.isEmpty })
}

@Test func searchListsEachConversationOnceAndRemembersItsScope() async throws {
    let mac = FakeMac { name, command, _ in
        if name == "SearchMail" {
            let hit = #"{"row":\#(J.summary("work", "t1")),"matches":{},"server":false}"#
            return .json(#"{"answer":{"SearchPage":{"revision":12,"top":1,"hits":[\#(hit),\#(hit)],"total":1,"more":false}}}"#)
        }
        return standard(name, command)
    }
    let live = service(mac)
    let rows = try await live.search("lunch", limit: 50)
    #expect(rows.map(\.id) == [t1])
    #expect(mac.commands("SearchMail").last?["scope"] == .string("@live"))
    #expect(await live.shownState(t1) == LiveMailService.Shown(key: WireKey(account: "work", id: "t1"), scope: .live, revision: 12))
}

// MARK: Actions

@Test func actionsCarryTheRowsScopeAndRevision() async throws {
    let mac = FakeMac { name, command, _ in
        name == "SubmitMail" ? .json(#"{"answer":{"Action":3}}"#) : standard(name, command)
    }
    let live = service(mac)
    _ = try await live.listPage(place: .inbox(UIAccountID("work")), tab: .important, after: nil, limit: 20)
    let token = try await live.archive(t1)
    #expect(token == UndoToken("op:3"))
    let submit = try unwrap(mac.commands("SubmitMail").last)
    #expect(submit["scope"] == .string("work:inbox"))
    #expect(submit["revision"] == .int(10))
    #expect(submit["action"] == .string("Archive"))
    #expect(submit["key"] == .object(["account": .string("work"), "id": .string("t1")]))

    mac.answer { name, command, _ in name == "UndoMail" ? .json(J.answer("Undone")) : standard(name, command) }
    try await live.undo(token)
    #expect(mac.commands("UndoMail") == [.int(3)])
}

@Test func theDemosMailChangesThroughTheViewItWasShownIn() async throws {
    let demo = J.account("demo", name: "Demo", kind: "synthetic", writable: false)
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Directory": return .json(J.directory(accounts: [demo], boxes: [J.box("demo", "demo:inbox", "Inbox", role: "inbox")]))
        case "View": return .json(J.view(rows: [J.summary("demo", "t9")]))
        case "Act": return .json(#"{"answer":{"Action":11}}"#)
        case "Undo": return .json(J.answer("Undone"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    _ = try await live.listPage(place: .allInboxes, tab: .other, after: nil, limit: 20)
    let id = LiveID.conversation(WireKey(account: "demo", id: "t9"))
    let token = try await live.archive(id)
    #expect(token == UndoToken("act:11"))
    #expect(mac.commands("SubmitMail").isEmpty)
    let act = try unwrap(mac.commands("Act").first)
    #expect(act["edit"] == .string("Archive"))
    #expect(act["revision"] == .int(10))
    #expect(act["target"] == .object(["Thread": .object(["account": .string("demo"), "id": .string("t9")])]))
    #expect(act["view"]?["preset"] == .string("splits"))
    #expect(act["view"]?["route"]?["tab"] == .string("other"))
    try await live.undo(token)
    #expect(mac.commands("Undo") == [.int(11)])
    #expect(mac.commands("UndoMail").isEmpty)
}

@Test func nothingToUndoSendsNothing() async throws {
    let mac = FakeMac { name, command, _ in name == "SubmitMail" ? .json(J.answer("NoChange")) : standard(name, command) }
    let live = service(mac)
    let token = try await live.trash(t1)
    #expect(token == UndoToken("none"))
    try await live.undo(token)
    #expect(mac.commands("UndoMail").isEmpty)
}

@Test func readOnlyAccountsAreNotChanged() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    do {
        try await live.setRead([LiveID.conversation(WireKey(account: "home", id: "t2"))], read: true)
        Issue.record("expected read-only")
    } catch let e as MailError {
        #expect(e.message == Words.readOnlyLine)
    }
    #expect(mac.commands("SubmitMail").isEmpty)
}

@Test func staleIsReadAgainAndSentOnceMore() async throws {
    let revisionBox = RevisionBox()
    let mac = FakeMac { name, command, _ in
        switch name {
        case "SubmitMail":
            return command["revision"] == .int(10) ? .json(J.fault("Stale")) : .json(#"{"answer":{"Action":7}}"#)
        case "Summaries": return .json(#"{"answer":{"Summaries":[\#(J.summary("work", "t1", unread: true))]}}"#)
        case "Directory": return .json(J.directory(revision: revisionBox.get()))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    _ = try await live.listPage(place: .allInboxes, tab: .important, after: nil, limit: 20)
    revisionBox.set(12)
    try await live.setRead([t1], read: true)
    let sent = mac.commands("SubmitMail")
    #expect(sent.count == 2)
    #expect(sent.map { $0["revision"] } == [.int(10), .int(12)])
    #expect(sent.allSatisfy { $0["scope"] == .string("@inboxes") && $0["action"] == .object(["Read": .bool(true)]) })
    #expect(mac.commands("Summaries").first?["scope"] == .string("@inboxes"))
    #expect(await live.shownState(t1)?.revision == 12)
}

@Test func staleThatIsAlreadyDoneOrGoneIsNotSentAgain() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "SubmitMail": return .json(J.fault("Stale"))
        case "Summaries": return .json(#"{"answer":{"Summaries":[\#(J.summary("work", "t1", starred: true))]}}"#)
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    try await live.setStarred(t1, starred: true)
    #expect(mac.commands("SubmitMail").count == 1)

    mac.answer { name, command, _ in
        switch name {
        case "SubmitMail": return .json(J.fault("Stale"))
        case "Summaries": return .json(#"{"answer":{"Summaries":[]}}"#)
        default: return standard(name, command)
        }
    }
    do {
        _ = try await live.archive(t1)
        Issue.record("expected gone")
    } catch let e as MailError {
        #expect(e.message == Words.targetGone)
    }
    #expect(mac.commands("SubmitMail").count == 2)
}

@Test func staleTwiceStopsAndAFailedWriteIsNeverReplayed() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "SubmitMail": return .json(J.fault("Stale"))
        case "Summaries": return .json(#"{"answer":{"Summaries":[\#(J.summary("work", "t1"))]}}"#)
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    do {
        _ = try await live.archive(t1)
        Issue.record("expected stale")
    } catch let e as MailError {
        #expect(e.message == "The mailbox changed. Try again.")
    }
    #expect(mac.commands("SubmitMail").count == 2)

    mac.answer { name, command, _ in name == "SubmitMail" ? .fail : standard(name, command) }
    do {
        _ = try await live.trash(t1)
        Issue.record("expected failure")
    } catch let e as MailError {
        #expect(e.message == "Your Mac didn't answer.")
    }
    #expect(mac.commands("SubmitMail").count == 3)
}

// MARK: Reading a conversation

@Test func conversationFetchesMissingTextAhead() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    let log = ChangeLog()
    await log.follow(live)
    let c = try await live.conversation(t1)
    #expect(c.messages.map(\.body) == [.text("Hi there."), .loading(expectedLines: 10)])
    #expect(c.toLineIsMe)
    #expect(await eventually { mac.commands("Hydrate").count == 1 })
    #expect(mac.commands("Hydrate").first?["message"] == .string("m2"))
    #expect(await eventually { await log.contains(.conversation(t1)) })
    // Each message is fetched ahead once.
    _ = try await live.conversation(t1)
    try await Task.sleep(for: .milliseconds(30))
    #expect(mac.commands("Hydrate").count == 1)
    await log.stop()
}

@Test func aBodyThatFailsSaysWhyAndTriesAgain() async throws {
    let mac = FakeMac { name, command, _ in
        name == "Hydrate" ? .json(J.fault("Offline")) : standard(name, command)
    }
    let live = service(mac)
    _ = try await live.conversation(t1)
    #expect(await eventually { mac.commands("Hydrate").count == 1 })
    try await Task.sleep(for: .milliseconds(20))
    let again = try await live.conversation(t1)
    #expect(again.messages[1].body == .failed(reason: "The server can't be reached. Your Mac tries again when it can."))
    mac.answer { name, command, _ in
        if name == "Reader" { return .json(J.reader("work", "t1", messages: [J.message("m1"), J.message("m2", text: "Now here.")])) }
        return standard(name, command)
    }
    let body = try await live.reloadBody(UIMessageID("m2"), in: t1)
    #expect(body == .text("Now here."))
}

// MARK: Changes

@Test func noticesBecomeChanges() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    _ = try await live.conversation(t1)
    let log = ChangeLog()
    await log.follow(live)
    #expect(await eventually { await live.streamState == .up })
    await log.clear()
    mac.push(#"{"type":"notice","notice":{"Changed":{"revision":31,"accounts":["work"],"threads":[{"account":"work","id":"t1"}],"directory":false,"list":true,"reader":true,"whole_account":false}}}"#)
    #expect(await eventually {
        let all = await log.changes
        return all.contains(.conversation(t1)) && all.contains(.list)
    })
    #expect(await !log.contains(.directory))
    await log.stop()
}

@Test func aReconnectReadsEverythingAgain() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    _ = try await live.conversation(t1)
    let log = ChangeLog()
    await log.follow(live)
    #expect(await eventually { await live.streamState == .up })
    #expect(await eventually { await live.connection().status == .upToDate(at: Date(ms: 1_796_000_000_000)) })
    await log.clear()
    mac.drop()
    // The stream comes back by itself and says so: directory, list, connection and the open reader.
    #expect(await eventually { mac.streamRequests == 2 })
    #expect(await eventually {
        let all = await log.changes
        return all.contains(.directory) && all.contains(.list) && all.contains(.connection) && all.contains(.conversation(t1))
    })
    #expect(await eventually { await live.streamState == .up })
    // One stream at a time, however often it drops.
    for _ in 0..<3 {
        let before = mac.streamRequests
        mac.drop()
        #expect(await eventually { mac.streamRequests == before + 1 })
    }
    try await Task.sleep(for: .milliseconds(50))
    #expect(mac.streamRequests == 5)
    await log.stop()
    await live.close()
}

@Test func catchUpAsksForNewMailAndReadsAgain() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    let log = ChangeLog()
    await log.follow(live)
    _ = await live.catchUp()
    #expect(mac.commands("NewMail").first?["after"] == .int(0))
    _ = await live.catchUp()
    #expect(mac.commands("NewMail").last?["after"] == .int(5))
    #expect(await eventually {
        let all = await log.changes
        return all.contains(.list) && all.contains(.directory)
    })
    await live.suspend()
    let before = mac.streamRequests
    _ = await live.catchUp()
    #expect(await eventually { mac.streamRequests == before + 1 })
    await log.stop()
    await live.close()
}

@Test func theMacsNameComesFromTheMesh() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    _ = try await live.directory()
    let state = await live.connection()
    #expect(state.macName == "Studio Mac")
    await live.close()
}

// MARK: Sign-in trouble

@Test func a401IsRenewedOnceAndTheRequestSentAgain() async throws {
    let auth = ScriptedAuth("old", renewsTo: "new")
    let mac = FakeMac { name, command, bearer in bearer == "old" ? .status(401) : standard(name, command) }
    let live = service(mac, auth: auth)
    _ = try await live.directory()
    #expect(await auth.renewals == 1)
    #expect(mac.commands("Directory").count == 2)
    #expect(mac.sent.filter { $0.name == "Directory" }.map(\.bearer) == ["old", "new"])
    #expect(await live.connection().status != .notPaired)
    await live.close()
}

@Test func a401ThatSurvivesMeansPairingAgainNotALoop() async throws {
    let auth = ScriptedAuth("old", renewsTo: nil)
    let lost = Counter()
    let mac = FakeMac { _, _, _ in .status(401) }
    mac.streamStatus = { _, _ in 401 }
    let live = service(mac, auth: auth, lost: { await lost.bump() })
    do {
        _ = try await live.directory()
        Issue.record("expected an error")
    } catch let e as MailError {
        #expect(e.message == LiveMap.pairAgain)
    }
    #expect(await live.connection().status == .notPaired)
    #expect(await live.admissionLost)
    let seen = mac.sent.count
    let streams = mac.streamRequests
    // Nothing more goes to the Mac, and the stream isn't tried again.
    do { _ = try await live.listPage(place: .allInboxes, tab: .important, after: nil, limit: 10) } catch {}
    _ = await live.changes()
    try await Task.sleep(for: .milliseconds(60))
    #expect(mac.sent.count == seen)
    #expect(mac.streamRequests == streams)
    #expect(await lost.value == 1)
}

@Test func aStreamThatIsTurnedAwayEndsTheService() async throws {
    let auth = ScriptedAuth("old", renewsTo: nil)
    let lost = Counter()
    let mac = FakeMac { name, command, _ in standard(name, command) }
    mac.streamStatus = { _, _ in 401 }
    let live = service(mac, auth: auth, lost: { await lost.bump() })
    let log = ChangeLog()
    await log.follow(live)
    #expect(await eventually { await lost.value == 1 })
    #expect(await eventually { await log.contains(.connection) })
    #expect(await live.connection().status == .notPaired)
    try await Task.sleep(for: .milliseconds(60))
    #expect(mac.streamRequests == 1)
    await log.stop()
}

// MARK: Writing

@Test func draftsSaveAtTheirRevisionAndAStaleSaveIsCareful() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts":
            let r = command["revision"]?.intValue ?? 0
            if r == 1 { return .json(J.fault("Stale")) }
            return .json(J.draft("d1", revision: r + 1, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        case "GetDraft": return .json(J.draft("d1", revision: 2))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    #expect(mac.commands("BeginDraft").first?["account"] == .string("work"))
    #expect(mac.commands("BeginDraft").first?["mode"] == .string("New"))
    draft.to = ["ana@x.example"]
    draft.subject = "Plans"
    draft.body = "Hi"
    // Stale at 1; the draft on the Mac still says what this phone last saw: saved at 2.
    let saved = try await live.saveDraft(draft)
    #expect(saved.subject == "Plans")
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(1), .int(2)])

    // Changed on the Mac meanwhile: not overwritten.
    mac.answer { name, command, _ in
        switch name {
        case "SaveDraftParts": return .json(J.fault("Stale"))
        case "GetDraft": return .json(J.draft("d1", revision: 9, subject: "Edited on the Mac"))
        default: return standard(name, command)
        }
    }
    draft.body = "Hi again"
    do {
        _ = try await live.saveDraft(draft)
        Issue.record("expected a conflict")
    } catch let e as MailError {
        #expect(e.message.contains("changed on your Mac"))
    }
    #expect(mac.commands("SaveDraftParts").count == 3)
}

/// A save whose answer is lost (cut off as Send is tapped, or a dropped connection) may have been
/// kept by the Mac: what it then holds is this iPhone's own, and the message still goes.
@Test func aSaveWhoseAnswerWasLostIsNotTakenForAChangeOnTheMac() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        // The Mac keeps it (revision 2), and the answer never arrives.
        case "SaveDraftParts": return .fail
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    draft.to = ["ana@x.example"]
    draft.subject = "Hi"
    await #expect(throws: (any Error).self) { _ = try await live.saveDraft(draft) }

    // Then more is typed and Send is tapped: the Mac is at 2 with the earlier words.
    mac.answer { name, command, _ in
        switch name {
        case "SaveDraftParts":
            let r = command["revision"]?.intValue ?? 0
            if r != 2 { return .json(J.fault("Stale")) }
            return .json(J.draft("d1", revision: 3, to: ["ana@x.example"], subject: "Hi", body: "Hello"))
        case "GetDraft": return .json(J.draft("d1", revision: 2, to: ["ana@x.example"], subject: "Hi"))
        case "SendDraft":
            return .json(#"{"answer":{"Submission":{"id":7,"account":"work","state":"held","filing":"pending","due_ms":0,"mid":"m","draft":\#(J.draftObject("d1", revision: 3, to: ["ana@x.example"], subject: "Hi", body: "Hello"))}}}"#)
        default: return standard(name, command)
        }
    }
    draft.body = "Hello"
    _ = try await live.send(draft)
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(1), .int(1), .int(2)])
    #expect(mac.commands("SendDraft").last?["revision"] == .int(3))

    // Something this iPhone never sent is still a change on the Mac.
    mac.answer { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d2", revision: 1))
        default: return standard(name, command)
        }
    }
    var other = try await live.newDraft(.new)
    mac.answer { name, command, _ in
        switch name {
        case "SaveDraftParts": return .json(J.fault("Stale"))
        case "GetDraft": return .json(J.draft("d2", revision: 5, subject: "Written on the Mac"))
        default: return standard(name, command)
        }
    }
    other.body = "Mine"
    do {
        _ = try await live.send(other)
        Issue.record("expected a conflict")
    } catch let e as MailError {
        #expect(e.message.contains("changed on your Mac"))
    }
    #expect(mac.commands("SendDraft").count == 1)
}

/// Cancelling the caller (the composer cancels its pending save as Send is tapped) doesn't cut a
/// save off mid-way.
@Test func aCancelledSaveStillFinishes() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts", "GetDraft": return .json(J.draft("d1", revision: 2, subject: "Hi"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    draft.subject = "Hi"
    let snapshot = draft
    let saving = Task { try await live.saveDraft(snapshot) }
    saving.cancel()
    _ = try? await saving.value
    // The next save finds nothing new to send: the first was kept and heard.
    _ = try await live.saveDraft(draft)
    #expect(mac.commands("SaveDraftParts").count == 1)
}
@Test func aNewMessageGoesFromTheChosenAccount() async throws {
    // Gmail beside an IMAP account (Nightmail) with SMTP whose writes aren't allowed.
    let accounts = [J.account("gmail", name: "Gmail", kind: "google"),
                    J.account("nightmail", name: "Nightmail", writable: false, canSend: true),
                    J.account("nosmtp", name: "No SMTP", canSend: false)]
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Directory": return .json(J.directory(accounts: accounts))
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    let dir = try await live.directory()
    #expect(dir.accounts.filter(\.canSend).map(\.id.rawValue) == ["gmail", "nightmail"])

    _ = try await live.newDraft(.new)
    _ = try await live.newDraft(.newFrom(UIAccountID("nightmail")))
    #expect(mac.commands("BeginDraft").map { $0["account"] } == [.string("gmail"), .string("nightmail")])
    #expect(mac.commands("BeginDraft").allSatisfy { $0["mode"] == .string("New") })

    // One that can't send isn't begun from; one that's gone neither.
    for (id, words) in [("nosmtp", Words.cantSendFrom("No SMTP")), ("gone", "That account isn't on your Mac anymore.")] {
        do {
            _ = try await live.newDraft(.newFrom(UIAccountID(id)))
            Issue.record("expected a refusal for \(id)")
        } catch let e as MailError {
            #expect(e.message == words)
        }
    }
    #expect(mac.commands("BeginDraft").count == 2)
}

@Test func sendHoldsAndTellsWhenItWent() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "GetDraft": return .json(J.draft("d1", revision: 3, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        case "SendDraft": return .json(J.submission(id: 6, draft: "d1", due: 1_796_000_010_000))
        case "UndoSend": return .json(J.draft("d1", revision: 4, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    let log = ChangeLog()
    await log.follow(live)
    let draft = UIDraft(id: UIDraftID("d1"), accountID: UIAccountID("work"), fromName: "Work", fromAddress: "work@mail.example",
                        to: ["ana@x.example"], subject: "Plans", body: "Hi")
    let hold = try await live.send(draft)
    #expect(hold == OutgoingHold(id: OutgoingID("sub:6"), until: Date(ms: 1_796_000_010_000), subject: "Plans"))
    // Unchanged since the Mac's copy: nothing saved, sent at its revision.
    #expect(mac.commands("SaveDraftParts").isEmpty)
    #expect(mac.commands("SendDraft").first?["revision"] == .int(3))
    #expect(await eventually { await live.streamState == .up })
    mac.push(#"{"type":"outgoing","change":{"id":6,"account":"work","state":"accepted","filing":"none","progress":null}}"#)
    #expect(await eventually { await log.contains(.sent(OutgoingID("sub:6"))) })

    let second = try await live.send(draft)
    let back = try await live.undoSend(second.id)
    #expect(back.id == UIDraftID("d1") && back.subject == "Plans")
    #expect(mac.commands("UndoSend").last == .int(6))
    await log.stop()
    await live.close()
}

@Test func replyBeginsFromTheNewestMessageNotMine() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1"), J.message("m2", fromMe: true)]))
        case "BeginDraft": return .json(J.draft("d5", revision: 1, mode: "Reply", thread: "t1"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    let d = try await live.newDraft(.reply(t1))
    let begin = try unwrap(mac.commands("BeginDraft").first)
    #expect(begin["mode"] == .string("Reply"))
    #expect(begin["parent"] == .string("m1"))
    #expect(begin["account"] == .string("work"))
    #expect(d.replyTo == t1)
}

@Test func discardAndItsUndo() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "GetDraft": return .json(J.draft("d1", revision: 3, subject: "Plans"))
        case "DiscardDraft": return .json(J.answer("Removed"))
        case "UndoDiscardDraft": return .json(J.draft("d1", revision: 4, subject: "Plans"))
        case "SaveDraftParts": return .json(J.draft("d1", revision: 5, subject: "Plans"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    try await live.discardDraft(UIDraftID("d1"))
    #expect(mac.commands("DiscardDraft").first?["revision"] == .int(3))
    let draft = UIDraft(id: UIDraftID("d1"), accountID: UIAccountID("work"), fromName: "", fromAddress: "", subject: "Plans")
    _ = try await live.saveDraft(draft)
    #expect(mac.commands("UndoDiscardDraft").first?["revision"] == .int(3))
}

// MARK: Helpers

/// The directory's revision for the stale test (a handler is @Sendable).
final class RevisionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 10
    func set(_ v: UInt64) { lock.withLock { value = v } }
    func get() -> UInt64 { lock.withLock { value } }
}

extension Conversation {
    var toLineIsMe: Bool { messages.first?.toLine == "to me" }
}
