import Foundation
import Testing
import InboxAPI
import InboxPush
import InboxUI
@testable import InboxLive

/// The Mac's /api/push, stubbed: what was asked, and canned answers.
final class PushMac: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    var status = 200
    var answer = Data(#"{"registration":null}"#.utf8)

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        lock.withLock { requests.append(request) }
        return (answer, HTTPResponseHead(status: status))
    }

    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) { throw URLError(.unsupportedURL) }
    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> { AsyncThrowingStream { $0.finish() } }
}

@Suite struct PushClientTests {
    let base = URL(string: "https://route.tunnel.example")!

    @Test func registersTheTokenAndChoicesAsTheMacExpects() async throws {
        let mac = PushMac()
        let client = PushClient(baseURL: base, auth: StaticTokenAuth("session-token"), transport: mac)
        var prefs = PushPreferences(previews: false)
        prefs.set(.init(alerts: .people), for: "gmail")
        try await client.register(token: Data([0xAB, 0x01, 0xFF]), environment: .development, topic: "com.example.boxmail", prefs: prefs)
        let r = try #require(mac.requests.first)
        #expect(r.httpMethod == "PUT")
        #expect(r.url?.absoluteString == "https://route.tunnel.example/api/push")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        let body = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
        #expect(body["token"] as? String == "ab01ff")
        #expect(body["environment"] as? String == "development")
        #expect(body["topic"] as? String == "com.example.boxmail")
        let sent = try #require(body["prefs"] as? [String: Any])
        #expect(sent["previews"] as? Bool == false)
        #expect(((sent["accounts"] as? [String: Any])?["gmail"] as? [String: Any])?["alerts"] as? String == "people")
    }

    @Test func unregistersAndReadsBack() async throws {
        let mac = PushMac()
        let client = PushClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        mac.status = 204
        try await client.unregister()
        #expect(mac.requests.last?.httpMethod == "DELETE")
        mac.status = 200
        mac.answer = Data(#"{"registration":{"device":"d","token":"ab","environment":"production","topic":"x","prefs":{"previews":false,"vip":["a@b.co"]},"updated_ms":1}}"#.utf8)
        let kept = try await client.preferences()
        #expect(kept?.previews == false)
        #expect(kept?.vip == ["a@b.co"])
    }

    @Test func anOlderMacSaysSo() async throws {
        let mac = PushMac()
        mac.status = 404
        let client = PushClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: PushClientError.unsupported) {
            try await client.register(token: Data([1]), environment: .production, topic: "x", prefs: PushPreferences())
        }
    }

    @Test func aNotificationOpensTheConversationTheListShows() {
        let target = PushPayload.Target(account: "nightmail", conversation: "nightmail:t:abc")
        let id = PushLink.conversationID(target)
        #expect(LiveID.key(id) == WireKey(account: WireAccountID("nightmail"), id: WireConversationID("nightmail:t:abc")))
        #expect(PushLink.target(id) == target)
        #expect(PushLink.accountID(target) == InboxUI.AccountID("nightmail"))
    }

    @Test func aLinkAppendsToTheRegistrationWithoutRevivingExpiredHandoffs() async throws {
        let mac = PushMac()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let kept = try #require(LinkHandoff(url: "https://example.com/kept", now: now))
        let expired = try #require(LinkHandoff(url: "https://example.com/expired", now: now.addingTimeInterval(-601)))
        let registration = PushPreferences(handoffs: [expired, kept])
        mac.answer = try JSONSerialization.data(withJSONObject: ["registration": ["prefs": registration.jsonObject()]])
        let client = PushClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        let request = LinkHandoffRequest(url: URL(string: "https://example.com/checkout?q=1")!, title: "Checkout",
                                         from: "sender@example.com", subject: "Order")
        try await client.requestHandoff(request, token: Data([1]), environment: .production, topic: "x",
                                        prefs: PushPreferences(previews: false), now: now)
        #expect(mac.requests.map(\.httpMethod) == ["GET", "PUT"])
        let body = try #require(mac.requests.last?.httpBody)
        struct Body: Decodable { var prefs: PushPreferences }
        let prefs = try JSONDecoder().decode(Body.self, from: body).prefs
        #expect(!prefs.previews)
        #expect(prefs.handoffs.count == 2 && prefs.handoffs.first == kept)
        let added = try #require(prefs.handoffs.last)
        #expect(added.url == request.url.absoluteString && added.title == request.title)
        #expect(added.from == request.from && added.subject == request.subject)
        #expect(added.at == 1_800_000_000_000)
    }

    @Test func aLinkCannotCreateARegistrationAndAnOlderMacIsReported() async throws {
        let mac = PushMac()
        let client = PushClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        let request = LinkHandoffRequest(url: URL(string: "https://example.com/")!)
        await #expect(throws: PushClientError.notRegistered) {
            try await client.requestHandoff(request, token: Data([1]), environment: .production, topic: "x", prefs: PushPreferences())
        }
        mac.status = 404
        await #expect(throws: PushClientError.unsupported) {
            try await client.requestHandoff(request, token: Data([1]), environment: .production, topic: "x", prefs: PushPreferences())
        }
        #expect(mac.requests.map(\.httpMethod) == ["GET", "GET"])
    }

    @Test func anOrdinaryRegistrationWriteAlsoExpiresHandoffs() async throws {
        let mac = PushMac()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expired = try #require(LinkHandoff(url: "https://example.com/expired", now: now.addingTimeInterval(-601)))
        let client = PushClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        try await client.register(token: Data([1]), environment: .production, topic: "x",
                                  prefs: PushPreferences(handoffs: [expired]), now: now)
        let body = try #require(mac.requests.last?.httpBody)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((object["prefs"] as? [String: Any])?["handoffs"] == nil)
    }
}
