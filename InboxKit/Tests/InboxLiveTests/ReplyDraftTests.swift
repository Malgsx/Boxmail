import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// A reply draft from the Mac, as the engine makes it, shown with the words apart from the
/// quote and saved by parts, so what goes is the words, a blank line, the quote, once.
private let quote = "On Mon, 30 Nov 2026 11:41:40 -0500, Sender Name <sender@example.com> wrote:\n> Hi\n>\n> ————————\n> Sender Name\n"

private func draftJSON(_ id: String, revision: Int, body: String, quote: String, mode: String = "Reply",
                       from: String = "work@mail.example", attachments: [[String: Any]] = []) throws -> String {
    let object: [String: Any] = [
        "server": "Local", "quote": quote, "from": from, "id": id, "account": "work", "revision": revision,
        "mode": mode, "fields": ["to": ["Sender Name <sender@example.com>"], "cc": [], "bcc": [], "subject": "Re: Hello", "body": body],
        "thread": "t1", "parent_id": "m1@x", "refs": [], "attachments": attachments,
    ]
    let data = try JSONSerialization.data(withJSONObject: ["answer": ["Draft": object]])
    return String(decoding: data, as: UTF8.self)
}

private let t1 = LiveID.conversation(WireKey(account: "work", id: "t1"))

@Test func anIMAPReplyDraftShowsAnEmptyMessageAboveItsQuote() throws {
    // As on the phone: the text holds the attribution and the quoted lines; nothing recorded apart.
    guard case .draft(let d) = try Fixture.answer(json: try draftJSON("d1", revision: 1, body: quote, quote: "")) else {
        throw TestFailure(description: "draft")
    }
    let ui = LiveMap.draft(d, account: nil)
    #expect(ui.body == "")
    #expect(ui.quoted == quote)
    // The engine's own shape, quote recorded.
    guard case .draft(let e) = try Fixture.answer(json: try draftJSON("d1", revision: 1, body: "\n\n" + quote, quote: quote)) else {
        throw TestFailure(description: "draft")
    }
    #expect(LiveMap.draft(e, account: nil).body == "")
    #expect(LiveMap.draft(e, account: nil).quoted == quote)
}

@Test func aReplySavesItsWordsAndQuoteApartAndReopensTheSame() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1")]))
        case "BeginDraft": return .json((try? draftJSON("d1", revision: 1, body: quote, quote: "")) ?? "")
        case "SaveDraftParts":
            // set_parts: the words, a blank line, the quote.
            let words = command["fields"]?["body"]?.stringValue ?? ""
            let q = command["quote"]?.stringValue ?? ""
            let body = q.isEmpty ? words : words + "\n\n" + q
            return .json((try? draftJSON("d1", revision: Int(command["revision"]?.intValue ?? 1) + 1, body: body, quote: q)) ?? "")
        case "GetDraft": return .json((try? draftJSON("d1", revision: 2, body: "Thanks!\n\n" + quote, quote: quote)) ?? "")
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.reply(t1))
    #expect(draft.body == "" && draft.quoted == quote)
    draft.body = "Thanks!"
    let saved = try await live.saveDraft(draft)
    let sent = try unwrap(mac.commands("SaveDraftParts").first)
    #expect(sent["fields"]?["body"] == .string("Thanks!"))
    #expect(sent["quote"] == .string(quote))
    #expect(mac.commands("SaveDraft").isEmpty)
    // What the Mac now holds is the words then the quote, once; shown apart again.
    #expect(saved.body == "Thanks!" && saved.quoted == quote)
    #expect(saved.messageText == "Thanks!\n\n" + quote)
    let reopened = try await live.draft(UIDraftID("d1"))
    #expect(reopened.body == "Thanks!" && reopened.quoted == quote)
}

@Test func aQuotedReplyStaleSendRetriesWhenUnchangedOnTheMac() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1")]))
        case "BeginDraft": return .json((try? draftJSON("d1", revision: 1, body: quote, quote: "")) ?? "")
        case "SaveDraftParts":
            return .json((try? draftJSON("d1", revision: 2, body: "Thanks!\n\n" + quote, quote: quote)) ?? "")
        case "SendDraft":
            if command["revision"] == .int(2) { return .json(J.fault("Stale")) }
            return .json(J.submission(id: 7, draft: "d1", due: 0))
        case "GetDraft":
            return .json((try? draftJSON("d1", revision: 3, body: "Thanks!\n\n" + quote, quote: quote)) ?? "")
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.reply(t1))
    draft.body = "Thanks!"
    draft = try await live.saveDraft(draft)
    #expect(draft.body == "Thanks!" && draft.quoted == quote)
    // Fast path: the words and quote saved above are sent from revision 2; Stale retries at 3.
    _ = try await live.send(draft)
    #expect(mac.commands("SaveDraftParts").count == 1)
    #expect(mac.commands("SendDraft").map { $0["revision"] } == [.int(2), .int(3)])
    #expect(mac.commands("GetDraft").count == 1)
}

@Test func aQuotedReplyStaleSendRefusesWhenItsWordsChangedOnTheMac() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1")]))
        case "BeginDraft": return .json((try? draftJSON("d1", revision: 1, body: quote, quote: "")) ?? "")
        case "SaveDraftParts":
            return .json((try? draftJSON("d1", revision: 2, body: "Thanks!\n\n" + quote, quote: quote)) ?? "")
        case "SendDraft": return .json(J.fault("Stale"))
        case "GetDraft":
            return .json((try? draftJSON("d1", revision: 3, body: "Edited on the Mac!\n\n" + quote, quote: quote)) ?? "")
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.reply(t1))
    draft.body = "Thanks!"
    draft = try await live.saveDraft(draft)
    do {
        _ = try await live.send(draft)
        Issue.record("expected a conflict")
    } catch let e as MailError {
        #expect(e.message == "This draft was changed on your Mac. Open it again to see what's there.")
    }
    #expect(mac.commands("SaveDraftParts").count == 1)
    #expect(mac.commands("SendDraft").count == 1)
    #expect(mac.commands("GetDraft").count == 1)
}

@Test func aQuotedReplyStaleSendRefusesWhenItsQuoteChangedOnTheMac() async throws {
    let otherQuote = "On Tue, 1 Dec 2026 09:00:00 -0500, Someone Else <other@example.com> wrote:\n> Different\n"
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1")]))
        case "BeginDraft": return .json((try? draftJSON("d1", revision: 1, body: quote, quote: "")) ?? "")
        case "SaveDraftParts":
            return .json((try? draftJSON("d1", revision: 2, body: "Thanks!\n\n" + quote, quote: quote)) ?? "")
        case "SendDraft": return .json(J.fault("Stale"))
        case "GetDraft":
            return .json((try? draftJSON("d1", revision: 3, body: "Thanks!\n\n" + otherQuote, quote: otherQuote)) ?? "")
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.reply(t1))
    draft.body = "Thanks!"
    draft = try await live.saveDraft(draft)
    do {
        _ = try await live.send(draft)
        Issue.record("expected a conflict")
    } catch let e as MailError {
        #expect(e.message == "This draft was changed on your Mac. Open it again to see what's there.")
    }
    #expect(mac.commands("SaveDraftParts").count == 1)
    #expect(mac.commands("SendDraft").count == 1)
    #expect(mac.commands("GetDraft").count == 1)
}

@Test func aQuotedReplyStaleSendRefusesWhenFromOrAttachmentsChangedOnTheMac() async throws {
    let otherFrom = try draftJSON("d1", revision: 3, body: "Thanks!\n\n" + quote, quote: quote, from: "other@mail.example")
    let addedAttach = try draftJSON("d1", revision: 3, body: "Thanks!\n\n" + quote, quote: quote, attachments: [[
        "id": "a1", "name": "secret.pdf", "mime": "application/pdf", "size": 10, "blob": "b1", "sha256": "00", "taken_ms": 1, "state": "Ready",
    ]])
    for changed in [otherFrom, addedAttach] {
        let mac = FakeMac { name, command, _ in
            switch name {
            case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1")]))
            case "BeginDraft": return .json((try? draftJSON("d1", revision: 1, body: quote, quote: "")) ?? "")
            case "SaveDraftParts":
                return .json((try? draftJSON("d1", revision: 2, body: "Thanks!\n\n" + quote, quote: quote)) ?? "")
            case "SendDraft": return .json(J.fault("Stale"))
            case "GetDraft": return .json(changed)
            default: return standard(name, command)
            }
        }
        let live = service(mac)
        var draft = try await live.newDraft(.reply(t1))
        draft.body = "Thanks!"
        draft = try await live.saveDraft(draft)
        do {
            _ = try await live.send(draft)
            Issue.record("expected a conflict")
        } catch let e as MailError {
            #expect(e.message == "This draft was changed on your Mac. Open it again to see what's there.")
        }
        #expect(mac.commands("SendDraft").count == 1)
    }
}
