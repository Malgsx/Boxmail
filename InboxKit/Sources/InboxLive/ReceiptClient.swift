import Foundation
import InboxAPI
import InboxAuth
import InboxUI

/// Read receipts on the paired Mac (`/api/receipts`): whether it tracks sent mail, and which of
/// a conversation's sent messages were opened. Same address, bearer and renewal as the rest of
/// the Mac's API.
public actor ReceiptClient: ReceiptSource {
    public nonisolated let baseURL: URL
    private let auth: any LiveAuth
    private let transport: any HTTPTransport

    public init(baseURL: URL, auth: any LiveAuth, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.auth = auth
        self.transport = RenewingTransport(inner: transport, auth: auth)
    }

    /// Percent-encodes a query value wholly (ids carry ':' and could carry '&', '+' or '=').
    static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// `api/receipts?account=…&conversation=…`, with the conversation's wire ids. Nil for a row that
    /// isn't a conversation on the Mac (a draft).
    static func receiptsURL(base: URL, conversation: InboxUI.ConversationID) -> URL? {
        guard let key = LiveID.key(conversation) else { return nil }
        var components = URLComponents(url: base.appendingPathComponent("api/receipts"), resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = "account=\(encode(key.account.rawValue))&conversation=\(encode(key.id.rawValue))"
        return components?.url
    }

    private func request(_ method: String, url: URL, body: Data? = nil) async throws -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func exchange(_ r: URLRequest) async throws -> (Data, HTTPResponseHead) {
        let (data, head): (Data, HTTPResponseHead)
        do {
            (data, head) = try await transport.data(for: r)
        } catch is AuthError {
            throw ReceiptError.unauthorized
        }
        switch head.status {
        case 200, 204: return (data, head)
        case 404, 405: throw ReceiptError.unsupported
        case 401: throw ReceiptError.unauthorized
        default: throw ReceiptError.refused(head.status)
        }
    }

    /// `{"enabled": bool, "ready": bool}`; a Mac that doesn't say `ready` is taken as ready.
    public func settings() async throws -> ReceiptSettings {
        let (data, _) = try await exchange(try await request("GET", url: baseURL.appendingPathComponent("api/receipts/settings")))
        return try Self.decodeSettings(data)
    }

    static func decodeSettings(_ data: Data) throws -> ReceiptSettings {
        struct Wire: Decodable {
            var enabled: Bool
            var ready: Bool?
        }
        let w = try JSONDecoder().decode(Wire.self, from: data)
        return ReceiptSettings(enabled: w.enabled, ready: w.ready ?? true)
    }

    public func setEnabled(_ enabled: Bool) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["enabled": enabled])
        _ = try await exchange(try await request("PUT", url: baseURL.appendingPathComponent("api/receipts/settings"), body: body))
    }

    public func receipts(for conversation: InboxUI.ConversationID) async throws -> [MessageReceipt] {
        guard let url = Self.receiptsURL(base: baseURL, conversation: conversation) else { return [] }
        let (data, _) = try await exchange(try await request("GET", url: url))
        return try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> [MessageReceipt] {
        struct Wire: Decodable {
            struct Open: Decodable {
                var at: Int64
                var via: String?
            }
            struct Message: Decodable {
                var message: String
                var sent_at: Int64
                var count: Int
                var first: Int64?
                var last: Int64?
                var opens: [Open]?
            }
            var messages: [Message]
        }
        func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
        return try JSONDecoder().decode(Wire.self, from: data).messages.map { m in
            MessageReceipt(message: LiveID.message(WireMessageID(m.message)), sentAt: date(m.sent_at), count: m.count,
                           first: m.first.map(date), last: m.last.map(date),
                           // A way this build doesn't know is counted as a plain open.
                           opens: (m.opens ?? []).map { .init(at: date($0.at), via: $0.via.flatMap(MessageReceipt.Open.Via.init) ?? .direct) })
        }
    }
}