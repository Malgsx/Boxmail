import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// The Mac's /api/ask, stubbed: what was asked, and answers in turn (the last one repeats).
final class AskMac: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    var replies: [(Int, String)] = [(202, "")]

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        let (status, body) = lock.withLock { () -> (Int, String) in
            requests.append(request)
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
        return (Data(body.utf8), HTTPResponseHead(status: status))
    }

    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) { throw URLError(.unsupportedURL) }
    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> { AsyncThrowingStream { $0.finish() } }
}

@Suite struct AskClientTests {
    let base = URL(string: "https://route.tunnel.example")!
    let id = UUID(uuidString: "6f9619ff-8b86-d011-b42d-00c04fc964ff")!

    @Test func sendsTheRequestAsTheMacExpects() async throws {
        let mac = AskMac()
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("session-token"), transport: mac)
        try await client.send(id: id, text: "  move all my Linear emails to the Technology folder \n")
        let r = try #require(mac.requests.first)
        #expect(r.httpMethod == "POST")
        #expect(r.url?.absoluteString == "https://route.tunnel.example/api/ask")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
        #expect(body.count == 2)
        #expect(body["id"] as? String == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
        #expect(body["text"] as? String == "move all my Linear emails to the Technology folder")
        #expect(String(decoding: r.httpBody ?? Data(), as: UTF8.self)
                == #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff","text":"move all my Linear emails to the Technology folder"}"#)
    }

    @Test func textMustBeOneToTwoThousandCharacters() async throws {
        let mac = AskMac()
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: AskError.invalidText) { try await client.send(id: id, text: "  \n ") }
        await #expect(throws: AskError.invalidText) { try await client.send(id: id, text: String(repeating: "a", count: 2001)) }
        #expect(mac.requests.isEmpty, "nothing goes to the Mac that it would refuse")
        try await client.send(id: id, text: String(repeating: "a", count: 2000))
        // Counted as the Mac counts (Unicode scalars): a flag is two.
        await #expect(throws: AskError.invalidText) { try await client.send(id: id, text: String(repeating: "🇬🇧", count: 1001)) }
        try await client.send(id: id, text: String(repeating: "🇬🇧", count: 1000))
        #expect(mac.requests.count == 2)
    }

    @Test(arguments: [(404, AskError.unsupported), (405, .unsupported), (429, .busy), (401, .unauthorized), (500, .refused(500))])
    func eachRefusalOfASend(status: Int, error: AskError) async throws {
        let mac = AskMac()
        mac.replies = [(status, "")]
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: error) { try await client.send(id: id, text: "hello") }
    }

    @Test func a401IsRenewedOnceBeforeItCounts() async throws {
        let mac = AskMac()
        mac.replies = [(401, ""), (202, "")]
        let auth = ScriptedAuth("old", renewsTo: "new")
        let client = AskClient(baseURL: base, auth: auth, transport: mac)
        try await client.send(id: id, text: "hello")
        #expect(mac.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer old", "Bearer new"])
        #expect(await auth.renewals == 1)
    }

    @Test func readsEachState() async throws {
        let mac = AskMac()
        mac.replies = [
            (200, #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff","state":"waiting","answer":null,"at":1800000000000}"#),
            (200, #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff","state":"working","answer":null,"at":1800000001000}"#),
            (200, #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff","state":"done","answer":"Moved 14 emails from Linear to Technology.","at":1800000009000}"#),
            (200, #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff","state":"failed","answer":"There's no Technology folder.","at":1800000009000}"#),
            (200, #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff","state":"thinking","answer":null}"#),
        ]
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        #expect(try await client.status(id: id) == AskStatus(state: .waiting))
        #expect(try await client.status(id: id) == AskStatus(state: .working))
        #expect(try await client.status(id: id) == AskStatus(state: .done, answer: "Moved 14 emails from Linear to Technology."))
        #expect(try await client.status(id: id) == AskStatus(state: .failed, answer: "There's no Technology folder."))
        #expect(try await client.status(id: id) == AskStatus(state: .working), "an unknown state is still under way")
        let r = try #require(mac.requests.first)
        #expect(r.httpMethod == "GET")
        #expect(r.httpBody == nil)
        #expect(r.url?.absoluteString == "https://route.tunnel.example/api/ask/6f9619ff-8b86-d011-b42d-00c04fc964ff")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test(arguments: [(404, AskError.expired), (401, .unauthorized), (405, .unsupported), (429, .busy), (503, .refused(503))])
    func eachRefusalOfALook(status: Int, error: AskError) async throws {
        let mac = AskMac()
        mac.replies = [(status, "")]
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: error) { _ = try await client.status(id: id) }
    }

    @Test func aGarbledAnswerIsAnError() async throws {
        let mac = AskMac()
        mac.replies = [(200, "<html>")]
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: (any Error).self) { _ = try await client.status(id: id) }
    }

    @MainActor
    @Test func theModelFollowsARequestThroughTheClient() async throws {
        let mac = AskMac()
        mac.replies = [
            (202, ""),
            (200, #"{"id":"x","state":"waiting","answer":null,"at":1}"#),
            (200, #"{"id":"x","state":"working","answer":null,"at":2}"#),
            (200, #"{"id":"x","state":"done","answer":"Moved 14 emails from Linear to Technology.","at":3}"#),
        ]
        let client = AskClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        var reloads = 0
        let model = AskModel(asker: client, interval: .milliseconds(1), makeID: { self.id }, onFinished: { reloads += 1 })
        #expect(await model.submit("Move all my Linear emails to the Technology folder"))
        await model.follow()
        #expect(model.phase == .answered(try #require(model.request), "Moved 14 emails from Linear to Technology."))
        #expect(reloads == 1)
        #expect(mac.requests.map(\.httpMethod) == ["POST", "GET", "GET", "GET"])
    }
}