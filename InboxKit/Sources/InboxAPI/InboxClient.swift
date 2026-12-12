import Foundation

/// Supplies the current session token (`Authorization: Bearer <token>`). The client asks before
/// every request, so a provider can refresh or re-sign transparently.
public typealias TokenProvider = @Sendable () async throws -> String

/// How the event stream reconnects. The defaults are the bundled client's: 100 ms doubling to 5 s.
public struct ReconnectPolicy: Sendable, Hashable {
    public var initialDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// No byte for this long ends the connection (the service sends a keep-alive every 15 s).
    public var idleTimeout: TimeInterval

    public init(initialDelay: TimeInterval = 0.1, maxDelay: TimeInterval = 5, idleTimeout: TimeInterval = 45) {
        self.initialDelay = initialDelay
        self.maxDelay = maxDelay
        self.idleTimeout = idleTimeout
    }
}

/// An attachment fetched to this device.
public struct DownloadedAttachment: Sendable, Hashable {
    public var file: AttachmentFile
    /// A file named as the attachment, in a directory of its own under the temporary directory.
    /// The caller owns it.
    public var location: URL
}

/// A client of one Inbox service (protocol 1) over `POST /api/command`, `GET /api/info`,
/// `GET /api/events` and `GET /api/files/<id>`.
///
/// Everything it throws is an `InboxError` (`CancellationError` passes through as itself).
/// A command's fault arrives as HTTP 200 `{"fault":…}` and is thrown as `InboxError.fault`.
public final class InboxClient: Sendable {
    /// How often an unreadable frame may ask for a refresh.
    static let badFrameRefreshInterval: TimeInterval = 30

    /// The service's origin, e.g. `https://<route>.<tunnel-host>` (a path prefix is kept).
    public let baseURL: URL
    private let transport: any HTTPTransport
    private let tokenProvider: TokenProvider
    private let commandTimeout: TimeInterval

    public init(baseURL: URL,
                transport: any HTTPTransport = URLSessionTransport(),
                commandTimeout: TimeInterval = 300,
                token: @escaping TokenProvider) {
        self.baseURL = baseURL
        self.transport = transport
        self.tokenProvider = token
        self.commandTimeout = commandTimeout
    }

    // MARK: - Service

    /// `GET /api/info`. Throws `InboxError.unsupportedProtocol` for any protocol but 1: read
    /// this first and refuse to go on when it throws that.
    public func info() async throws -> ServiceInfo {
        let request = try await makeRequest("/api/info")
        let (data, head) = try await perform { try await self.transport.data(for: request) }
        guard head.status == 200 else { throw Self.statusError(head, body: data) }
        let info: ServiceInfo = try Self.decode(ServiceInfo.self, from: data)
        guard info.protocol == InboxLimits.protocolVersion else {
            throw InboxError.unsupportedProtocol(info.protocol)
        }
        return info
    }

    /// `GET /api/health`, which needs no credential.
    public func isHealthy() async -> Bool {
        guard let url = try? endpoint("/api/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, head) = try? await transport.data(for: request), head.status == 200 else { return false }
        return (try? JSONValue.parse(data))?["healthy"] == .bool(true)
    }

    // MARK: - Commands

    /// Sends one command and returns its answer. `at` names the server whose numbers the command
    /// uses (Hello's `server`); `idempotencyKey` (1–64 printable ASCII) makes a retry of the
    /// same intent do nothing twice.
    public func send(_ command: Command, at server: String? = nil, idempotencyKey: String? = nil,
                     timeout: TimeInterval? = nil) async throws -> Answer {
        let body = try Self.encodeBody(command, at: server, key: idempotencyKey)
        var request = try await makeRequest("/api/command", method: "POST", body: body)
        request.timeoutInterval = timeout ?? commandTimeout
        let (data, head) = try await perform { try await self.transport.data(for: request) }
        return try Self.answer(from: data, head: head)
    }

    /// The exact body `send` posts. Throws `requestTooLarge` over the 32 MiB frame.
    public static func encodeBody(_ command: Command, at server: String? = nil, key: String? = nil) throws -> Data {
        let data: Data
        do {
            data = try WireCoding.encoder().encode(CommandRequest(command: command, at: server, key: key))
        } catch {
            throw InboxError.malformedResponse("could not encode \(command.name): \(error)")
        }
        guard data.count <= InboxLimits.frameLimit else {
            throw InboxError.requestTooLarge(bytes: data.count, limit: InboxLimits.frameLimit)
        }
        return data
    }

    /// Reads a `/api/command` response: the answer, or the fault thrown.
    public static func answer(from data: Data, head: HTTPResponseHead) throws -> Answer {
        guard head.status == 200 else { throw statusError(head, body: data) }
        return try decode(CommandOutcome.self, from: data).get()
    }

    private func expect<T>(_ command: Command, _ expected: String, timeout: TimeInterval? = nil,
                           _ pick: (Answer) -> T?) async throws -> T {
        let answer = try await send(command, timeout: timeout)
        if let value = pick(answer) { return value }
        throw InboxError.unexpectedAnswer(expected: expected, got: answer.name)
    }

    // MARK: Reading

    public func directory() async throws -> DirectoryPage {
        try await expect(.directory, "Directory") { if case .directory(let d) = $0 { d } else { nil } }
    }

    public func view(_ query: ViewQuery) async throws -> ListPage {
        try await expect(.view(query), "View") { if case .view(let p) = $0 { p } else { nil } }
    }

    public func reader(_ key: ConversationKey, after: String? = nil) async throws -> ReaderPage {
        try await expect(.reader(key, after: after), "Reader") { if case .reader(let p) = $0 { p } else { nil } }
    }

    public func readerWithBodies(_ key: ConversationKey, after: String? = nil, bodies: [MessageID]? = nil) async throws -> ReaderWithBodies {
        try await expect(.readerWithBodies(key, after: after, bodies: bodies), "ReaderWithBodies") {
            if case .readerWithBodies(let r) = $0 { r } else { nil }
        }
    }

    /// Fetches one message's text. `message` must be a message id (`header.id`).
    public func hydrate(_ key: ConversationKey, message: MessageID) async throws {
        try await expect(.hydrate(key, message: message), "Hydrated") { if case .hydrated = $0 { () } else { nil } }
    }

    /// Opens a conversation with its bodies, doing the documented two round trips for a phone:
    /// `ReaderWithBodies`; then, for each message it would show whose text is not here
    /// (`NotFetched`), one `Hydrate` (there is no bulk hydrate, so at most `hydrateLimit`);
    /// then `ReaderWithBodies` again. A hydrate the engine refuses (offline, provider) is
    /// skipped and that message keeps its preview; other errors are thrown.
    public func openConversation(_ key: ConversationKey, bodies: [MessageID]? = nil, hydrateLimit: Int = 8) async throws -> ReaderWithBodies {
        let first = try await readerWithBodies(key, bodies: bodies)
        let wanted = Set(bodies ?? first.bodies.map(\.message))
        let missing = first.page.messages
            .filter { wanted.contains($0.id) && $0.text.isNotFetched && $0.header.fetchable }
            .prefix(max(0, hydrateLimit))
        guard !missing.isEmpty else { return first }
        var fetched = 0
        for message in missing {
            do {
                try await hydrate(key, message: message.id)
                fetched += 1
            } catch InboxError.fault {
                continue
            }
        }
        guard fetched > 0 else { return first }
        return try await readerWithBodies(key, bodies: bodies)
    }

    public func search(_ text: String, scope: BoxID = .live, limit: Int = 25, after: String? = nil) async throws -> SearchPage {
        try await expect(.searchMail(text: text, scope: scope, limit: limit, after: after), "SearchPage") {
            if case .searchPage(let p) = $0 { p } else { nil }
        }
    }

    /// Unread inbox arrivals after `after` (0 for a baseline). Keep `last` for the next call.
    public func newMail(after: Int64, limit: Int = 100) async throws -> ArrivalPage {
        try await expect(.newMail(after: after, limit: limit), "Arrivals") { if case .arrivals(let p) = $0 { p } else { nil } }
    }

    /// Correspondents matching `query`, ranked by the engine (written to first, then recent).
    public func people(account: AccountID? = nil, query: String, limit: Int = 8) async throws -> [PersonHit] {
        try await expect(.people(account: account, query: query, limit: limit), "People") {
            if case .people(let hits) = $0 { hits } else { nil }
        }
    }

    // MARK: Acting

    /// One action on a conversation's messages in `scope` (the list it was shown in). Returns the
    /// operation to undo, or nil when nothing needed changing (`NoChange`).
    @discardableResult
    public func submitMail(_ key: ConversationKey, scope: BoxID, revision: UInt64, action: MailAction) async throws -> OperationID? {
        let answer = try await send(.submitMail(key, scope: scope, revision: revision, action: action))
        switch answer {
        case .action(let op): return op
        case .noChange: return nil
        default: throw InboxError.unexpectedAnswer(expected: "Action", got: answer.name)
        }
    }

    /// The same action on several conversations; one undo undoes them all.
    @discardableResult
    public func submitMail(_ keys: [ConversationKey], scope: BoxID, revision: UInt64, action: MailAction) async throws -> OperationID? {
        let answer = try await send(.submitMailKeys(scope: scope, revision: revision, action: action, keys: keys))
        switch answer {
        case .bulk(let op, _), .action(let op): return op
        case .noChange: return nil
        default: throw InboxError.unexpectedAnswer(expected: "Bulk", got: answer.name)
        }
    }

    /// Changes an account's display name.
    public func renameAccount(_ account: AccountID, to name: String) async throws {
        let answer = try await send(.renameAccount(account, name: name))
        guard case .configured = answer else {
            throw InboxError.unexpectedAnswer(expected: "Configured", got: answer.name)
        }
    }

    // MARK: Labels and folders

    /// A new label (Gmail) or top-level folder (IMAP). Returns the change's undo and the label's
    /// box id.
    public func createLabel(account: AccountID, name: String) async throws -> (undo: Int64, label: BoxID) {
        try await labelAnswer(.createLabel(account: account, name: name))
    }

    /// Renames a Gmail label (nested labels move with it).
    public func renameLabel(account: AccountID, label: BoxID, name: String) async throws -> (undo: Int64, label: BoxID) {
        try await labelAnswer(.renameLabel(account: account, label: label, name: name))
    }

    /// Deletes a Gmail label; its conversations lose only this label.
    public func deleteLabel(account: AccountID, label: BoxID) async throws -> (undo: Int64, label: BoxID) {
        try await labelAnswer(.deleteLabel(account: account, label: label))
    }

    /// Takes a label change back by its undo.
    public func undoLabel(_ undo: Int64) async throws -> (undo: Int64, label: BoxID) {
        try await labelAnswer(.undoLabel(undo))
    }

    private func labelAnswer(_ command: Command) async throws -> (undo: Int64, label: BoxID) {
        try await expect(command, "Label") { if case .label(let undo, let label) = $0 { (undo, BoxID(label)) } else { nil } }
    }

    public func undoMail(_ op: OperationID) async throws {
        let answer = try await send(.undoMail(op))
        switch answer {
        case .undone, .action:
            // Once a provider write has started, the engine can queue a compensating action.
            return
        default:
            throw InboxError.unexpectedAnswer(expected: "Undone or Action", got: answer.name)
        }
    }

    // MARK: Writing

    public func beginDraft(account: AccountID, mode: ComposeMode = .new, from: String? = nil, parent: MessageID? = nil, id: DraftID? = nil) async throws -> Draft {
        try await draftAnswer(.beginDraft(account: account, mode: mode, from: from, parent: parent, id: id))
    }

    /// Replaces all fields; an old `revision` is `Stale`.
    public func saveDraft(_ id: DraftID, revision: Int64, fields: DraftFields, from: String? = nil) async throws -> Draft {
        try await draftAnswer(.saveDraft(id: id, revision: revision, fields: fields, from: from))
    }

    /// The person's text and the quote apart (upstream's desktop saves this way): the draft's
    /// message text becomes `fields.body`, a blank line, then `quote`.
    public func saveDraftParts(_ id: DraftID, revision: Int64, fields: DraftFields, quote: String, from: String? = nil) async throws -> Draft {
        try await draftAnswer(.saveDraftParts(id: id, revision: revision, fields: fields, quote: quote, from: from))
    }

    public func getDraft(_ id: DraftID) async throws -> Draft {
        try await draftAnswer(.getDraft(id))
    }

    public func removeAttachment(draft: DraftID, id: String) async throws -> Draft {
        try await draftAnswer(.removeAttachment(draft: draft, id: id))
    }

    public func draftRows(account: AccountID? = nil, limit: Int = 100) async throws -> [DraftRow] {
        try await expect(.draftRows(account: account, limit: limit), "DraftRows") { if case .draftRows(let r) = $0 { r } else { nil } }
    }

    /// Adds bytes to a draft as base64 inside the command. Over `InboxLimits.maxAttachBytes`
    /// (about 24 MiB) it is refused here, before anything is sent: the 32 MiB frame is the limit,
    /// and there is no chunked upload.
    public func attachBytes(draft: DraftID, name: String, mime: String, bytes: Data, id: String? = nil) async throws -> Attached {
        guard bytes.count <= InboxLimits.maxAttachBytes else {
            throw InboxError.requestTooLarge(bytes: bytes.count, limit: InboxLimits.maxAttachBytes)
        }
        return try await expect(.attachBytes(draft: draft, name: name, mime: mime, bytes: bytes, id: id),
                                "Attached", timeout: InboxLimits.attachTimeout) {
            if case .attached(let a) = $0 { a } else { nil }
        }
    }

    /// Sends a draft: it is held about ten seconds (`undoSend` works), then goes.
    public func sendDraft(_ id: DraftID, revision: Int64) async throws -> Outgoing {
        try await submission(.sendDraft(id, revision: revision))
    }

    /// Takes a held send back into a draft. The service answers `.draft` with the restored draft.
    @discardableResult
    public func undoSend(_ id: SubmissionID) async throws -> Answer {
        try await send(.undoSend(id))
    }

    public func outgoing(_ id: SubmissionID) async throws -> Outgoing {
        try await submission(.outgoing(id))
    }

    private func draftAnswer(_ command: Command) async throws -> Draft {
        try await expect(command, "Draft") {
            switch $0 {
            case .draft(let d): d
            case .attached(let a): a.draft
            default: nil
            }
        }
    }

    private func submission(_ command: Command) async throws -> Outgoing {
        try await expect(command, "Submission") { if case .submission(let o) = $0 { o } else { nil } }
    }

    // MARK: - Files

    /// `Attachment`: fetches one part on the Mac and answers a one-time `/api/files/<id>`.
    public func attachment(_ key: ConversationKey, message: MessageID, part: PartID) async throws -> AttachmentFile {
        try await expect(.attachment(key, message: message, part: part), "Attachment") {
            if case .attachment(let f) = $0 { f } else { nil }
        }
    }

    /// `Attachment` and then the download of its `/api/files/<id>`. The offer is one GET within
    /// five minutes, so a failed transfer needs this whole call again.
    public func downloadAttachment(_ key: ConversationKey, message: MessageID, part: PartID) async throws -> DownloadedAttachment {
        let file = try await attachment(key, message: message, part: part)
        let temporary = try await download(file.path)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent(Self.safeFileName(file.name), isDirectory: false)
            try FileManager.default.moveItem(at: temporary, to: target)
            return DownloadedAttachment(file: file, location: target)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw InboxError.transport(error)
        }
    }

    /// Downloads a service path from an answer (`AttachmentFile.path`: a relative
    /// `/api/files/<id>` in a field typed as a filesystem path), with the Bearer header, to a
    /// temporary file the caller owns. A spent or expired offer is `InboxError.fileGone`.
    public func download(_ path: String) async throws -> URL {
        guard Self.isServiceFilePath(path) else { throw InboxError.notDownloadable(path) }
        var request = try await makeRequest(path, accept: "*/*")
        request.timeoutInterval = commandTimeout
        let (location, head) = try await perform { try await self.transport.download(for: request) }
        guard head.status == 200 else {
            let body = try? Data(contentsOf: location)
            try? FileManager.default.removeItem(at: location)
            if head.status == 404 { throw InboxError.fileGone }
            throw Self.statusError(head, body: body ?? Data())
        }
        return location
    }

    /// The URL a service path resolves to (base URL + path), for clients with their own loader.
    /// Send `Authorization: Bearer` with it.
    public func url(forServicePath path: String) throws -> URL {
        guard Self.isServiceFilePath(path) else { throw InboxError.notDownloadable(path) }
        return try endpoint(path)
    }

    static func isServiceFilePath(_ path: String) -> Bool {
        let prefix = "/api/files/"
        guard path.hasPrefix(prefix) else { return false }
        let id = path.dropFirst(prefix.count)
        return !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func safeFileName(_ name: String) -> String {
        var cleaned = String(name.map { "/:\\".contains($0) || $0.isNewline ? "_" : $0 })
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "attachment" : cleaned
    }

    // MARK: - Events

    /// The service's event stream (`GET /api/events`), reconnecting by itself.
    ///
    /// SSE here has no event ids or resume, so after every reconnect, once the new connection's
    /// `ready` arrives, the stream also yields `.refreshRequired(missed: 0)`: on it (and on any
    /// `refreshRequired`), read `Directory`, the current `View` and any open `Reader` again.
    /// Between connections it yields `.disconnected(retryIn:)`. It ends by throwing on what
    /// retrying cannot fix: 401 (`unauthorized`), 403, or a `hello` with another protocol.
    /// Cancel the consuming task to stop it.
    public func events(policy: ReconnectPolicy = ReconnectPolicy()) -> AsyncThrowingStream<ServiceEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [self] in
                await self.runEvents(policy: policy, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runEvents(policy: ReconnectPolicy, continuation: AsyncThrowingStream<ServiceEvent, any Error>.Continuation) async {
        let decoder = WireCoding.decoder()
        var delay = policy.initialDelay
        var connectedBefore = false
        // A frame of a known type that can't be read means something may have been missed: one
        // refresh for it, then at most one more each `badFrameRefreshInterval` (a Mac sending
        // the same bad frame again and again mustn't reload the screens again and again).
        var lastBadFrameRefresh: Date?
        while !Task.isCancelled {
            var greeted = false
            var greetedAt: Date?
            do {
                var request = try await makeRequest("/api/events", accept: "text/event-stream")
                request.timeoutInterval = policy.idleTimeout
                var parser = SSEParser()
                for try await part in transport.stream(for: request) {
                    switch part {
                    case .head(let head):
                        guard head.status == 200 else { throw Self.statusError(head, body: Data()) }
                    case .bytes(let data):
                        for payload in parser.feed(data) {
                            guard let event = try? decoder.decode(ServiceEvent.self, from: Data(payload.utf8)) else {
                                let now = Date()
                                if lastBadFrameRefresh.map({ now.timeIntervalSince($0) >= Self.badFrameRefreshInterval }) ?? true {
                                    lastBadFrameRefresh = now
                                    continuation.yield(.refreshRequired(missed: 1))
                                }
                                continue
                            }
                            switch event {
                            case .hello(let hello):
                                guard hello.protocol == InboxLimits.protocolVersion else {
                                    throw InboxError.unsupportedProtocol(hello.protocol)
                                }
                                greeted = true
                                greetedAt = Date()
                                continuation.yield(event)
                            case .ready:
                                continuation.yield(event)
                                if connectedBefore { continuation.yield(.refreshRequired(missed: 0)) }
                            default:
                                continuation.yield(event)
                            }
                        }
                    }
                }
            } catch is CancellationError {
                break
            } catch let error as InboxError where error.isFinal {
                continuation.finish(throwing: error)
                return
            } catch {
                // A dropped connection, a 503, a timeout: try again.
            }
            if greeted { connectedBefore = true }
            if let greetedAt, Date().timeIntervalSince(greetedAt) >= 15 {
                delay = policy.initialDelay
            }
            if Task.isCancelled { break }
            continuation.yield(.disconnected(retryIn: delay))
            do {
                try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            } catch {
                break
            }
            delay = min(delay * 2, policy.maxDelay)
        }
        continuation.finish()
    }

    // MARK: - Plumbing

    func endpoint(_ path: String, query: [URLQueryItem]? = nil) throws -> URL {
        guard path.hasPrefix("/") else { throw InboxError.notDownloadable(path) }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let scheme = components.scheme?.lowercased() else { throw InboxError.invalidServiceURL }
        #if DEBUG
        let debugLoopback = scheme == "http" && host == "127.0.0.1" &&
            (components.port.map { (1...65535).contains($0) } ?? false)
        #else
        let debugLoopback = false
        #endif
        guard scheme == "https" || debugLoopback else { throw InboxError.invalidServiceURL }
        var base = components.percentEncodedPath
        while base.hasSuffix("/") { base.removeLast() }
        components.percentEncodedPath = base + path
        components.queryItems = query
        guard let url = components.url else { throw InboxError.notDownloadable(path) }
        return url
    }

    func makeRequest(_ path: String, method: String = "GET", body: Data? = nil, accept: String = "application/json") async throws -> URLRequest {
        var request = URLRequest(url: try endpoint(path))
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let token: String
        do {
            token = try await tokenProvider()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw InboxError.tokenUnavailable(error)
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func perform<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as InboxError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw InboxError.transport(error)
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try WireCoding.decoder().decode(T.self, from: data)
        } catch {
            throw InboxError.malformedResponse(String(describing: error))
        }
    }

    static func statusError(_ head: HTTPResponseHead, body: Data) -> InboxError {
        let text = body.isEmpty ? nil : String(data: body, encoding: .utf8)
        let said = (try? JSONValue.parse(body))?["error"]?.stringValue
        switch head.status {
        case 401: return .unauthorized
        case 403: return .forbidden(said)
        case 503: return .unavailable
        default: return .httpStatus(head.status, body: said ?? text)
        }
    }
}
