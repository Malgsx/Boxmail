import Foundation
import Testing
@testable import InboxAPI

/// Encodes commands and compares them with the request bodies in api.md ("A first client").
@Suite struct CommandEncodingTests {
    let key = ConversationKey(account: "alpha", id: "alpha:g:t:1a2258345d000013")
    let draft: DraftID = "9fd59d86-5c8a-4cc6-8d0a-27dd5f834dd5"

    @Test func directory() throws {
        #expect(try encodeJSON(.directory) == Fixture.json("command_directory.json"))
    }

    @Test func view() throws {
        let q = ViewQuery(preset: .runway, route: Route(scope: .mailbox("alpha:g:l:INBOX")), epoch: 0, after: nil, limit: 20, atRevision: nil)
        #expect(try encodeJSON(.view(q)) == Fixture.json("command_view.json"))
    }

    @Test func hydrate() throws {
        #expect(try encodeJSON(.hydrate(key, message: "alpha:g:m:1a2258345d000013")) == Fixture.json("command_hydrate.json"))
    }

    @Test func readerWithBodies() throws {
        #expect(try encodeJSON(.readerWithBodies(key)) == Fixture.json("command_reader_with_bodies.json"))
    }

    @Test func submitMailArchive() throws {
        let cmd = Command.submitMail(key, scope: "alpha:g:l:INBOX", revision: 30, action: .archive)
        #expect(try encodeJSON(cmd) == Fixture.json("command_submit_mail.json"))
    }

    @Test func undoMail() throws {
        #expect(try encodeJSON(.undoMail(3)) == Fixture.json("command_undo_mail.json"))
    }

    @Test func beginDraft() throws {
        // `id` is left out when nil (serde skip_serializing_if), as in the doc.
        #expect(try encodeJSON(.beginDraft(account: "alpha", mode: .new)) == Fixture.json("command_begin_draft.json"))
    }

    @Test func saveDraft() throws {
        let fields = DraftFields(to: ["beta@inbox-fixture.invalid"], subject: "From the phone",
                                 body: "Sent from the Night Docs phone against the stand-in.\n")
        #expect(try encodeJSON(.saveDraft(id: draft, revision: 1, fields: fields)) == Fixture.json("command_save_draft.json"))
    }

    @Test func sendDraft() throws {
        #expect(try encodeJSON(.sendDraft(draft, revision: 2)) == Fixture.json("command_send_draft.json"))
    }

    @Test func newMail() throws {
        #expect(try encodeJSON(.newMail(after: 15, limit: 100)) == Fixture.json("command_new_mail.json"))
    }

    @Test func searchMail() throws {
        #expect(try encodeJSON(.searchMail(text: "fixture", scope: .live, limit: 10)) == Fixture.json("command_search_mail.json"))
    }

    /// The other action shapes the doc lists for SubmitMail.
    @Test func mailActions() throws {
        func action(_ a: MailAction) throws -> JSONValue {
            try encodeJSON(.submitMail(key, scope: "s", revision: 1, action: a))["command"]?["SubmitMail"]?["action"] ?? .null
        }
        #expect(try action(.read(true)) == j(#"{"Read":true}"#))
        #expect(try action(.trash) == .string("Trash"))
        #expect(try action(.star(true)) == j(#"{"Star":true}"#))
        #expect(try action(.spam(false)) == j(#"{"Spam":false}"#))
        #expect(try action(.label(collection: "alpha:g:l:Label_7", apply: true)) == j(#"{"Label":{"collection":"alpha:g:l:Label_7","apply":true}}"#))
        #expect(try action(.move(collection: "alpha:g:l:Label_7")) == j(#"{"Move":{"collection":"alpha:g:l:Label_7"}}"#))
    }

    @Test func attachBytesIsPaddedBase64() throws {
        let cmd = Command.attachBytes(draft: draft, name: "a.txt", mime: "text/plain", bytes: Data("hi!!".utf8), id: "f1")
        let expected = j(#"{"command":{"AttachBytes":{"draft":"9fd59d86-5c8a-4cc6-8d0a-27dd5f834dd5","name":"a.txt","mime":"text/plain","bytes":"aGkhIQ==","id":"f1"}}}"#)
        #expect(try encodeJSON(cmd) == expected)
    }

    @Test func newtypeAndOptionalVariants() throws {
        #expect(try encodeJSON(.checkNow(nil)) == j(#"{"command":{"CheckNow":null}}"#))
        #expect(try encodeJSON(.renameAccount(AccountID("work"), name: "Office")) == j(#"{"command":{"RenameAccount":{"account":"work","name":"Office"}}}"#))
        #expect(try encodeJSON(.getDraft(draft)) == j(#"{"command":{"GetDraft":"9fd59d86-5c8a-4cc6-8d0a-27dd5f834dd5"}}"#))
        #expect(try encodeJSON(.undoSend(6)) == j(#"{"command":{"UndoSend":6}}"#))
        #expect(try encodeJSON(.unsnooze(key)) == j(#"{"command":{"Unsnooze":{"account":"alpha","id":"alpha:g:t:1a2258345d000013"}}}"#))
        #expect(try encodeJSON(.raw(name: "Mesh", data: nil)) == j(#"{"command":"Mesh"}"#))
        let act = Command.act(.thread(key), view: ViewQuery(), revision: 3, edit: .read(false))
        let enc = try encodeJSON(act)
        #expect(enc["command"]?["Act"]?["target"]?["Thread"]?["id"] == .string("alpha:g:t:1a2258345d000013"))
        #expect(enc["command"]?["Act"]?["edit"] == j(#"{"Read":false}"#))
    }

    @Test func envelopeFields() throws {
        let body = try JSONValue.parse(InboxClient.encodeBody(.directory, at: "s_4f2a9c1e0b7d6a33", key: "intent-1"))
        #expect(body == j(#"{"command":"Directory","at":"s_4f2a9c1e0b7d6a33","key":"intent-1"}"#))
    }

    @Test func viewLimitIsClamped() {
        #expect(ViewQuery(limit: 0).limit == 1)
        #expect(ViewQuery(limit: 500).limit == 100)
    }

    @Test func oversizeBodyIsRefusedBeforeSending() {
        let big = Data(count: InboxLimits.frameLimit)
        #expect {
            try InboxClient.encodeBody(.attachBytes(draft: "d", name: "n", mime: "m", bytes: big))
        } throws: { error in
            if case InboxError.requestTooLarge(_, let limit) = error { return limit == InboxLimits.frameLimit }
            return false
        }
    }
}
