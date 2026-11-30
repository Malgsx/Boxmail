import Darwin
import Foundation
import InboxAPI
import InboxAuth

private let base = URL(string: "http://127.0.0.1:49790")!
private let viewQuery = ViewQuery(preset: .column, route: Route(all: true), epoch: 1, limit: 12)
private let draftBody = "LiveCheck synthetic reply — draft only."
private let sendSource = "upstream/crates/inbox-engine/src/worker/submission.rs:46 (freeze_submission)"

private struct CheckFailure: Error {
    let observation: String
    init(_ observation: String) { self.observation = observation }
}

private func require(_ condition: Bool, _ observation: String) throws {
    guard condition else { throw CheckFailure(observation) }
}

// Log status and a fixed route name; request paths, headers and bodies can contain credentials.
private struct AuthTrace: AuthHTTPClient {
    func send(_ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int) async throws -> AuthHTTPResponse {
        let response = try await URLSessionAuthHTTPClient().send(request, endpoint: endpoint, maxResponseBytes: maxResponseBytes)
        let path = request.url?.path ?? ""
        let route = switch path {
        case "/api/info", "/api/mesh", "/api/devices/key", "/auth/key/challenge", "/auth/key/session": path
        default: path.hasPrefix("/auth/connect/") ? "/auth/connect/[redacted]" : "[redacted route]"
        }
        print("HTTP Swift \(request.httpMethod ?? "?") \(route) → \(response.status)")
        return response
    }
}

// The claimed identity is the registered key's. Only the signer changes.
private struct WrongSigner: DeviceKeyStore {
    let registeredPoint: Data
    let other: InMemoryDeviceKeyStore
    func publicKey() -> Data? { registeredPoint }
    func createKeyIfNeeded() -> Data { registeredPoint }
    func sign(_ message: Data) throws -> Data { try other.sign(message) }
    func deleteKey() {}
}

// Show the real UndoMail variant while still exercising the typed client's handling of it.
private struct MailTrace: HTTPTransport {
    private let transport = URLSessionTransport()

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        let (data, head) = try await transport.data(for: request)
        if let body = request.httpBody, (try JSONValue.parse(body))["command"]?["UndoMail"] != nil,
           case .action(let inverse) = try InboxClient.answer(from: data, head: head) {
            print("HTTP Swift UndoMail → Action(\(inverse))")
        }
        return (data, head)
    }

    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) {
        try await transport.download(for: request)
    }

    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> {
        transport.stream(for: request)
    }
}

private struct RunState: Codable {
    var bearer: String
    var deviceID: String
    var keyBearer: String?
    var target: ConversationKey?
    var parent: MessageID?
    var archive: OperationID?
    var providerTarget: ConversationKey?
    var providerParent: MessageID?
    var submission: SubmissionID?
    var label: BoxID?
    var providerAction: OperationID?
}

private struct LiveRun {
    let phase: String
    let path: URL
    let args: [String]
    var failures = 0

    mutating func check(_ name: String, _ operation: () async throws -> String) async {
        do {
            let observation = try await operation()
            print("PASS \(name): \(observation)")
        } catch {
            failures += 1
            let reason: String
            switch error {
            case let failure as CheckFailure: reason = failure.observation
            case let auth as AuthError: reason = "AuthError.\(auth.rawValue)"
            case InboxError.httpStatus(let status, _): reason = "HTTP \(status)"
            case InboxError.malformedResponse: reason = "malformed mail response"
            case InboxError.unexpectedAnswer(let expected, let got): reason = "expected \(expected), received \(got)"
            case InboxError.fault(let fault): reason = fault.errorDescription ?? "command fault"
            default: reason = String(describing: type(of: error))
            }
            print("FAIL \(name): \(reason)")
        }
    }

    func save(_ state: RunState) throws {
        // The wrapper creates the enclosing private directory. Never print the contents.
        try JSONEncoder().encode(state).write(to: path, options: .atomic)
    }

    mutating func auth() async throws {
        guard args.count == 2, args[0].hasPrefix(base.absoluteString + "/auth/connect/") else {
            throw CheckFailure("expected a lab pairing link and unique device name")
        }
        let link = try PairingLink(args[0])
        try require(link.baseURL == base && link.serverID == nil, "expected a plain lab link")
        let key = InMemoryDeviceKeyStore()
        let store = InMemorySessionStore()
        let manager = try SessionManager(http: AuthTrace(), keyStore: key, sessionStore: store)
        await check("pair") { [self] in
            try await manager.pair(with: link, deviceName: args[1])
            let token = try await manager.token()
            guard let point = key.publicKey(), !token.isEmpty else { throw CheckFailure("no key or token") }
            let id = try DeviceIdentity.id(for: point)
            try save(RunState(bearer: token, deviceID: id))
            return "plain link, new P-256 key, registered device \(id), bearer length \(token.count)"
        }
        if failures != 0 { return }
        let state = try JSONDecoder().decode(RunState.self, from: Data(contentsOf: path))
        guard let bytes = store.read(), let point = key.publicKey(),
              var metadata = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              metadata.removeValue(forKey: "credential") != nil else {
            throw CheckFailure("could not remove credential from the pairing record")
        }
        let keyOnlyRecord = try JSONSerialization.data(withJSONObject: metadata)
        await check("key-session") { [self] in
            let fresh = InMemorySessionStore()
            fresh.write(keyOnlyRecord)
            let manager = try SessionManager(http: AuthTrace(), keyStore: key, sessionStore: fresh)
            try await require(manager.state == .paired(baseURL: base), "fresh manager already had a session")
            let second = try await manager.token()
            try require(second != state.bearer && !second.isEmpty, "no distinct second bearer")
            let info = try await InboxClient(baseURL: base) { second }.info()
            try require(!info.local, "key bearer authenticated as local")
            var issued = state
            issued.keyBearer = second
            try save(issued)
            return "fresh manager with key and endpoint/device metadata only; distinct accepted bearer, length \(second.count)"
        }
        await check("spent-code") { [args] in
            let manager = try SessionManager(http: AuthTrace(), keyStore: InMemoryDeviceKeyStore(), sessionStore: InMemorySessionStore())
            do { try await manager.pair(with: PairingLink(args[0]), deviceName: args[1]) }
            catch AuthError.pairingCodeUnavailable { return "HTTP 410 → AuthError.pairingCodeUnavailable" }
            throw CheckFailure("spent code unexpectedly paired")
        }
        await check("wrong-key") {
            let wrong = InMemoryDeviceKeyStore()
            try require(wrong.createKeyIfNeeded() != point, "negative signer matched registered key")
            let fresh = InMemorySessionStore()
            fresh.write(keyOnlyRecord)
            let manager = try SessionManager(http: AuthTrace(), keyStore: WrongSigner(registeredPoint: point, other: wrong), sessionStore: fresh)
            do { _ = try await manager.token() }
            catch AuthError.keySessionRejected { return "challenge accepted for registered ID; wrong P-256 proof refused (HTTP 401 → AuthError.keySessionRejected)" }
            throw CheckFailure("wrong key obtained a bearer")
        }
        await check("garbage-bearer") {
            do { _ = try await InboxClient(baseURL: base) { "garbage-bearer" }.info() }
            catch InboxError.unauthorized { return "HTTP 401 → InboxError.unauthorized" }
            throw CheckFailure("garbage bearer accepted")
        }
        await check("tampered-code") { [args] in
            // Change a leading code character to preserve the 22-character base64url shape.
            let prefix = base.absoluteString + "/auth/connect/"
            let code = args[0].dropFirst(prefix.count)
            let changed = prefix + (code.first == "A" ? "B" : "A") + code.dropFirst()
            let manager = try SessionManager(http: AuthTrace(), keyStore: InMemoryDeviceKeyStore(), sessionStore: InMemorySessionStore())
            do { try await manager.pair(with: PairingLink(changed), deviceName: args[1]) }
            catch AuthError.pairingCodeUnavailable { return "well-formed modified code reached server; HTTP 410 → AuthError.pairingCodeUnavailable" }
            throw CheckFailure("tampered code unexpectedly paired")
        }
    }

    mutating func read(_ client: InboxClient, _ initial: RunState) async {
        var state = initial
        await check("info") {
            let info = try await client.info()
            try require(info.protocol == 1 && !info.local && !info.remoteEnabled && info.remoteURL == nil, "unexpected protocol, principal, or remote configuration")
            return "protocol=\(info.protocol) local=\(info.local) remote=off version=\(info.version)"
        }
        await check("redirect") {
            var request = URLRequest(url: base.appending(path: "/login"))
            request.setValue("text/html", forHTTPHeaderField: "Accept")
            request.setValue("Bearer " + initial.bearer, forHTTPHeaderField: "Authorization")
            request.httpShouldHandleCookies = false
            let (_, head) = try await URLSessionTransport().data(for: request)
            try require(head.status == 303 && head.headers["location"] == "/", "transport did not return the original 303 redirect")
            return "authenticated GET /login returned 303 Location: /; URLSessionTransport did not follow"
        }
        await check("directory") {
            let directory = try await client.directory()
            try require(directory.accounts.count == 5 && directory.accounts.allSatisfy { $0.info.kind == "synthetic" } && !directory.boxes.isEmpty &&
                        directory.inbox.total > directory.inbox.unread && directory.inbox.unread > 0, "invalid demo directory")
            return "\(directory.accounts.count) synthetic accounts, \(directory.boxes.count) boxes, inbox total=\(directory.inbox.total) unread=\(directory.inbox.unread)"
        }
        var first: ListPage?
        await check("inbox-page") { [self] in
            let page = try await client.view(viewQuery)
            guard let row = page.conversations.first(where: { $0.facts.unread && !$0.facts.starred }) else {
                throw CheckFailure("no unread, unstarred conversation on first page")
            }
            let reader = try await client.reader(row.key)
            guard let message = reader.messages.last?.id else { throw CheckFailure("empty reader") }
            state.target = row.key
            state.parent = message
            try save(state)
            first = page
            return "\(page.conversations.count) conversations, \(page.rowsTotal) rows total; write target \(row.key.account)/\(row.key.id)"
        }
        await check("inbox-next") {
            guard let first, let cursor = first.next else { throw CheckFailure("no cursor from first page") }
            var second = viewQuery
            second.after = cursor
            second.atRevision = first.revision
            let page = try await client.view(second)
            try require(!page.conversations.isEmpty && page.firstOrdinal > first.firstOrdinal &&
                        page.revision == first.revision &&
                        Set(first.conversations.map(\.key)).isDisjoint(with: page.conversations.map(\.key)), "cursor did not advance to a distinct page")
            return "ordinal \(first.firstOrdinal) → \(page.firstOrdinal), \(page.conversations.count) distinct conversations at revision \(page.revision)"
        }
        await check("hydrate") {
            var query = viewQuery
            query.limit = 100
            let page = try await client.view(query)
            for row in page.conversations {
                let before = try await client.readerWithBodies(row.key)
                guard let message = before.page.messages.first(where: {
                    message in message.text.isNotFetched && message.header.fetchable && before.bodies.contains { $0.message == message.id }
                }) else { continue }
                let after = try await client.openConversation(row.key, bodies: [message.id])
                guard let loaded = after.page.messages.first(where: { $0.id == message.id }) else {
                    throw CheckFailure("hydrated message disappeared")
                }
                try require(before.body(for: message.id) == nil && loaded.text == .here &&
                            (loaded.header.text?.isEmpty == false || after.body(for: message.id)?.html.isEmpty == false),
                            "uncached message stayed without a body")
                return "\(row.key.account)/\(row.key.id), message \(message.id): NotFetched → Here, \(loaded.header.text?.utf8.count ?? 0) text bytes"
            }
            throw CheckFailure("no uncached demo message with a fetchable body")
        }
        await check("search") {
            let results = try await client.search("order", scope: .inboxes)
            try require(results.total > 0 && !results.hits.isEmpty &&
                        results.hits.contains { $0.row.facts.subject.localizedCaseInsensitiveContains("order") }, "search did not return a subject containing order")
            return "query 'order': \(results.total) matching conversations, \(results.hits.count) returned"
        }
        await check("demo-send-rights") {
            let accounts = try await client.directory().accounts
            try require(accounts.count == 5 && accounts.allSatisfy { $0.info.kind == "synthetic" && !$0.rights.canSend },
                        "expected only synthetic accounts with can_send=false")
            return "all five accounts report can_send=false; no delivery configured (\(sendSource))"
        }
    }

    mutating func write(_ client: InboxClient, _ initial: RunState) async throws {
        guard let target = initial.target, let parent = initial.parent else { throw CheckFailure("no write target") }
        var state = initial
        let id = args.first.map { DraftID($0) }
        await check(phase) { [self] in
            switch phase {
            case "mark-read", "mark-unread", "star", "unstar", "archive":
                let edit: Edit = switch phase {
                case "mark-read": .read(true)
                case "mark-unread": .read(false)
                case "star": .star(true)
                case "unstar": .star(false)
                default: .archive
                }
                let op = try await apply(edit, to: target, using: client)
                if phase == "archive" {
                    state.archive = op
                    try save(state)
                }
                let observation = try await mailObservation(client, target, phase: phase)
                return "Act → Action(\(op)); \(observation)"
            case "undo-archive":
                guard let op = state.archive else { throw CheckFailure("missing archive operation") }
                let result = try await client.send(.undo(op))
                try require(result == .undone, "expected Undone, got \(result.name)")
                let observation = try await mailObservation(client, target, phase: phase)
                state.archive = nil
                try save(state)
                return "Undo(\(op)) → Undone; \(observation)"
            case "synthetic-reply":
                guard let id else { throw CheckFailure("missing draft ID") }
                do { _ = try await client.beginDraft(account: target.account, mode: .reply, parent: parent, id: id) }
                catch InboxError.fault(.invalid) {
                    return "synthetic account \(target.account) refused BeginDraft with InboxError.fault(.invalid)"
                }
                throw CheckFailure("synthetic account unexpectedly accepted BeginDraft")
            case "fixture-target":
                guard let account = args.first.map({ AccountID($0) }) else { throw CheckFailure("missing fixture account") }
                let query = ViewQuery(preset: .column, route: Route(scope: .inboxes, all: true))
                let page = try await client.view(query)
                guard let row = page.conversations.first(where: { $0.key.account == account && $0.facts.subject == "LiveCheck loopback reply parent" }) else {
                    throw CheckFailure("seeded reply parent did not appear in the inbox")
                }
                let reader = try await client.openConversation(row.key)
                guard let message = reader.page.messages.last, message.text == .here else {
                    throw CheckFailure("seeded reply parent still has no body")
                }
                let directory = try await client.directory()
                guard let box = directory.boxes.first(where: { $0.account == account && $0.name == "LiveCheck Box" }) else {
                    throw CheckFailure("temporary label missing from Directory")
                }
                state.label = box.id
                state.providerTarget = row.key
                state.providerParent = message.id
                try save(state)
                return "provider inbox contains \(row.key.id), hydrated reply parent \(message.id)"
            case "label-add", "move":
                guard let key = state.providerTarget, let label = state.label else { throw CheckFailure("missing provider target") }
                let revision = try await client.directory().revision
                let action: MailAction = phase == "move" ? .move(collection: label.rawValue) : .label(collection: label.rawValue, apply: true)
                guard let op = try await client.submitMail(key, scope: .inboxes, revision: revision, action: action) else {
                    throw CheckFailure("provider action returned NoChange")
                }
                state.providerAction = op
                try save(state)
                let observation = try await providerMembership(client, key: key, label: label, inInbox: phase == "label-add", labeled: true)
                return "SubmitMail → Action(\(op)), collection=\(label); \(observation)"
            case "undo-label", "undo-move":
                guard let key = state.providerTarget, let label = state.label, let op = state.providerAction else {
                    throw CheckFailure("missing provider operation")
                }
                try await client.undoMail(op)
                let observation = try await providerMembership(client, key: key, label: label, inInbox: true, labeled: false)
                state.providerAction = nil
                try save(state)
                return "typed undoMail(\(op)) succeeded; \(observation)"
            case "begin-reply":
                guard let id, let key = state.providerTarget, let parent = state.providerParent else {
                    throw CheckFailure("missing fixture draft target")
                }
                let draft = try await client.beginDraft(account: key.account, mode: .reply, parent: parent, id: id)
                try require(draft.id == id && draft.mode == .reply && !draft.quote.isEmpty &&
                            draft.fields.body == "\n\n" + draft.quote && !draft.fields.to.isEmpty,
                            "reply draft had unexpected ID, mode, recipients or quote boundary")
                return "Draft \(id), revision=\(draft.revision), mode=Reply, quote present, no authored text"
            case "save-reply":
                guard let id else { throw CheckFailure("missing draft ID") }
                let old = try await client.getDraft(id)
                var fields = old.fields
                fields.body = draftBody + old.fields.body
                let saved = try await client.saveDraft(id, revision: old.revision, fields: fields)
                let reread = try await client.getDraft(id)
                try require(saved.revision > old.revision && reread.revision == saved.revision && reread.fields == fields && reread.quote == old.quote,
                            "saved text or revision did not round-trip")
                return "SaveDraft then GetDraft \(id), revision \(old.revision) → \(reread.revision), exact body matched"
            case "stale-save":
                guard let id else { throw CheckFailure("missing draft ID") }
                let saved = try await client.getDraft(id)
                try require(saved.revision > 1, "draft did not have an old revision")
                var stale = saved.fields
                stale.body = "This old edit must never replace the reply."
                do { _ = try await client.saveDraft(id, revision: saved.revision - 1, fields: stale) }
                catch InboxError.fault(.stale) {
                    return "old SaveDraft revision → InboxError.fault(.stale)"
                }
                throw CheckFailure("SaveDraft accepted an obsolete revision")
            case "send-held":
                guard let id, let account = state.providerTarget?.account else { throw CheckFailure("missing fixture draft") }
                let directory = try await client.directory()
                try require(directory.accounts.contains { $0.id == account && $0.info.address == "alpha@inbox-fixture.invalid" && $0.rights.canSend },
                            "temporary loopback Gmail account cannot send")
                let draft = try await client.getDraft(id)
                try require(draft.fields.to.count == 1 && draft.fields.to[0].contains("beta@inbox-fixture.invalid"),
                            "unexpected reply recipient")
                let outgoing = try await client.sendDraft(id, revision: draft.revision)
                state.submission = outgoing.id
                try save(state)
                try require(outgoing.isHeld && outgoing.draft.id == id, "send did not enter held state")
                return "SendDraft → Submission(\(outgoing.id)), state=held, draft=\(id)"
            case "undo-send":
                guard let id, let op = state.submission else { throw CheckFailure("missing held submission") }
                let answer = try await client.undoSend(op)
                guard case .draft(let restored) = answer else { throw CheckFailure("expected Draft, received \(answer.name)") }
                let outgoing = try await client.outgoing(op)
                try require(restored.id == id && restored.fields.body.hasPrefix(draftBody) && outgoing.state == "canceled",
                            "held send was not canceled back into the original draft")
                return "UndoSend(\(op)) → Draft \(id), exact draft restored, outgoing=canceled"
            case "discard-reply":
                guard let id else { throw CheckFailure("missing draft ID") }
                let draft = try await client.getDraft(id)
                let answer = try await client.send(.discardDraft(id, revision: draft.revision))
                try require(answer == .removed, "expected Removed, got \(answer.name)")
                let rows = try await client.draftRows(account: state.providerTarget?.account)
                try require(!rows.contains { $0.id == id.rawValue }, "discarded draft still listed")
                return "DiscardDraft → Removed; DraftRows no longer contains \(id)"
            case "events":
                return try await eventCheck(client, target: target)
            case "fault":
                let current = try await client.view(viewQuery).revision
                try require(current > 0, "revision has no predecessor")
                do { _ = try await client.send(.act(.thread(target), view: viewQuery, revision: current - 1, edit: .read(true))) }
                catch InboxError.fault(.stale) {
                    return "Act at revision \(current - 1) while current=\(current) → InboxError.fault(.stale)"
                }
                throw CheckFailure("stale Act was accepted")
            default:
                throw CheckFailure("unknown phase")
            }
        }
    }

    func apply(_ edit: Edit, to target: ConversationKey, using client: InboxClient) async throws -> OperationID {
        let current = try await client.view(viewQuery)
        let answer = try await client.send(.act(.thread(target), view: viewQuery, revision: current.revision, edit: edit))
        guard case .action(let op) = answer else { throw CheckFailure("expected Action, got \(answer.name)") }
        return op
    }

    func mailObservation(_ client: InboxClient, _ target: ConversationKey, phase: String) async throws -> String {
        let reader = try await client.reader(target)
        let unread = reader.messages.contains { $0.header.unread }
        let starred = reader.messages.contains { $0.header.starred }
        let directory = try await client.directory()
        let expectedUnread = phase != "mark-read" && phase != "events"
        try require(!reader.messages.isEmpty && unread == expectedUnread && starred == (phase == "star"),
                    "reader flags: unread=\(unread) starred=\(starred)")
        if phase == "archive" || phase == "undo-archive" {
            var query = viewQuery
            query.limit = 100
            var found = false
            repeat {
                let page = try await client.view(query)
                found = page.conversations.contains { $0.key == target }
                query.after = page.next
                query.atRevision = page.revision
            } while !found && query.after != nil
            try require(found == (phase == "undo-archive"), "unified inbox membership=\(found)")
            return "inbox membership=\(found) total=\(directory.inbox.total) unread=\(directory.inbox.unread); reader unread=\(unread) starred=\(starred)"
        }
        return "reader unread=\(unread) starred=\(starred); inbox total=\(directory.inbox.total) unread=\(directory.inbox.unread)"
    }

    func providerMembership(_ client: InboxClient, key: ConversationKey, label: BoxID, inInbox: Bool, labeled: Bool) async throws -> String {
        let inbox = ViewQuery(preset: .column, route: Route(all: true))
        let labelQuery = ViewQuery(preset: .column, route: Route(scope: .mailbox(label), all: true))
        let inInboxView = try await client.view(inbox).conversations.contains { $0.key == key }
        let inLabelView = try await client.view(labelQuery).conversations.contains { $0.key == key }
        try require(inInboxView == inInbox && inLabelView == labeled, "provider inbox=\(inInboxView), label=\(inLabelView)")
        return "provider inbox=\(inInboxView), label=\(inLabelView)"
    }

    func eventCheck(_ client: InboxClient, target: ConversationKey) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                var greeted = false
                var fired: (revision: UInt64, start: ContinuousClock.Instant)?
                for try await event in client.events() {
                    switch event {
                    case .hello(let hello):
                        try require(hello.protocol == 1 && !hello.local, "incorrect SSE hello")
                        greeted = true
                    case .ready where greeted && fired == nil:
                        let revision = try await client.view(viewQuery).revision
                        let start = ContinuousClock.now
                        let answer = try await client.send(.act(.thread(target), view: viewQuery, revision: revision, edit: .read(true)))
                        guard case .action = answer else { throw CheckFailure("SSE action got \(answer.name)") }
                        fired = (revision, start)
                    case .notice(.changed(let notice)):
                        if let fired, notice.revision > fired.revision, notice.threads.contains(target),
                           notice.directory && notice.list && notice.reader {
                            let elapsed = fired.start.duration(to: .now)
                            return "non-local hello/ready; Changed for \(target.id), revision \(fired.revision) → \(notice.revision), within \(elapsed)"
                        }
                    default: continue
                    }
                }
                throw CheckFailure("event stream ended")
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw CheckFailure("no matching Changed notice within five seconds")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CheckFailure("no event result") }
            return result
        }
    }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count >= 2 else { throw CheckFailure("usage: LiveCheck PHASE PRIVATE_STATE [ARGUMENTS]") }
    var run = LiveRun(phase: arguments[0], path: URL(fileURLWithPath: arguments[1]), args: Array(arguments.dropFirst(2)))
    if run.phase == "auth" {
        try await run.auth()
    } else {
        let state = try JSONDecoder().decode(RunState.self, from: Data(contentsOf: run.path))
        let client = InboxClient(baseURL: base, transport: MailTrace(), commandTimeout: 8) { state.bearer }
        if run.phase == "read" {
            await run.read(client, state)
        } else {
            try await run.write(client, state)
        }
    }
    exit(run.failures == 0 ? 0 : 1)
} catch {
    let reason = (error as? CheckFailure)?.observation ?? String(describing: type(of: error))
    print("FAIL harness: \(reason)")
    exit(1)
}
