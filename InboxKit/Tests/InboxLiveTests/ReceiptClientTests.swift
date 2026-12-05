import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

@Suite struct ReceiptClientTests {
    let base = URL(string: "https://route.tunnel.example")!

    private func conversation(_ account: String, _ id: String) -> InboxUI.ConversationID {
        LiveID.conversation(WireKey(account: WireAccountID(account), id: WireConversationID(id)))
    }

    @Test func asksForTheConversationByItsWireIDs() async throws {
        let mac = AskMac()
        mac.replies = [(200, #"{"messages":[]}"#)]
        let client = ReceiptClient(baseURL: base, auth: StaticTokenAuth("session-token"), transport: mac)
        let list = try await client.receipts(for: conversation("work", "work:t:a&b=c+d"))
        #expect(list.isEmpty)
        let r = try #require(mac.requests.first)
        #expect(r.httpMethod == "GET")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        #expect(r.url?.absoluteString == "https://route.tunnel.example/api/receipts?account=work&conversation=work%3At%3Aa%26b%3Dc%2Bd")
        let items = URLComponents(url: try #require(r.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first { $0.name == "conversation" }?.value == "work:t:a&b=c+d")
    }

    @Test func aDraftRowAsksNothing() async throws {
        let mac = AskMac()
        let client = ReceiptClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        #expect(try await client.receipts(for: InboxUI.ConversationID("draft:d1")).isEmpty)
        #expect(mac.requests.isEmpty)
    }

    @Test func decodesEachMessageAndItsOpens() throws {
        let json = #"""
        {"messages":[
          {"message":"m-1","sent_at":1800000000000,"count":0,"first":null,"last":null,"opens":[]},
          {"message":"m-2","sent_at":1800000000000,"count":2,"first":1800000060000,"last":1800000120000,
           "opens":[{"at":1800000060000,"via":"apple"},{"at":1800000120000,"via":"google"}]},
          {"message":"m-3","sent_at":1800000000000,"count":1,"first":1800000030000,"last":1800000030000,
           "opens":[{"at":1800000030000,"via":"carrier-pigeon"}]}
        ]}
        """#
        let list = try ReceiptClient.decode(Data(json.utf8))
        #expect(list.map(\.message.rawValue) == ["m-1", "m-2", "m-3"])
        #expect(list[0].count == 0 && list[0].first == nil && list[0].opens.isEmpty)
        #expect(list[1].sentAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(list[1].first == Date(timeIntervalSince1970: 1_800_000_060) && list[1].last == Date(timeIntervalSince1970: 1_800_000_120))
        #expect(list[1].opens.map(\.via) == [.apple, .google])
        #expect(list[2].opens.map(\.via) == [.direct], "an unknown way counts as a plain open")
        #expect(list[1].message == InboxUI.MessageID("m-2"), "message ids are the wire ids")
    }

    @Test(arguments: [(404, ReceiptError.unsupported), (405, .unsupported), (401, .unauthorized), (500, .refused(500))])
    func eachRefusal(status: Int, error: ReceiptError) async throws {
        let mac = AskMac()
        mac.replies = [(status, "")]
        let client = ReceiptClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: error) { _ = try await client.receipts(for: conversation("work", "t1")) }
        await #expect(throws: error) { _ = try await client.settings() }
        await #expect(throws: error) { try await client.setEnabled(true) }
    }

    @Test func readsAndChangesTheSetting() async throws {
        let mac = AskMac()
        mac.replies = [(200, #"{"enabled":true}"#), (204, "")]
        let client = ReceiptClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        #expect(try await client.settings() == ReceiptSettings(enabled: true, ready: true), "no 'ready': taken as ready")
        try await client.setEnabled(false)
        #expect(mac.requests.map(\.httpMethod) == ["GET", "PUT"])
        #expect(mac.requests.map { $0.url?.absoluteString } == ["https://route.tunnel.example/api/receipts/settings",
                                                                "https://route.tunnel.example/api/receipts/settings"])
        let body = try #require(try JSONSerialization.jsonObject(with: mac.requests[1].httpBody ?? Data()) as? [String: Any])
        #expect(body.count == 1 && body["enabled"] as? Bool == false)
    }

    @Test func readyIsReadWhenTheMacSaysIt() throws {
        #expect(try ReceiptClient.decodeSettings(Data(#"{"enabled":true,"ready":false}"#.utf8)) == ReceiptSettings(enabled: true, ready: false))
        #expect(try ReceiptClient.decodeSettings(Data(#"{"enabled":false,"ready":true}"#.utf8)) == ReceiptSettings(enabled: false, ready: true))
        #expect(try ReceiptClient.decodeSettings(Data(#"{"enabled":true,"ready":null}"#.utf8)).ready)
        #expect(throws: (any Error).self) { try ReceiptClient.decodeSettings(Data(#"{"ready":true}"#.utf8)) }
    }

    @Test func aGarbledAnswerIsAnError() async throws {
        let mac = AskMac()
        mac.replies = [(200, "<html>")]
        let client = ReceiptClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: (any Error).self) { _ = try await client.receipts(for: conversation("work", "t1")) }
    }

    @MainActor
    @Test func pairingGivesTheScreensReceiptsAndSigningOutTakesThemAway() async throws {
        let session = AppSession(stores: .inMemory(), deviceName: "Test iPhone", authHTTP: FakeAuthHTTP(),
                                 transport: { _ in FakeMac { name, command, _ in standard(name, command) } },
                                 askHistory: .inMemory(),
                                 drawerOrder: DrawerOrder(defaults: UserDefaults(suiteName: "receipts-\(UUID().uuidString.lowercased())")!))
        await session.restore()
        #expect(session.receipts == nil)
        #expect(await session.pair(link: loopbackLink) == nil)
        #expect(session.receipts is ReceiptClient)
        _ = await session.signOut()
        #expect(session.receipts == nil)
        session.showDemo(.standard)
        #expect(session.receipts is DemoReceipts)
    }
}