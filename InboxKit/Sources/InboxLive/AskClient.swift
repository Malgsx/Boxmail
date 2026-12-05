import Foundation
import InboxAPI
import InboxAuth
import InboxUI

/// The ask box's requests on the paired Mac (`/api/ask`): one is left with `POST`, then looked at
/// with `GET /api/ask/<id>` until the Mac's agent is done with it. Same address, bearer and
/// renewal as the rest of the Mac's API.
public actor AskClient: MacAsker {
    public nonisolated let baseURL: URL
    private let auth: any LiveAuth
    private let transport: any HTTPTransport

    public init(baseURL: URL, auth: any LiveAuth, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.auth = auth
        self.transport = RenewingTransport(inner: transport, auth: auth)
    }

    /// The request's id as the Mac writes it: lower-case, hyphenated.
    static func wire(_ id: UUID) -> String { id.uuidString.lowercased() }

    private func request(_ method: String, path: String, body: Data? = nil) async throws -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// One exchange. A 401 the session couldn't renew past (the sign-in is gone or refused)
    /// counts as unauthorized, as the Mac's own 401 does.
    private func exchange(_ r: URLRequest) async throws -> (Data, HTTPResponseHead) {
        do {
            return try await transport.data(for: r)
        } catch let error as AuthError where Admission.lost(error) {
            throw AskError.unauthorized
        }
    }

    static let jsonOptions: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]

    /// The screen as the Mac reads it: wire account and conversation ids (not the screens' own),
    /// `null` for no account or tab. Rows that aren't conversations on the Mac (drafts) are left out.
    static func contextObject(_ context: AskContext) -> [String: Any] {
        let items: [[String: Any]] = context.items.compactMap { item in
            guard let key = LiveID.key(item.conversation) else { return nil }
            return ["account": key.account.rawValue, "id": key.id.rawValue, "from": item.from,
                    "subject": item.subject, "unread": item.unread]
        }
        return ["screen": context.screen.rawValue, "title": context.title,
                "account": context.account.map { LiveID.account($0).rawValue as Any } ?? NSNull(),
                "tab": context.tab.map { $0 as Any } ?? NSNull(),
                "selected": context.selected, "items": items]
    }

    /// The context within the Mac's 8 KiB, rows dropped from the end until it fits; nil when
    /// there's none (or even its bare shape is too big).
    static func fittedContext(_ context: AskContext?) throws -> [String: Any]? {
        guard let context else { return nil }
        let fitted = try context.fitted { try JSONSerialization.data(withJSONObject: contextObject($0), options: jsonOptions) }
        return fitted.map { contextObject($0.0) }
    }

    static func body(id: UUID, text: String, context: AskContext? = nil) throws -> Data {
        var object: [String: Any] = ["id": wire(id), "text": text]
        if let screen = try fittedContext(context) { object["context"] = screen }
        return try JSONSerialization.data(withJSONObject: object, options: jsonOptions)
    }

    /// `POST /api/ask` (202). Text is trimmed and must be 1 to 2,000 characters; the screen goes
    /// along as `context` when there is one.
    public func send(id: UUID, text: String, context: AskContext?) async throws {
        guard let text = AskLimit.prepared(text) else { throw AskError.invalidText }
        let r = try await request("POST", path: "api/ask", body: try Self.body(id: id, text: text, context: context))
        let (data, head) = try await exchange(r)
        switch head.status {
        case 200, 201, 202: return
        case 404, 405: throw AskError.unsupported
        case 429: throw AskError.busy
        case 401: throw AskError.unauthorized
        case 400 where Self.refusedContext(data): throw AskError.context
        case 400, 413, 422: throw AskError.invalidText
        default: throw AskError.refused(head.status)
        }
    }

    /// `GET /api/ask/<id>`: `{"id","state","answer","at"}`; 404 once the Mac has let it go.
    public func status(id: UUID) async throws -> AskStatus {
        let (data, head) = try await exchange(try await request("GET", path: "api/ask/\(Self.wire(id))"))
        switch head.status {
        case 200: return try Self.status(from: data)
        case 404: throw AskError.expired
        case 405: throw AskError.unsupported
        case 429: throw AskError.busy
        case 401: throw AskError.unauthorized
        default: throw AskError.refused(head.status)
        }
    }

    /// A 400 whose body is `{"error":"context"}`.
    static func refusedContext(_ data: Data) -> Bool {
        struct Refusal: Decodable { var error: String }
        return (try? JSONDecoder().decode(Refusal.self, from: data))?.error == "context"
    }

    static func status(from data: Data) throws -> AskStatus {
        struct Wire: Decodable {
            var state: String
            var answer: String?
        }
        let wire = try JSONDecoder().decode(Wire.self, from: data)
        // A state this build doesn't know yet is still under way.
        let state = AskStatus.State(rawValue: wire.state) ?? .working
        return AskStatus(state: state, answer: wire.answer)
    }
}