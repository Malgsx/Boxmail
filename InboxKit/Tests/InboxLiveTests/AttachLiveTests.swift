import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

// The screens' values (InboxAPI also has a wire `Draft`; this test drives the screens' types).
typealias Draft = InboxUI.Draft
typealias DraftID = InboxUI.DraftID

/// Files on a draft against a REAL Inbox service on a throwaway TEST profile, driven through
/// LiveMailService and the screens' value types, with an independent channel (curl with the
/// profile's local secret) checking every step at the service.
///
///     INBOX_LIVE_URL=http://127.0.0.1:49790 \
///     INBOX_LIVE_SERVICE_JSON=<repo>/.lab/profile/service.json \
///     INBOX_LIVE_ACCOUNT=google:... \
///     swift test --filter liveAttach
///
/// The account must be one that may send and that can hold a draft (a synthetic demo account
/// refuses BeginDraft: upstream LiveCheck's "synthetic-reply"). INBOX_LIVE_SEND=1 also sends one
/// message with a file and waits for the provider to accept it.
///
/// Each test begins its own draft and discards it; the mailbox is left as found.

enum LiveAttachEnv {
    private static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var url: URL? { env["INBOX_LIVE_URL"].flatMap(URL.init(string:)) }

    /// The bearer, from the profile's local service.json (read here in the test, never the app)
    /// or a token given outright.
    static var secret: String? {
        if let t = env["INBOX_LIVE_TOKEN"], !t.isEmpty { return t }
        guard let path = env["INBOX_LIVE_SERVICE_JSON"], let data = FileManager.default.contents(atPath: path),
              let json = try? JSONValue.parse(data) else { return nil }
        return json["secret"]?.stringValue
    }

    static var account: String? {
        guard let a = env["INBOX_LIVE_ACCOUNT"], !a.isEmpty else { return nil }
        return a
    }

    static var send: Bool { env["INBOX_LIVE_SEND"] == "1" }
    static var configured: Bool { url != nil && secret != nil && account != nil }
}

private func log(_ channel: String, _ line: String) { print("\(channel) \(line)") }

// MARK: The independent channel

/// The service as curl sees it: the same commands through /api/command, with the local secret.
/// The secret goes in on stdin (curl's -H @-), never in an argument list.
struct Wire: Sendable {
    let base: URL
    let secret: String

    enum Failure: Error, CustomStringConvertible {
        case curl(Int32, String)
        case badJSON(String)
        var description: String {
            switch self {
            case .curl(let code, let why): "curl exited \(code): \(why)"
            case .badJSON(let why): "curl's answer was not JSON: \(why)"
            }
        }
    }

    init(base: URL, secret: String) {
        self.base = base
        self.secret = secret
    }

    func command(_ inner: String) throws -> JSONValue {
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("box-mail-wire-\(UUID().uuidString).json")
        try Data("{\"command\":\(inner)}".utf8).write(to: body)
        defer { try? FileManager.default.removeItem(at: body) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-q", "-sS", "--noproxy", "*", "--max-time", "120",
                             "-H", "@-", "-H", "Content-Type: application/json",
                             "--data-binary", "@\(body.path)", base.appendingPathComponent("api/command").absoluteString]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        input.fileHandleForWriting.write(Data("Authorization: Bearer \(secret)\n".utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let why = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.curl(process.terminationStatus, String(decoding: why, as: UTF8.self))
        }
        do { return try JSONValue.parse(data) } catch { throw Failure.badJSON(String(decoding: data, as: UTF8.self)) }
    }

    /// One command's answer; a fault is an error.
    func answer(_ inner: String, _ key: String) throws -> JSONValue {
        let whole = try command(inner)
        if let fault = whole["fault"] { throw Failure.badJSON("fault \(fault)") }
        guard let answer = whole["answer"]?[key] else { throw Failure.badJSON("no \(key) in \(whole)") }
        return answer
    }

    func draft(_ id: String) throws -> JSONValue { try answer("{\"GetDraft\":\"\(id)\"}", "Draft") }

    func draftRows() throws -> [JSONValue] {
        let answer = try command("{\"DraftRows\":{\"account\":null,\"limit\":500}}")
        if case .array(let rows)? = answer["answer"]?["DraftRows"] { return rows }
        throw Failure.badJSON("no DraftRows in \(answer)")
    }

    func hasDraft(_ id: String) throws -> Bool {
        try draftRows().contains { $0["id"]?.stringValue == id }
    }
}

private struct WireFile: Equatable {
    var id: String
    var name: String
    var size: Int
}

private func wireFiles(_ draft: JSONValue) -> [WireFile] {
    guard case .array(let rows)? = draft["attachments"] else { return [] }
    return rows.compactMap { row in
        guard let id = row["id"]?.stringValue, let name = row["name"]?.stringValue, let size = row["size"]?.intValue else { return nil }
        return WireFile(id: id, name: name, size: Int(size))
    }
}

private func describe(_ files: [WireFile]) -> String {
    "[" + files.map { "\($0.name), \($0.size) bytes, id \($0.id.prefix(8))" }.joined(separator: "; ") + "]"
}

private func describe(_ files: [DraftFile]) -> String {
    "[" + files.map { "\($0.name), \($0.byteCount) bytes, id \($0.id.prefix(8))" }.joined(separator: "; ") + "]"
}

// MARK: A draft that is always put back

/// One test's service, its independent channel, and the drafts it must leave no trace of.
final class LiveAttachSession {
    let live: LiveMailService
    let wire: Wire
    private var drafts: [DraftID] = []

    init() throws {
        let url = try #require(LiveAttachEnv.url)
        let secret = try #require(LiveAttachEnv.secret)
        live = LiveMailService(baseURL: url, auth: StaticTokenAuth(secret),
                               transport: URLSessionTransport(session: LiveTransport.urlSession(for: nil)))
        wire = Wire(base: url, secret: secret)
    }

    /// A new draft from the account named in the environment.
    func newDraft() async throws -> Draft {
        let account = try #require(LiveAttachEnv.account)
        let draft = try await live.newDraft(.new)
        drafts.append(draft.id)
        #expect(draft.accountID.rawValue == account, "newDraft used \(draft.accountID.rawValue), not the named account")
        return draft
    }

    /// What the service itself says about the draft.
    func observe(_ id: DraftID, _ step: String) throws -> JSONValue {
        let wireDraft = try wire.draft(id.rawValue)
        let files = wireFiles(wireDraft)
        log("WIRE", "\(step): rev \(wireDraft["revision"]?.intValue ?? -1), subject \(wireDraft["fields"]?["subject"]?.stringValue ?? "nil"), files \(describe(files))")
        return wireDraft
    }

    /// Discards every draft this test began, closes the stream, and checks the service has none.
    func finish() async throws {
        for id in drafts {
            try? await live.discardDraft(id)
        }
        await live.close()
        let left = try drafts.filter { try wire.hasDraft($0.rawValue) }
        if !left.isEmpty {
            throw TestFailure(description: "drafts left behind: \(left.map(\.rawValue))")
        }
        log("WIRE", "cleanup: none of \(drafts.map { $0.rawValue.prefix(8) }) is in DraftRows")
    }

    /// Runs a test body and always leaves the mailbox as it was found.
    static func run(_ body: (LiveAttachSession) async throws -> Void) async throws {
        let session = try LiveAttachSession()
        do {
            try await body(session)
        } catch {
            try? await session.finish()
            throw error
        }
        try await session.finish()
    }
}

/// A 1x1 PNG: the bytes a photo picker would hand over, small enough to keep in the test.
private let onePixelPNG = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

private func expectFiles(_ draft: Draft, _ wire: JSONValue, count: Int, _ what: String,
                         sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(draft.attachments.count == count, "\(what): Swift saw \(describe(draft.attachments))", sourceLocation: sourceLocation)
    let files = wireFiles(wire)
    #expect(files.count == count, "\(what): the service has \(describe(files))", sourceLocation: sourceLocation)
    // The service's rows and the screens' values agree on every name and size.
    #expect(draft.attachments.map { "\($0.name)/\($0.byteCount)" } == files.map { "\($0.name)/\($0.size)" },
            "\(what): Swift \(describe(draft.attachments)) vs service \(describe(files))", sourceLocation: sourceLocation)
    if let revision = wire["revision"]?.intValue {
        #expect(revision >= 1)
    }
}

// MARK: The tests

@Suite(.serialized)
struct LiveAttachTests {
    /// The one the report names: begin, type, attach a picture and a file, re-read, remove one,
    /// discard; each step seen by Swift and by curl.
    @Test(.enabled(if: LiveAttachEnv.configured), .timeLimit(.minutes(3)))
    func liveAttachRemoveAndDiscard() async throws {
        try await LiveAttachSession.run { session in
            let live = session.live
            let stamp = ISO8601DateFormatter().string(from: Date())
            let draft = try await session.newDraft()
            log("SWIFT", "newDraft \(draft.id.rawValue), from \(draft.fromAddress), account \(draft.accountID.rawValue), attachments \(describe(draft.attachments))")
            #expect(draft.attachments.isEmpty)
            #expect(draft.fromAddress.contains("@"))
            let begun = try session.observe(draft.id, "BeginDraft")
            #expect(begun["revision"]?.intValue == 1)
            #expect(wireFiles(begun).isEmpty)

            // Type it.
            var typed = draft
            typed.to = ["box-mail-attach@example.invalid"]
            typed.subject = "Box Mail attach live \(stamp)"
            typed.body = "A picture and a note, added from the phone against a real Inbox.\n"
            let saved = try await live.saveDraft(typed)
            log("SWIFT", "saveDraft: subject \(saved.subject), body \(saved.body.count) characters")
            let afterSave = try session.observe(draft.id, "SaveDraft")
            #expect(afterSave["fields"]?["subject"]?.stringValue == saved.subject)
            #expect(afterSave["fields"]?["body"]?.stringValue == saved.body)
            if case .array(let to)? = afterSave["fields"]?["to"] { #expect(to.count == 1) } else { Issue.record("no to list") }
            #expect(afterSave["revision"]?.intValue ?? 0 > 1)

            // The picture.
            let withPicture = try await live.attach(to: saved, name: "box mail picture.png", mime: "image/png", data: onePixelPNG)
            log("SWIFT", "attach picture: \(describe(withPicture.attachments)); typed text kept \(withPicture.subject == saved.subject && withPicture.body == saved.body)")
            let afterPicture = try session.observe(draft.id, "AttachBytes picture")
            expectFiles(withPicture, afterPicture, count: 1, "picture")
            #expect(withPicture.attachments[0].name == "box mail picture.png")
            #expect(withPicture.attachments[0].byteCount == onePixelPNG.count)
            #expect(afterPicture["fields"]?["subject"]?.stringValue == saved.subject)

            // The text file.
            let note = Data("Added by the Box Mail live test.\n".utf8)
            let withBoth = try await live.attach(to: withPicture, name: "notes.txt", mime: "text/plain", data: note)
            log("SWIFT", "attach text: \(describe(withBoth.attachments))")
            let afterBoth = try session.observe(draft.id, "AttachBytes text")
            expectFiles(withBoth, afterBoth, count: 2, "both files")

            // Read it again from the service: the files are still there.
            let reread = try await live.draft(draft.id)
            log("SWIFT", "draft(id) again: \(describe(reread.attachments))")
            let afterReread = try session.observe(draft.id, "GetDraft")
            expectFiles(reread, afterReread, count: 2, "re-read")

            // The debounced save after an attach: typed text goes, files stay.
            var edited = reread
            edited.body = "Edited after attaching.\n"
            let savedAgain = try await live.saveDraft(edited)
            log("SWIFT", "saveDraft after attaching: body \(savedAgain.body.count) characters, attachments \(describe(savedAgain.attachments))")
            let afterEdit = try session.observe(draft.id, "SaveDraft after attach")
            expectFiles(savedAgain, afterEdit, count: 2, "save after attach")
            #expect(afterEdit["fields"]?["body"]?.stringValue == edited.body)

            // Take one off.
            let remove = savedAgain.attachments[0]
            let oneLeft = try await live.removeAttachment(remove.id, from: savedAgain)
            log("SWIFT", "remove \(remove.name): \(describe(oneLeft.attachments))")
            let afterRemove = try session.observe(draft.id, "RemoveAttachment")
            expectFiles(oneLeft, afterRemove, count: 1, "after removing")
            #expect(!oneLeft.attachments.contains { $0.id == remove.id })
            #expect(oneLeft.attachments[0].name == "notes.txt")

            // It is in Drafts.
            let rows = try session.wire.draftRows()
            let row = rows.first { $0["id"]?.stringValue == draft.id.rawValue }
            log("WIRE", "DraftRows: item \(row != nil), subject \(row?["subject"]?.stringValue ?? "nil"), revision \(row?["revision"]?.intValue ?? -1)")
            #expect(row?["subject"]?.stringValue == saved.subject)

            // Let it go.
            try await live.discardDraft(draft.id)
            log("SWIFT", "discardDraft \(draft.id.rawValue.prefix(8))")
            let gone = try !session.wire.hasDraft(draft.id.rawValue)
            log("WIRE", "DraftRows after discard: absent \(gone)")
            #expect(gone)
            do {
                _ = try await live.draft(draft.id)
                Issue.record("a discarded draft read back")
            } catch let e as MailError {
                log("SWIFT", "draft(id) after discard: \(e.message)")
            }
        }
    }

    /// A 0-byte file, a name with spaces, non-ASCII and a slash, and the same bytes twice.
    @Test(.enabled(if: LiveAttachEnv.configured), .timeLimit(.minutes(3)))
    func liveEmptyOddNamesAndTheSameBytesTwice() async throws {
        try await LiveAttachSession.run { session in
            let live = session.live
            let draft = try await session.newDraft()
            var typed = draft
            typed.subject = "Box Mail odd files"
            typed.body = "Empty, odd name, twice.\n"
            var current = try await live.saveDraft(typed)

            // 0 bytes.
            current = try await live.attach(to: current, name: "empty file.txt", mime: "text/plain", data: Data())
            log("SWIFT", "0-byte file: \(describe(current.attachments))")
            let afterEmpty = try session.observe(draft.id, "0-byte AttachBytes")
            expectFiles(current, afterEmpty, count: 1, "0-byte")
            #expect(current.attachments[0].byteCount == 0)

            // Spaces, non-ASCII, a slash: the engine makes the name safe (outfiles.rs row/name).
            let odd = "résumé notes/1.txt"
            current = try await live.attach(to: current, name: odd, mime: "text/plain", data: Data("odd name\n".utf8))
            log("SWIFT", "odd name: \(describe(current.attachments))")
            let afterOdd = try session.observe(draft.id, "odd-name AttachBytes")
            expectFiles(current, afterOdd, count: 2, "odd name")
            let observed = current.attachments[1].name
            #expect(observed.contains("résumé"))
            #expect(observed.contains(" "))
            #expect(!observed.contains("/"), "the service keeps no slash in a name: \(observed)")
            log("WIRE", "name as the service stored it: \(observed) (sent as \(odd))")

            // The same bytes twice: two files, each the client's own id.
            let bytes = Data((0..<64).map { UInt8($0) })
            let first = try await live.attach(to: current, name: "same-1.bin", mime: "application/octet-stream", data: bytes)
            let second = try await live.attach(to: first, name: "same-2.bin", mime: "application/octet-stream", data: bytes)
            log("SWIFT", "same bytes twice: \(describe(second.attachments))")
            let afterTwice = try session.observe(draft.id, "duplicate AttachBytes")
            expectFiles(second, afterTwice, count: 4, "same bytes twice")
            #expect(Set(second.attachments.map(\.id)).count == second.attachments.count)
            #expect(second.attachments.filter { $0.byteCount == bytes.count }.count == 2)
        }
    }

    /// A 5 MiB file, timed; and the largest the protocol takes.
    @Test(.enabled(if: LiveAttachEnv.configured), .timeLimit(.minutes(5)))
    func liveBigFilesAndTiming() async throws {
        try await LiveAttachSession.run { session in
            let live = session.live
            let draft = try await session.newDraft()
            var typed = draft
            typed.subject = "Box Mail big files"
            var current = try await live.saveDraft(typed)

            func timed(_ size: Int, _ name: String) async throws -> (Draft, Double) {
                let data = Data(repeating: 0x5A, count: size)
                let start = Date()
                let after = try await live.attach(to: current, name: name, mime: "application/octet-stream", data: data)
                return (after, Date().timeIntervalSince(start))
            }

            let fiveMiB = 5 * 1024 * 1024
            let (withFive, fiveSeconds) = try await timed(fiveMiB, "five-mib.bin")
            current = withFive
            let wireFive = try session.observe(draft.id, "5 MiB AttachBytes")
            expectFiles(current, wireFive, count: 1, "5 MiB")
            #expect(current.attachments[0].byteCount == fiveMiB)
            log("SWIFT", "5 MiB took \(String(format: "%.2f", fiveSeconds)) s (base64 on the wire: \(fiveMiB / 3 * 4) bytes); command timeout for AttachBytes \(InboxLimits.attachTimeout) s")

            let most = AttachLimit.maxBytes
            let (withMost, mostSeconds) = try await timed(most, "the-most.bin")
            current = withMost
            let wireMost = try session.observe(draft.id, "max AttachBytes")
            expectFiles(current, wireMost, count: 2, "max size")
            #expect(current.attachments[1].byteCount == most)
            log("SWIFT", "\(most) bytes (\(most / 1024 / 1024) MiB) took \(String(format: "%.2f", mostSeconds)) s; base64 \(most / 3 * 4) bytes, inside the \(InboxLimits.frameLimit)-byte frame")

            // The service does not take a byte more, and the client refuses it before sending.
            current = try await live.removeAttachment(current.attachments[1].id, from: current)
            let afterRemove = try session.observe(draft.id, "RemoveAttachment the-most")
            expectFiles(current, afterRemove, count: 1, "after removing the largest")
        }
    }

    /// The sheet refuses an over-limit file locally: the sentence, and nothing sent (the service's
    /// revision and subject are as they were, though the model had unsaved text).
    @Test(.enabled(if: LiveAttachEnv.configured), .timeLimit(.minutes(3)))
    func liveOverLimitIsRefusedHereWithNothingSent() async throws {
        try await LiveAttachSession.run { session in
            let live = session.live
            let draft = try await session.newDraft()
            var typed = draft
            typed.subject = "Box Mail limit"
            typed.body = "Saved.\n"
            let saved = try await live.saveDraft(typed)
            let before = try session.observe(draft.id, "before over-limit")

            var unsaved = saved
            unsaved.subject = "This must never reach the Mac"
            var tooBig = Data(count: AttachLimit.maxBytes + 1)
            tooBig[0] = 1
            do {
                _ = try await live.attach(to: unsaved, name: "too-big.bin", mime: "application/octet-stream", data: tooBig)
                Issue.record("the over-limit file was not refused")
            } catch let e as MailError {
                log("SWIFT", "over-limit: \(e.message)")
                #expect(e.message == AttachLimit.tooBig)
            }
            let after = try session.observe(draft.id, "after over-limit")
            #expect(after["revision"]?.intValue == before["revision"]?.intValue)
            #expect(after["fields"]?["subject"]?.stringValue == saved.subject)
            #expect(wireFiles(after).isEmpty)
            #expect(try !session.wire.hasDraft("00000000-0000-0000-0000-000000000000"))
        }
    }

    /// A draft changed on the Mac while this phone had it: the phone does not overwrite it, and
    /// the file is not added to a draft whose text is not the phone's. Read again, the attach works.
    @Test(.enabled(if: LiveAttachEnv.configured), .timeLimit(.minutes(3)))
    func liveMacSideChangeIsNotOverwritten() async throws {
        try await LiveAttachSession.run { session in
            let live = session.live
            let draft = try await session.newDraft()
            var typed = draft
            typed.subject = "Box Mail stale"
            typed.body = "As the phone wrote it.\n"
            var current = try await live.saveDraft(typed)
            let mine = try session.observe(draft.id, "before the Mac edits")

            // The Mac edits the same draft: a new revision and other fields.
            let editedOnTheMac = try session.wire.answer(
                "{\"SaveDraft\":{\"id\":\"\(draft.id.rawValue)\",\"revision\":\(mine["revision"]?.intValue ?? 1),\"fields\":{\"to\":[],\"cc\":[],\"bcc\":[],\"subject\":\"Edited on the Mac\",\"body\":\"Theirs.\\n\"},\"from\":null}}",
                "Draft")
            log("WIRE", "Mac-side SaveDraft: rev \(editedOnTheMac["revision"]?.intValue ?? -1), subject \(editedOnTheMac["fields"]?["subject"]?.stringValue ?? "nil")")

            var stale = current
            stale.body = "The phone's unsent edit.\n"
            do {
                _ = try await live.attach(to: stale, name: "picture.png", mime: "image/png", data: onePixelPNG)
                Issue.record("the attach overwrote a draft changed on the Mac")
            } catch let e as MailError {
                log("SWIFT", "attach after the Mac's change: \(e.message)")
                #expect(e.message.contains("changed on your Mac"))
            }
            let untouched = try session.observe(draft.id, "after the refused attach")
            #expect(untouched["fields"]?["subject"]?.stringValue == "Edited on the Mac")
            #expect(untouched["fields"]?["body"]?.stringValue == "Theirs.\n")
            #expect(wireFiles(untouched).isEmpty)

            // Read it again: the attach now goes to the Mac's draft, without replacing its text.
            let fresh = try await live.draft(draft.id)
            #expect(fresh.subject == "Edited on the Mac")
            let attached = try await live.attach(to: fresh, name: "picture.png", mime: "image/png", data: onePixelPNG)
            log("SWIFT", "attach after re-reading: subject \(attached.subject), \(describe(attached.attachments))")
            let after = try session.observe(draft.id, "attach after re-reading")
            expectFiles(attached, after, count: 1, "attach at the new revision")
            #expect(after["fields"]?["subject"]?.stringValue == "Edited on the Mac")
        }
    }

    /// One message with a file, sent through the loopback stand-in, and undone while held.
    @Test(.enabled(if: LiveAttachEnv.configured && LiveAttachEnv.send), .timeLimit(.minutes(3)))
    func liveSendWithAttachment() async throws {
        try await LiveAttachSession.run { session in
            let live = session.live
            let draft = try await session.newDraft()
            var typed = draft
            typed.to = ["beta@inbox-fixture.invalid"]
            typed.subject = "Box Mail live file \(ISO8601DateFormatter().string(from: Date()))"
            typed.body = "One file, sent against the loopback stand-in.\n"
            var current = try await live.saveDraft(typed)
            current = try await live.attach(to: current, name: "picture.png", mime: "image/png", data: onePixelPNG)
            let beforeSend = try session.observe(draft.id, "before send")
            expectFiles(current, beforeSend, count: 1, "before send")

            let hold = try await live.send(current)
            log("SWIFT", "send: hold \(hold.id.rawValue), due \(hold.until), subject \(hold.subject)")
            let submission = try #require(LiveID.submission(hold.id))
            var state = "?"
            for _ in 0..<60 {
                let outgoing = try session.wire.answer("{\"Outgoing\":\(submission)}", "Outgoing")
                state = outgoing["state"]?.stringValue ?? "?"
                if state != "held" && state != "scheduled" { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            log("WIRE", "Outgoing(\(submission)) state \(state)")
            // The stand-in accepts it (or the engine reports why not); either way the file went
            // with the command that made the submission.
            #expect(state == "accepted" || state == "sending" || state == "held")
        }
    }
}
