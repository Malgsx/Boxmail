import Foundation
import InboxAPI
import InboxAuth
import InboxUI

/// Read receipts on the paired Mac (`/api/receipts`): whether it tracks sent mail, and which of
/// a conversation's sent messages were opened. Same address, bearer and renewal as the rest of
/// the Mac's API.
public actor ReceiptClient: ReceiptSource {
    /// The Mac in use; another after `rebind`.
    public private(set) var baseURL: URL
    private var auth: any LiveAuth
    private var transport: any HTTPTransport
    /// What the Mac last said it can do: `ask_by_default` goes only to a Mac that lists "mdn"
    /// (an older one refuses a field it doesn't know with a 400).
    private var signals: [String]?

    public init(baseURL: URL, auth: any LiveAuth, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.auth = auth
        self.transport = RenewingTransport(inner: transport, auth: auth)
    }

    /// Goes on at another of the person's Macs, with its own session there. A request already out
    /// finishes or fails where it went; nothing is sent again.
    public func rebind(baseURL: URL, auth: any LiveAuth, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.auth = auth
        self.transport = RenewingTransport(inner: transport, auth: auth)
        signals = nil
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
        } catch let error as AuthError where Admission.lost(error) {
            throw ReceiptError.unauthorized
        }
        switch head.status {
        case 200, 204: return (data, head)
        case 404, 405: throw ReceiptError.unsupported
        case 401: throw ReceiptError.unauthorized
        default: throw ReceiptError.refused(head.status)
        }
    }

    /// `{"enabled", "ready"?, "signals"?, "ask_by_default"?}`; what an older Mac leaves out is
    /// taken as ready, no other signals, not asking.
    public func settings() async throws -> ReceiptSettings {
        let (data, _) = try await exchange(try await request("GET", url: baseURL.appendingPathComponent("api/receipts/settings")))
        let s = try Self.decodeSettings(data)
        signals = s.signals
        return s
    }

    static func decodeSettings(_ data: Data) throws -> ReceiptSettings {
        struct Wire: Decodable {
            var enabled: Bool
            var ready: Bool?
            var signals: [String]?
            var ask_by_default: Bool?
        }
        let w = try JSONDecoder().decode(Wire.self, from: data)
        return ReceiptSettings(enabled: w.enabled, ready: w.ready ?? true, signals: w.signals ?? [], askByDefault: w.ask_by_default ?? false)
    }

    /// `PUT {"ask_by_default": bool}`. Refused here, with nothing sent, unless the Mac has said it
    /// can ask for read receipts.
    public func setAskByDefault(_ ask: Bool) async throws {
        if signals == nil { _ = try await settings() }
        guard signals?.contains("mdn") == true else { throw ReceiptError.unsupported }
        let body = try JSONSerialization.data(withJSONObject: ["ask_by_default": ask])
        _ = try await exchange(try await request("PUT", url: baseURL.appendingPathComponent("api/receipts/settings"), body: body))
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
            struct Event: Decodable {
                var kind: String
                var at: Int64
                var who: String?
                var basis: String?
                var entry: String?
            }
            struct Message: Decodable {
                var message: String
                var sent_at: Int64
                var count: Int?
                var first: Int64?
                var last: Int64?
                var opens: [Open]?
                var tracked: Bool?
                var asked: Bool?
                var recipients: Int?
                var status: String?
                var status_at: Int64?
                var status_by: String?
                var events: [Event]?
            }
            var messages: [Message]
        }
        func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
        return try JSONDecoder().decode(Wire.self, from: data).messages.map { m in
            MessageReceipt(message: LiveID.message(WireMessageID(m.message)), sentAt: date(m.sent_at), count: m.count ?? 0,
                           first: m.first.map(date), last: m.last.map(date),
                           // A way this build doesn't know is counted as a plain open.
                           opens: (m.opens ?? []).map { .init(at: date($0.at), via: $0.via.flatMap(MessageReceipt.Open.Via.init) ?? .direct) },
                           // An older Mac lists only messages with the picture.
                           tracked: m.tracked ?? true, asked: m.asked ?? false, recipients: m.recipients,
                           // A status this build doesn't know: worked out as before.
                           status: m.status.flatMap(MessageReceipt.Status.init(rawValue:)),
                           statusAt: m.status_at.map(date), statusBy: m.status_by,
                           // Kinds this build doesn't know are left out.
                           events: (m.events ?? []).compactMap { e in
                               MessageReceipt.Event.Kind(rawValue: e.kind).map {
                                   .init(kind: $0, at: date(e.at), who: e.who ?? "", basis: e.basis,
                                         entry: e.entry.map { LiveID.message(WireMessageID($0)) })
                               }
                           })
        }
    }
}