import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// Adding files to a draft over LiveMailService, against a scripted Mac: what goes on the wire,
/// what the revisions are after, and what a refusal reads as. The live run (AttachLiveTests) is
/// the same path against a real service.

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])

@Test func draftAttachmentsMapToTheScreensValues() throws {
    let files = [J.file("f1", "picture.png", 3), J.file("f2", "résumé notes_1.txt", 12, mime: "text/plain")]
    guard case .draft(let d) = try Fixture.answer(json: J.draft("d1", revision: 2, files: files)) else {
        throw TestFailure(description: "draft")
    }
    let ui = LiveMap.draft(d, account: nil)
    #expect(ui.attachments == [DraftFile(id: "f1", name: "picture.png", byteCount: 3),
                               DraftFile(id: "f2", name: "résumé notes_1.txt", byteCount: 12)])
    // A draft with a file and nothing typed is not empty: the sheet keeps it and saves it.
    #expect(!ui.isEmpty)
    #expect(Draft(id: UIDraftID("x"), accountID: UIAccountID("work"), fromName: "", fromAddress: "").isEmpty)
}

@Test func theScreenLimitIsTheProtocolsLimit() {
    // The sheet's guard must be the client's, or a file in between is refused only after the text
    // behind it has been saved.
    #expect(AttachLimit.maxBytes == Int(InboxLimits.maxAttachBytes))
    #expect(AttachLimit.maxBytes == (InboxLimits.frameLimit - InboxLimits.attachEnvelopeAllowance) / 4 * 3)
}

@Test func attachSavesTypedTextThenTheFileAndKeepsTheNewRevision() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts":
            return .json(J.draft("d1", revision: 2, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        case "AttachBytes":
            return .json(J.attached(J.file("f1", "picture.png", png.count),
                                    draft: J.draftObject("d1", revision: 3, to: ["ana@x.example"], subject: "Plans",
                                                         body: "Hi", files: [J.file("f1", "picture.png", png.count)])))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    draft.to = ["ana@x.example"]
    draft.subject = "Plans"
    draft.body = "Hi"

    let after = try await live.attach(to: draft, name: "picture.png", mime: "image/png", data: png)
    #expect(after.attachments == [DraftFile(id: "f1", name: "picture.png", byteCount: png.count)])

    // What was typed went first, at the draft's revision.
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(1)])
    let attach = try unwrap(mac.commands("AttachBytes").first)
    #expect(attach["draft"] == .string("d1"))
    #expect(attach["name"] == .string("picture.png"))
    #expect(attach["mime"] == .string("image/png"))
    #expect(attach["bytes"] == .string(png.base64EncodedString()))
    // The file's id is the client's own uuid: upstream parses it (carry.rs attach_bytes_as).
    let file = try unwrap(attach["id"]?.stringValue)
    #expect(UUID(uuidString: file) != nil)

    // A save after attaching is at the revision Attached gave, not the one before the file.
    draft.attachments = after.attachments
    draft.body = "Hi again"
    _ = try await live.saveDraft(draft)
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(1), .int(3)])
}

@Test func attachWithNothingNewSendsNoSave() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "GetDraft": return .json(J.draft("d1", revision: 1))
        case "AttachBytes":
            return .json(J.attached(J.file("f1", "note.txt", 2),
                                    draft: J.draftObject("d1", revision: 2, files: [J.file("f1", "note.txt", 2)])))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    let draft = try await live.newDraft(.new)
    // AttachBytes carries no revision (upstream command.rs): the draft needn't be saved first.
    let after = try await live.attach(to: draft, name: "note.txt", mime: "text/plain", data: Data("hi".utf8))
    #expect(after.attachments.map(\.name) == ["note.txt"])
    #expect(mac.commands("SaveDraftParts").isEmpty)
    #expect(mac.commands("GetDraft").count == 1)
    #expect(mac.commands("AttachBytes").count == 1)
}

@Test func overLimitIsRefusedBeforeAnythingIsSent() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    let draft = try await live.newDraft(.new)
    var tooBig = Data(count: AttachLimit.maxBytes + 1)
    tooBig[0] = 1
    do {
        _ = try await live.attach(to: draft, name: "big.bin", mime: "application/octet-stream", data: tooBig)
        Issue.record("expected the file to be refused")
    } catch let e as MailError {
        #expect(e.message == AttachLimit.tooBig)
    }
    // Only the draft's beginning (and the directory it is picked from): no save, no bytes.
    let writes = mac.sent.compactMap(\.name).filter { $0 == "SaveDraftParts" || $0 == "AttachBytes" }
    #expect(writes.isEmpty)
}

@Test func attachWhenTheMacChangedTheDraftIsRefusedAndNothingIsAttached() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts": return .json(J.fault("Stale"))
        case "GetDraft":
            return .json(J.draft("d1", revision: 5, to: ["someone@x.example"], subject: "Edited on the Mac", body: "Theirs"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    draft.subject = "Plans"
    draft.body = "Mine"
    do {
        _ = try await live.attach(to: draft, name: "picture.png", mime: "image/png", data: png)
        Issue.record("expected a conflict")
    } catch let e as MailError {
        #expect(e.message.contains("changed on your Mac"))
    }
    #expect(mac.commands("AttachBytes").isEmpty)
    #expect(mac.commands("SaveDraftParts").count == 1)
}

@Test func attachAfterTheMacOnlyAddedAFileMovesToTheNewRevision() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts":
            if command["revision"] == .int(1) { return .json(J.fault("Stale")) }
            return .json(J.draft("d1", revision: (command["revision"]?.intValue ?? 0) + 1))
        case "GetDraft":
            // The Mac attached a file; the fields are still what this phone has.
            return .json(J.draft("d1", revision: 5, to: ["ana@x.example"], subject: "Plans", body: "Hi",
                                 files: [J.file("f0", "theirs.png", 9)]))
        case "AttachBytes":
            return .json(J.attached(J.file("f1", "mine.png", png.count),
                                    draft: J.draftObject("d1", revision: 6, to: ["ana@x.example"], subject: "Plans", body: "Hi",
                                                         files: [J.file("f0", "theirs.png", 9),
                                                                 J.file("f1", "mine.png", png.count)])))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    draft.to = ["ana@x.example"]
    draft.subject = "Plans"
    draft.body = "Hi"
    let after = try await live.attach(to: draft, name: "mine.png", mime: "image/png", data: png)
    #expect(after.attachments.map(\.name) == ["theirs.png", "mine.png"])
    // A stale save with nothing new in it isn't sent again; the attach is at the current draft.
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(1)])
    #expect(mac.commands("AttachBytes").first?["draft"] == .string("d1"))
    // The memo now holds the Attached answer's revision.
    draft.body = "Hi again"
    _ = try await live.saveDraft(draft)
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(1), .int(6)])
}

@Test func removeAttachmentKeepsTheNewRevisionAndReadsRefusals() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "GetDraft":
            return .json(J.draft("d1", revision: 7, files: [J.file("f0", "a.png", 1), J.file("f1", "b.png", 2)]))
        case "RemoveAttachment":
            if command["id"] == .string("gone") { return .json(J.fault("Invalid")) }
            return .json(J.draft("d1", revision: 8, files: [J.file("f0", "a.png", 1)]))
        case "SaveDraftParts":
            return .json(J.draft("d1", revision: (command["revision"]?.intValue ?? 0) + 1))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.draft(UIDraftID("d1"))
    #expect(draft.attachments.map(\.id) == ["f0", "f1"])
    let after = try await live.removeAttachment("f1", from: draft)
    #expect(after.attachments == [DraftFile(id: "f0", name: "a.png", byteCount: 1)])
    #expect(mac.commands("RemoveAttachment").last?["draft"] == .string("d1"))
    #expect(mac.commands("RemoveAttachment").last?["id"] == .string("f1"))
    // The removal gave a new revision: the next save is at it.
    draft.attachments = after.attachments
    draft.body = "Hi"
    _ = try await live.saveDraft(draft)
    #expect(mac.commands("SaveDraftParts").map { $0["revision"] } == [.int(8)])

    // An id the Mac doesn't know is a refusal, not a silent success.
    do {
        _ = try await live.removeAttachment("gone", from: draft)
        Issue.record("expected the Mac to refuse")
    } catch let e as MailError {
        #expect(e.message == LiveMap.faultSentence(.invalid))
    }
}
