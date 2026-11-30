import Foundation
import Testing
@testable import InboxUI

/// The compose sheet's side of files: what it asks the service for, what it shows when that fails,
/// and that the save after an attach still carries the files.

/// A service that records what it was asked, and answers as the test says.
final class StubMailService: MailService, @unchecked Sendable {
    struct Attached: Sendable {
        let draft: Draft
        let name: String
        let mime: String
        let data: Data
    }

    private let lock = NSLock()
    private var _attached: [Attached] = []
    private var _saved: [Draft] = []
    private var _removed: [String] = []

    var attachHandler: @Sendable (Draft) throws -> Draft = { $0 }
    var saveHandler: @Sendable (Draft) -> Draft = { $0 }
    var removeHandler: @Sendable (Draft, String) throws -> Draft = { draft, id in
        var d = draft
        d.attachments.removeAll { $0.id == id }
        return d
    }

    var attached: [Attached] { lock.withLock { _attached } }
    var saved: [Draft] { lock.withLock { _saved } }
    var removed: [String] { lock.withLock { _removed } }

    func directory() async throws -> MailDirectory { throw MailError("unused") }
    func connection() async -> ConnectionState { ConnectionState(macName: nil, status: .notPaired) }
    func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> ListPage {
        throw MailError("unused")
    }
    func conversation(_ id: ConversationID) async throws -> Conversation { throw MailError("unused") }
    func reloadBody(_ message: MessageID, in conversation: ConversationID) async throws -> MessageBody {
        throw MailError("unused")
    }
    func setRead(_ ids: [ConversationID], read: Bool) async throws {}
    func setStarred(_ id: ConversationID, starred: Bool) async throws {}
    func archive(_ id: ConversationID) async throws -> UndoToken { throw MailError("unused") }
    func trash(_ id: ConversationID) async throws -> UndoToken { throw MailError("unused") }
    func undo(_ token: UndoToken) async throws {}
    func search(_ query: String, limit: Int) async throws -> [ListRow] { [] }
    func newDraft(_ kind: DraftKind) async throws -> Draft { throw MailError("unused") }
    func draft(_ id: DraftID) async throws -> Draft { throw MailError("unused") }
    func discardDraft(_ id: DraftID) async throws {}

    func saveDraft(_ draft: Draft) async throws -> Draft {
        lock.withLock { _saved.append(draft) }
        return saveHandler(draft)
    }

    func attach(to draft: Draft, name: String, mime: String, data: Data) async throws -> Draft {
        lock.withLock { _attached.append(Attached(draft: draft, name: name, mime: mime, data: data)) }
        return try attachHandler(draft)
    }

    func removeAttachment(_ id: String, from draft: Draft) async throws -> Draft {
        lock.withLock { _removed.append(id) }
        return try removeHandler(draft, id)
    }

    func send(_ draft: Draft) async throws -> OutgoingHold { throw MailError("unused") }
    func undoSend(_ id: OutgoingID) async throws -> Draft { throw MailError("unused") }

    func changes() async -> AsyncStream<MailChange> {
        AsyncStream { $0.finish() }
    }
}

private func draft(_ subject: String = "", _ body: String = "") -> Draft {
    Draft(id: DraftID("d1"), accountID: AccountID("work"), fromName: "Work", fromAddress: "work@mail.example",
          subject: subject, body: body)
}

@Suite struct ComposeAttachTests {
    @Test @MainActor func attachingSavesWhatWasTypedAndShowsTheFile() async throws {
        let service = StubMailService()
        service.attachHandler = { draft in
            var d = draft
            d.attachments = [DraftFile(id: "f1", name: "picture.png", byteCount: 4)]
            return d
        }
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        model.subject = "Plans"
        model.body = "Hi"
        await model.attach(name: "picture.png", mime: "image/png", data: Data([1, 2, 3, 4]))

        #expect(model.error == nil)
        #expect(model.draft.attachments == [DraftFile(id: "f1", name: "picture.png", byteCount: 4)])
        #expect(model.saveState == .saved)
        #expect(model.statusLine == Words.draftSaved)
        let sent = try #require(service.attached.first)
        #expect(sent.name == "picture.png" && sent.mime == "image/png" && sent.data.count == 4)
        // The typed text goes with it rather than only in the model.
        #expect(sent.draft.subject == "Plans" && sent.draft.body == "Hi")
    }

    @Test @MainActor func overLimitIsRefusedWithoutCallingTheService() async throws {
        let service = StubMailService()
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        var tooBig = Data(count: AttachLimit.maxBytes + 1)
        tooBig[0] = 1
        await model.attach(name: "big.bin", mime: "application/octet-stream", data: tooBig)
        #expect(model.error == AttachLimit.tooBig)
        #expect(model.draft.attachments.isEmpty)
        #expect(service.attached.isEmpty)
    }

    @Test @MainActor func aRefusalIsShownAsItsSentenceAndLeavesNoFile() async throws {
        let service = StubMailService()
        service.attachHandler = { _ in throw MailError("That file was refused.") }
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        await model.attach(name: "a.png", mime: "image/png", data: Data([1]))
        #expect(model.error == "That file was refused.")
        #expect(model.draft.attachments.isEmpty)
    }

    @Test @MainActor func removingShowsWhatIsLeft() async throws {
        let service = StubMailService()
        service.attachHandler = { draft in
            var d = draft
            d.attachments = [DraftFile(id: "f1", name: "a.png", byteCount: 1),
                             DraftFile(id: "f2", name: "b.txt", byteCount: 2)]
            return d
        }
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        await model.attach(name: "a.png", mime: "image/png", data: Data([1]))
        await model.removeAttachment("f1")
        #expect(model.draft.attachments.map(\.id) == ["f2"])
        #expect(service.removed == ["f1"])
        #expect(model.error == nil)
    }

    @Test @MainActor func aRefusedRemovalIsShownAndTheFileStays() async throws {
        let service = StubMailService()
        service.attachHandler = { draft in
            var d = draft
            d.attachments = [DraftFile(id: "f1", name: "a.png", byteCount: 1)]
            return d
        }
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        await model.attach(name: "a.png", mime: "image/png", data: Data([1]))
        service.removeHandler = { _, _ in throw MailError("Can't remove that.") }
        await model.removeAttachment("f1")
        #expect(model.error == "That file couldn't be removed. Try again.")
        #expect(model.draft.attachments.map(\.id) == ["f1"])
    }

    @Test @MainActor func theSaveAfterAnAttachStillCarriesTheFiles() async throws {
        let service = StubMailService()
        service.attachHandler = { draft in
            var d = draft
            d.attachments = [DraftFile(id: "f1", name: "a.png", byteCount: 1)]
            return d
        }
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        await model.attach(name: "a.png", mime: "image/png", data: Data([1]))
        model.body = "Hi again"
        await model.saveNow()
        let saved = try #require(service.saved.last)
        #expect(saved.body == "Hi again")
        #expect(saved.attachments.map(\.id) == ["f1"])
    }

    @Test @MainActor func aDraftWithOnlyAFileIsNotEmptyAndSaves() async throws {
        let service = StubMailService()
        service.attachHandler = { draft in
            var d = draft
            d.attachments = [DraftFile(id: "f1", name: "a.png", byteCount: 1)]
            return d
        }
        let model = ComposeModel(draft: draft(), service: service, parent: nil, saveDelay: .seconds(60))
        #expect(model.draft.isEmpty)
        await model.attach(name: "a.png", mime: "image/png", data: Data([1]))
        #expect(!model.draft.isEmpty)
        await model.saveNow()
        #expect(service.saved.last?.attachments.map(\.id) == ["f1"])
        #expect(model.saveState == .saved)
    }
}
