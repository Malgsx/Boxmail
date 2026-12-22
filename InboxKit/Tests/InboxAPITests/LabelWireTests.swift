import Foundation
import Testing
@testable import InboxAPI

/// The label commands, the `Label` answer and the spam and label mail actions, as upstream's
/// inbox-api (command.rs `CreateLabel`, `RenameLabel`, `DeleteLabel`, `UndoLabel`; answer.rs
/// `Label { undo, label }`; mail.rs `MailAction::Spam`, `MailAction::Label`) puts them on the wire.
@Suite struct LabelWireTests {
    let key = ConversationKey(account: "alpha", id: "alpha:g:t:1a2258345d000013")

    @Test func nestingPreference() throws {
        #expect(try encodeJSON(.nestedFolders(enabled: nil)) == j(#"{"command":{"NestedFolders":{}}}"#))
        #expect(try encodeJSON(.nestedFolders(enabled: false)) == j(#"{"command":{"NestedFolders":{"enabled":false}}}"#))
    }

    @Test func createLabel() throws {
        #expect(try encodeJSON(.createLabel(account: "alpha", name: "Projects/2027"))
            == j(#"{"command":{"CreateLabel":{"account":"alpha","name":"Projects/2027"}}}"#))
    }

    @Test func renameLabel() throws {
        #expect(try encodeJSON(.renameLabel(account: "alpha", label: "alpha:g:l:Label_7", name: "Trips"))
            == j(#"{"command":{"RenameLabel":{"account":"alpha","label":"alpha:g:l:Label_7","name":"Trips"}}}"#))
    }

    @Test func deleteLabel() throws {
        #expect(try encodeJSON(.deleteLabel(account: "alpha", label: "alpha:g:l:Label_7"))
            == j(#"{"command":{"DeleteLabel":{"account":"alpha","label":"alpha:g:l:Label_7"}}}"#))
    }

    @Test func undoLabel() throws {
        #expect(try encodeJSON(.undoLabel(12)) == j(#"{"command":{"UndoLabel":12}}"#))
    }

    @Test func spamAndNotSpam() throws {
        let on = Command.submitMail(key, scope: "alpha:g:l:INBOX", revision: 4, action: .spam(true))
        #expect(try encodeJSON(on)["command"]?["SubmitMail"]?["action"] == j(#"{"Spam":true}"#))
        let off = Command.submitMail(key, scope: "@junk", revision: 4, action: .spam(false))
        #expect(try encodeJSON(off)["command"]?["SubmitMail"]?["action"] == j(#"{"Spam":false}"#))
    }

    @Test func labelOnAndOff() throws {
        let on = Command.submitMail(key, scope: "alpha:g:l:INBOX", revision: 4, action: .label(collection: "alpha:g:l:Label_7", apply: true))
        #expect(try encodeJSON(on)["command"]?["SubmitMail"]?["action"] == j(#"{"Label":{"collection":"alpha:g:l:Label_7","apply":true}}"#))
        let off = Command.submitMail(key, scope: "alpha:g:l:INBOX", revision: 4, action: .label(collection: "alpha:g:l:Label_7", apply: false))
        #expect(try encodeJSON(off)["command"]?["SubmitMail"]?["action"] == j(#"{"Label":{"collection":"alpha:g:l:Label_7","apply":false}}"#))
    }

    @Test func labelAnswerDecodes() throws {
        let a = try InboxClient.answer(from: Data(#"{"answer":{"Label":{"undo":12,"label":"alpha:g:l:Label_9"}}}"#),
                                       head: HTTPResponseHead(status: 200))
        #expect(a == .label(undo: 12, label: "alpha:g:l:Label_9"))
        #expect(a.name == "Label")
    }

    @Test func labelExistsFaultDecodes() throws {
        let body = #"{"fault":{"Provider":{"kind":"Refused","status":409,"reason":"labelExists","domain":"imap","retry_after":null}}}"#
        do {
            _ = try InboxClient.answer(from: Data(body), head: HTTPResponseHead(status: 200))
            Issue.record("expected a fault")
        } catch InboxError.fault(.provider(let p)) {
            #expect(p.reason == "labelExists")
            #expect(p.status == 409)
            #expect(p.kind == .refused)
        }
    }

    @Test func clientCreatesUndoesAndRefusesOtherAnswers() async throws {
        let stub = StubTransport([
            .data(200, Data(#"{"answer":{"Label":{"undo":3,"label":"alpha:g:l:Label_10"}}}"#)),
            .data(200, Data(#"{"answer":{"Label":{"undo":3,"label":"alpha:g:l:Label_10"}}}"#)),
            .data(200, Data(#"{"answer":"Configured"}"#)),
        ])
        let c = client(stub)
        let made = try await c.createLabel(account: "alpha", name: "Projects")
        #expect(made.undo == 3)
        #expect(made.label == "alpha:g:l:Label_10")
        _ = try await c.undoLabel(3)
        // Anything but Label is not taken for one.
        await #expect(throws: InboxError.self) { _ = try await c.deleteLabel(account: "alpha", label: "alpha:g:l:Label_10") }
        let names = stub.recorded.compactMap { r -> String? in
            guard let body = r.httpBody, let v = try? JSONValue.parse(body), case .object(let o)? = v["command"] else { return nil }
            return o.keys.first
        }
        #expect(names == ["CreateLabel", "UndoLabel", "DeleteLabel"])
    }
}