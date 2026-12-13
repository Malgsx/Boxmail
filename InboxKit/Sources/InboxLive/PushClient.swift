import Foundation
import InboxAPI
import InboxAuth
import InboxPush
import InboxUI

/// Which of Apple's push services this build's device token is for: a Debug build's sandbox, or
/// production (TestFlight, the App Store). Set with the entitlement's aps-environment.
public enum PushEnvironment: String, Sendable {
    case development
    case production

    public static var thisBuild: PushEnvironment {
        #if DEBUG
        .development
        #else
        .production
        #endif
    }
}

public enum PushClientError: Error, Equatable {
    /// The Mac's Inbox is a version without push registrations.
    case unsupported
    case refused(Int)
    case notRegistered
    case invalidHandoffLink
}

/// This iPhone's push registration on the paired Mac (`/api/push`): where its notifications go
/// and what it wants to be told about. The Mac's notifier reads it; signing out removes it there.
public actor PushClient {
    /// The Mac in use; another after `rebind`.
    public private(set) var baseURL: URL
    private var auth: any LiveAuth
    private var transport: any HTTPTransport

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
    }

    public static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    private func request(_ method: String, body: Data? = nil) async throws -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent("api/push"), timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func check(_ head: HTTPResponseHead) throws {
        switch head.status {
        case 200, 204: return
        case 404, 405: throw PushClientError.unsupported
        case 401: throw InboxError.unauthorized
        default: throw PushClientError.refused(head.status)
        }
    }

    /// Leaves (or replaces) this iPhone's registration.
    public func register(token: Data, environment: PushEnvironment, topic: String, prefs: PushPreferences,
                         now: Date = Date()) async throws {
        var current = prefs
        current.pruneHandoffs(now: now)
        try current.fitHandoffsToRegistration()
        let body = try Self.body(token: token, environment: environment, topic: topic, prefs: current)
        let (_, head) = try await transport.data(for: try await request("PUT", body: body))
        try check(head)
    }

    /// Appends to the existing registration, never creates one on behalf of a handoff.
    /// The caller serializes this with its other registration writes.
    public func requestHandoff(_ link: LinkHandoffRequest, token: Data, environment: PushEnvironment,
                               topic: String, prefs: PushPreferences, now: Date = Date()) async throws {
        guard LinkPreviews.opensDirectly(link.url),
              let handoff = LinkHandoff(url: link.url.absoluteString, title: link.title,
                                        from: link.from, subject: link.subject, now: now) else {
            throw PushClientError.invalidHandoffLink
        }
        guard let kept = try await preferences() else { throw PushClientError.notRegistered }
        var outgoing = prefs
        outgoing.replaceHandoffs(with: kept)
        outgoing.pruneHandoffs(now: now)
        outgoing.appendHandoff(handoff)
        try await register(token: token, environment: environment, topic: topic, prefs: outgoing, now: now)
    }

    static func body(token: Data, environment: PushEnvironment, topic: String, prefs: PushPreferences) throws -> Data {
        let object: [String: Any] = ["token": hex(token), "environment": environment.rawValue, "topic": topic, "prefs": try prefs.jsonObject()]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Takes it away (notifications off, or forgetting the Mac).
    public func unregister() async throws {
        let (_, head) = try await transport.data(for: try await request("DELETE"))
        try check(head)
    }

    /// The preferences the Mac keeps for this iPhone, if it has a registration.
    public func preferences() async throws -> PushPreferences? {
        let (data, head) = try await transport.data(for: try await request("GET"))
        try check(head)
        struct Own: Decodable {
            struct Registration: Decodable { var prefs: PushPreferences }
            var registration: Registration?
        }
        return try JSONDecoder().decode(Own.self, from: data).registration?.prefs
    }
}

/// A notification's conversation, as the screens name it.
public enum PushLink {
    public static func conversationID(_ target: PushPayload.Target) -> InboxUI.ConversationID {
        LiveID.conversation(WireKey(account: WireAccountID(target.account), id: WireConversationID(target.conversation)))
    }

    public static func accountID(_ target: PushPayload.Target) -> InboxUI.AccountID {
        InboxUI.AccountID(target.account)
    }

    /// The notification's message, as the screens name it: what a conversation that moved is
    /// found by. Nil for an older notifier's payload.
    public static func messageID(_ target: PushPayload.Target) -> InboxUI.MessageID? {
        target.message.map { LiveID.message(WireMessageID($0)) }
    }

    /// The conversation's account and id on the Mac, from the screens' id (nil for a draft row).
    public static func target(_ id: InboxUI.ConversationID) -> PushPayload.Target? {
        LiveID.key(id).map { PushPayload.Target(account: $0.account.rawValue, conversation: $0.id.rawValue) }
    }
}
