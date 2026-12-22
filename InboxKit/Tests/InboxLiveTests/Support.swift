import Foundation
import CryptoKit
import InboxAPI
import InboxAuth
import InboxUI
@testable import InboxLive

// MARK: Fixtures

enum Fixture {
    /// InboxAPITests' fixture JSON, read in place.
    static func data(_ name: String) throws -> Data {
        let here = URL(fileURLWithPath: #filePath)
        let url = here.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("InboxAPITests/Fixtures/\(name)")
        return try Data(contentsOf: url)
    }

    static func answer(_ name: String) throws -> Answer {
        try InboxClient.answer(from: data(name), head: HTTPResponseHead(status: 200))
    }

    static func answer(json: String) throws -> Answer {
        try InboxClient.answer(from: Data(json.utf8), head: HTTPResponseHead(status: 200))
    }
}

struct TestFailure: Error, CustomStringConvertible { let description: String }

func unwrap<T>(_ value: T?, _ what: String = "value", line: UInt = #line) throws -> T {
    guard let value else { throw TestFailure(description: "missing \(what) at line \(line)") }
    return value
}

/// Waits (briefly) until a condition holds.
func eventually(_ tries: Int = 400, _ check: () async -> Bool) async -> Bool {
    for _ in 0..<tries {
        if await check() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await check()
}

/// `eventually` for checks on the main actor.
@MainActor
func eventuallyOnMain(_ tries: Int = 400, _ check: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<tries {
        if await check() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await check()
}

/// Gathers a service's changes.
actor ChangeLog {
    private(set) var changes: [MailChange] = []
    private var task: Task<Void, Never>?

    func follow(_ service: LiveMailService) async {
        let stream = await service.changes()
        task = Task { [weak self] in
            for await change in stream { await self?.add(change) }
        }
    }

    private func add(_ change: MailChange) { changes.append(change) }
    func clear() { changes.removeAll() }
    func contains(_ change: MailChange) -> Bool { changes.contains(change) }
    func stop() { task?.cancel() }
}

/// A draft's file as the engine writes it (`inbox_mail::DraftAttachment`), for fixtures.
struct DraftAttachmentFixture: Sendable {
    var id: String
    var name: String
    var size: Int
    var mime: String = "image/png"
    var state = "Ready"

    var json: String {
        #"{"id":"\#(id)","name":"\#(name)","mime":"\#(mime)","size":\#(size),"blob":"blob-\#(id)","sha256":"","taken_ms":0,"state":"\#(state)"}"#
    }
}

// MARK: JSON the service sends

enum J {
    static func account(_ id: String, name: String, kind: String = "imap", address: String? = nil,
                        writable: Bool = true, canSend: Bool = true, sync: String = "\"Idle\"", trouble: String = "null",
                        backfill: String = "Complete", synced: Int64? = 1_796_000_000_000) -> String {
        let addr = address ?? "\(id)@mail.example"
        let rights = writable
            ? #"{"read":true,"star":true,"flag_folders":[],"archive":"Archive","trash":"Trash","labels":[],"folders":[],"upgrade":false}"#
            : #"{"read":false,"star":false,"flag_folders":[],"archive":null,"trash":null,"labels":[],"folders":[],"upgrade":false}"#
        let s = synced.map(String.init) ?? "null"
        return """
        {"info":{"id":"\(id)","name":"\(name)","kind":"\(kind)","owner":"me","address":"\(addr)","hue":0,"filing":"folders"},
         "inventory":{"messages":10,"of_about":null,"eta":null,"paused":null},
         "rights":{"can_send":\(canSend),"open":true,"mark":"Remote","star":"Remote","archive":"Remote","trash":"Remote","remote_writes":true,"server":[]},
         "write_rights":\(rights),"sync":\(sync),"trouble":\(trouble),"backfill":"\(backfill)",
         "pending_changes":0,"last_synced_ms":\(s),"last_checked_ms":\(s),
         "identities":[{"address":"\(addr)","name":"\(name) Person","default":true,"verified":true,"signature_html":"","signature":""}]}
        """
    }

    static func box(_ account: String, _ id: String, _ name: String, role: String, total: Int = 3, unread: Int = 1) -> String {
        #"{"account":"\#(account)","id":"\#(id)","name":"\#(name)","role":"\#(role)","count":{"total":\#(total),"unread":\#(unread)},"parent":null,"leaf":"\#(name)","depth":0,"hidden":false,"backfill":"Complete"}"#
    }

    static let standardAccounts = [account("work", name: "Work"), account("home", name: "Home", kind: "google", writable: false)]
    static let standardBoxes = [
        box("work", "work:inbox", "Inbox", role: "inbox"), box("work", "work:receipts", "Receipts", role: "custom", total: 4, unread: 2),
        box("work", "work:trash", "Trash", role: "trash", total: 0, unread: 0), box("home", "home:inbox", "Inbox", role: "inbox"),
    ]
    static let standardUnified = [
        box("", "@inboxes", "Inbox", role: "inbox", total: 6, unread: 2), box("", "@starred", "Starred", role: "flagged"),
        box("", "@live", "All mail", role: "all"), box("", "@trash", "Trash", role: "trash"),
    ]

    static func directory(revision: UInt64 = 10, network: String = "Unmetered", accounts: [String] = standardAccounts,
                          boxes: [String] = standardBoxes, unified: [String] = standardUnified) -> String {
        """
        {"answer":{"Directory":{"repairing":false,"network":"\(network)","revision":\(revision),
         "accounts":[\(accounts.joined(separator: ","))],"boxes":[\(boxes.joined(separator: ","))],
         "unified":[\(unified.joined(separator: ","))],"inbox":{"total":6,"unread":2},"starred":{"total":1,"unread":0}}}}
        """
    }

    static func summary(_ account: String, _ id: String, subject: String = "Hello", unread: Bool = true, starred: Bool = false,
                        date: Int64 = 1_796_000_000_000, participants: String = "Ana Duarte") -> String {
        """
        {"key":{"account":"\(account)","id":"\(id)"},
         "facts":{"account":"\(account)","id":"\(id)","subject":"\(subject)","date":\(date),"category":"People","team":false,
          "unread":\(unread),"starred":\(starred),"attachment":true,"invite":false,"messages":2,"sender":"Ana Duarte",
          "preview":"Preview of \(id)","sender_address":"ana@x.example","unread_count":1,"draft":false,"basis":"","arrived_at":null},
         "participants":"\(participants)","people":[],"lead":"Ana","mailboxes":["\(account):inbox"],"fresh":false}
        """
    }

    static func view(revision: UInt64 = 10, rows: [String], next: String? = nil, important: (Int, Int) = (3, 1), other: (Int, Int) = (5, 2)) -> String {
        let n = next.map { "\"\($0)\"" } ?? "null"
        return """
        {"answer":{"View":{"first_ordinal":0,"first_conversation":0,"revision":\(revision),"epoch":1,"title":"Inbox",
         "rows_total":\(rows.count),"count":{"total":8,"unread":3},
         "rows":[{"Heading":{"key":"h:1","label":"Today","count":1}},\(rows.map { #"{"Thread":\#($0)}"# }.joined(separator: ","))],
         "next":\(n),
         "sections":[{"id":"important","name":"Important","count":{"total":\(important.0),"unread":\(important.1)}},
                     {"id":"other","name":"Other","count":{"total":\(other.0),"unread":\(other.1)}}],
         "tabs":[],"active_tab":"important"}}}
        """
    }

    static func message(_ id: String, from: String = "Ana Duarte", address: String = "ana@x.example", text: String? = "Hi there.\r\n",
                        unread: Bool = false, fromMe: Bool = false, to: String = "work@mail.example", fetchable: Bool = true) -> String {
        let state = text == nil ? #"{"NotFetched":{"parts_known":true}}"# : #""Here""#
        let body = text.map { "\"\($0.replacingOccurrences(of: "\r\n", with: "\\r\\n"))\"" } ?? "null"
        return """
        {"text_cut":null,"from_raw":"\(from)","text":\(state),"from_me":\(fromMe),"content":"NotLoaded","markup":[],
         "header":{"starred":false,"size_estimate":1600,"unread":\(unread),"parts":[],"mailboxes":[],"id":"\(id)","date":1796000000000,
          "from":{"name":"\(from)","address":"\(address)"},"to":[{"name":"Work Person","address":"\(to)"}],"cc":[],
          "preview":"Preview \(id)","quoted":null,"attachments":[{"id":"p1","name":"plan.pdf","size":2048,"mime":"application/pdf","downloadable":true,"inline":false,"cached":false}],
          "fetchable":\(fetchable),"text":\(body),"clipped":false}}
        """
    }

    static func reader(_ account: String, _ id: String, revision: UInt64 = 11, title: String = "Hello", messages: [String]) -> String {
        """
        {"answer":{"Reader":{"failed":0,"ready":1,"key":{"account":"\(account)","id":"\(id)"},"title":"\(title)",
         "revision":\(revision),"total":\(messages.count),"messages":[\(messages.joined(separator: ","))],"next":null}}}
        """
    }

    static func draft(_ id: String, revision: Int64, to: [String] = [], subject: String = "", body: String = "",
                      mode: String = "New", thread: String? = nil,
                      files: [DraftAttachmentFixture] = []) -> String {
        #"{"answer":{"Draft":\#(draftObject(id, revision: revision, to: to, subject: subject, body: body, mode: mode, thread: thread, files: files))}}"#
    }

    /// A draft's own JSON, for the answers that carry one inside another (`Attached`, `Submission`).
    static func draftObject(_ id: String, revision: Int64, to: [String] = [], subject: String = "", body: String = "",
                            mode: String = "New", thread: String? = nil,
                            files: [DraftAttachmentFixture] = []) -> String {
        let t = thread.map { "\"\($0)\"" } ?? "null"
        let list = to.map { "\"\($0)\"" }.joined(separator: ",")
        let atts = files.map(\.json).joined(separator: ",")
        return """
        {"server":"Local","quote":"","from":"work@mail.example","id":"\(id)","account":"work","revision":\(revision),
         "mode":"\(mode)","fields":{"to":[\(list)],"cc":[],"bcc":[],"subject":"\(subject)","body":"\(body)"},
         "thread":\(t),"parent_id":null,"refs":[],"attachments":[\(atts)]}
        """
    }

    /// A file row as the engine writes it (`inbox_mail::DraftAttachment`).
    static func file(_ id: String, _ name: String, _ size: Int, mime: String = "image/png") -> DraftAttachmentFixture {
        DraftAttachmentFixture(id: id, name: name, size: size, mime: mime)
    }

    /// `Attached`: the new file and the draft (`draftObject`) at its new revision.
    static func attached(_ file: DraftAttachmentFixture, draft: String) -> String {
        #"{"answer":{"Attached":{"attachment":\#(file.json),"draft":\#(draft)}}}"#
    }

    static func fault(_ name: String) -> String { #"{"fault":"\#(name)"}"# }

    static func submission(id: Int64, draft: String, due: Int64) -> String {
        """
        {"answer":{"Submission":{"waiting":{"reason":"held","next_try_ms":\(due)},"draft":\(draftBody(draft)),
         "sender":"work@mail.example","id":\(id),"account":"work","state":"held","due_ms":\(due),"mid":"m@x","filing":"none","reply":false,"confirmed":false}}}
        """
    }

    private static func draftBody(_ id: String) -> String {
        #"{"server":"Local","quote":"","from":"work@mail.example","id":"\#(id)","account":"work","revision":3,"mode":"New","fields":{"to":["ana@x.example"],"cc":[],"bcc":[],"subject":"Plans","body":"Hi"},"thread":null,"refs":[],"attachments":[]}"#
    }

    static func answer(_ unit: String) -> String { #"{"answer":"\#(unit)"}"# }

    static let hello = #"{"type":"hello","protocol":1,"version":"t","local":false,"account_count":2,"server":"s_0011223344556677","mesh_revision":1}"#
    static let ready = #"{"type":"ready"}"#
}

// MARK: A Mac that answers as scripted

/// `HTTPTransport` standing in for the service: `/api/command` by command name through a
/// handler, `/api/mesh`, and `/api/events` streams the test feeds.
final class FakeMac: HTTPTransport, @unchecked Sendable {
    enum Reply: Sendable {
        case json(String)
        case status(Int)
        case fail
    }

    struct Sent: Sendable {
        let path: String
        let name: String?
        let command: JSONValue?
        let bearer: String?
    }

    typealias Handler = @Sendable (_ name: String, _ command: JSONValue, _ bearer: String?) -> Reply

    private let lock = NSLock()
    private var _sent: [Sent] = []
    private var handler: Handler
    private var streams: [AsyncThrowingStream<StreamPart, any Error>.Continuation] = []
    private var _streamRequests = 0
    /// The status a new event stream answers with, by its index.
    var streamStatus: @Sendable (Int, String?) -> Int = { _, _ in 200 }
    /// Sends hello and ready on each new stream.
    var greets = true
    var macName = "Studio Mac"
    /// Requests to anything but the command endpoint and the mesh ("DELETE /api/…"), in order.
    private var _other: [String] = []
    var other: [String] { lock.withLock { _other } }
    /// How long those take to answer (a Mac that's gone: long).
    var otherDelay: Duration = .zero
    /// How long a command takes to answer, by its name and how many of that name came before it.
    var commandDelay: @Sendable (_ name: String, _ index: Int) -> Duration = { _, _ in .zero }

    init(_ handler: @escaping Handler) { self.handler = handler }

    func answer(_ handler: @escaping Handler) { lock.withLock { self.handler = handler } }

    var sent: [Sent] { lock.withLock { _sent } }
    func commands(_ name: String) -> [JSONValue] { sent.filter { $0.name == name }.compactMap(\.command) }
    var streamRequests: Int { lock.withLock { _streamRequests } }

    static func name(of body: JSONValue) -> (String, JSONValue)? {
        guard let command = body["command"] else { return nil }
        switch command {
        case .string(let s): return (s, .null)
        case .object(let o): return o.first.map { ($0.key, $0.value) }
        default: return nil
        }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        let path = request.url?.path ?? ""
        let bearer = RenewingTransport.bearer(of: request)
        if path == "/api/mesh" {
            lock.withLock { _sent.append(Sent(path: path, name: nil, command: nil, bearer: bearer)) }
            let body = #"{"self":"s_0011223344556677","servers":[{"id":"s_0011223344556677","name":"\#(macName)"}]}"#
            return (Data(body.utf8), HTTPResponseHead(status: 200))
        }
        if path != "/api/command" {
            let method = request.httpMethod ?? "GET"
            lock.withLock { _other.append("\(method) \(path)") }
            if otherDelay > .zero { try await Task.sleep(for: otherDelay) }
            if method == "DELETE" { return (Data(), HTTPResponseHead(status: 204)) }
        }
        guard path == "/api/command", let data = request.httpBody, let body = try? JSONValue.parse(data),
              let (name, command) = Self.name(of: body) else {
            return (Data(), HTTPResponseHead(status: 404))
        }
        let (h, wait) = lock.withLock { () -> (Handler, Duration) in
            let index = _sent.filter { $0.name == name }.count
            _sent.append(Sent(path: path, name: name, command: command, bearer: bearer))
            return (handler, commandDelay(name, index))
        }
        if wait > .zero { try await Task.sleep(for: wait) }
        switch h(name, command, bearer) {
        case .json(let s): return (Data(s.utf8), HTTPResponseHead(status: 200))
        case .status(let s): return (Data(), HTTPResponseHead(status: s))
        case .fail: throw URLError(.timedOut)
        }
    }

    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) {
        throw URLError(.unsupportedURL)
    }

    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> {
        let bearer = RenewingTransport.bearer(of: request)
        let (index, status, greet) = lock.withLock { () -> (Int, Int, Bool) in
            let i = _streamRequests
            _streamRequests += 1
            return (i, streamStatus(i, bearer), greets)
        }
        return AsyncThrowingStream { c in
            c.yield(.head(HTTPResponseHead(status: status)))
            guard status == 200 else {
                c.finish()
                return
            }
            if greet {
                c.yield(.bytes(Data("data: \(J.hello)\n\ndata: \(J.ready)\n\n".utf8)))
            }
            self.lock.withLock {
                while self.streams.count < index { self.streams.append(AsyncThrowingStream<StreamPart, any Error>.makeStream().continuation) }
                if self.streams.count == index { self.streams.append(c) } else { self.streams[index] = c }
            }
        }
    }

    /// One frame on the newest stream.
    func push(_ json: String) {
        let c = lock.withLock { streams.last }
        c?.yield(.bytes(Data("data: \(json)\n\n".utf8)))
    }

    /// The newest stream ends, as a dropped connection does.
    func drop() {
        let c = lock.withLock { streams.last }
        c?.finish()
    }
}

/// A bearer that renews to `renewsTo`, or can't.
actor ScriptedAuth: LiveAuth {
    private(set) var current: String
    private(set) var renewals = 0
    private let renewsTo: String?

    init(_ token: String, renewsTo: String?) {
        current = token
        self.renewsTo = renewsTo
    }

    func token() async throws -> String { current }

    func renew(rejected: String) async throws -> String {
        // As the session manager: a 401 for a bearer already replaced doesn't renew again.
        if rejected != current { return current }
        renewals += 1
        guard let next = renewsTo else { throw AuthError.unknownOrRemovedDevice }
        current = next
        return next
    }
}

actor Counter {
    private(set) var value = 0
    func bump() { value += 1 }
}

func service(_ mac: FakeMac, auth: any LiveAuth = StaticTokenAuth("tok"), pins: [String] = [],
             lost: @escaping @Sendable () async -> Void = {}) -> LiveMailService {
    LiveMailService(baseURL: URL(string: "https://mac.example")!, auth: auth, transport: mac,
                    options: .init(pinnedLabels: pins, coalesce: .zero,
                                   reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5)),
                    onAdmissionLost: lost)
}

/// The standard answers: a directory, a view, a reader; tests override by name.
func standard(_ name: String, _ command: JSONValue, revision: UInt64 = 10) -> FakeMac.Reply {
    switch name {
    case "Directory": return .json(J.directory(revision: revision))
    case "DraftRows": return .json(#"{"answer":{"DraftRows":[]}}"#)
    case "View": return .json(J.view(revision: revision, rows: [J.summary("work", "t1"), J.summary("home", "t2", unread: false)]))
    case "Reader": return .json(J.reader("work", "t1", messages: [J.message("m1"), J.message("m2", text: nil, unread: true)]))
    case "Hydrate": return .json(J.answer("Hydrated"))
    case "NewMail": return .json(#"{"answer":{"Arrivals":{"items":[],"last":5}}}"#)
    default: return .json(J.fault("Invalid"))
    }
}

// MARK: Sign-in, as a Mac answers it

let testServerID = "s_0011223344556677"

/// `AuthHTTPClient` for pairing with a link that has no server id: spend, info, mesh, claim; and
/// sign-out.
actor FakeAuthHTTP: AuthHTTPClient {
    private(set) var paths: [String] = []
    var revokeStatus = 204
    /// Whether the key challenge works (a Mac that still knows this device) or answers 401 (one
    /// that doesn't).
    var challengeWorks = false

    func setRevokeStatus(_ s: Int) { revokeStatus = s }
    func setChallengeWorks(_ works: Bool) { challengeWorks = works }

    private func session(_ id: String, token: String) -> AuthHTTPResponse {
        let expires = UInt64(Date().timeIntervalSince1970) + 3_600
        return AuthHTTPResponse(status: 200, body: Data(#"{"token":"\#(token)","expires":\#(expires),"device":{"id":"\#(id)","kind":"token"}}"#.utf8))
    }

    func send(_ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int) async throws -> AuthHTTPResponse {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        paths.append("\(method) \(path.hasPrefix("/auth/connect/") ? "/auth/connect/…" : path)")
        switch (method, path) {
        case ("POST", let p) where p.hasPrefix("/auth/connect/"):
            return session("d22997ff8f241b8c", token: "bootstrap")
        case ("GET", "/api/info"):
            return AuthHTTPResponse(status: 200, body: Data(#"{"protocol":1}"#.utf8))
        case ("GET", "/api/mesh"):
            return AuthHTTPResponse(status: 200, body: Data(#"{"self":"\#(testServerID)","devices":[],"servers":[]}"#.utf8))
        case ("POST", "/api/devices/key"):
            let fields = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            let point = try unwrap(Base64URL.decode(fields["key"] ?? ""))
            return session(try DeviceIdentity.id(for: point), token: "claimed")
        case ("POST", "/auth/key/challenge"):
            guard challengeWorks else {
                // A Mac that no longer knows this device.
                return AuthHTTPResponse(status: 401)
            }
            let nonce = Base64URL.encode(Data(repeating: 7, count: 32))
            return AuthHTTPResponse(status: 200, body: Data(#"{"server":"\#(testServerID)","expires_in":30,"nonce":"\#(nonce)"}"#.utf8))
        case ("POST", "/auth/key/session"):
            let fields = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            return session(fields["device"] ?? "", token: "renewed")
        case ("DELETE", _):
            return AuthHTTPResponse(status: revokeStatus)
        default:
            return AuthHTTPResponse(status: 404)
        }
    }
}

let loopbackLink = "http://127.0.0.1:49790/auth/connect/ABCDEFGHIJKLMNOPQRSTUA"
