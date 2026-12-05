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

    @Test func decodesTheNewFields() throws {
        let json = #"""
        {"messages":[{"message":"m-9","sent_at":1800000000000,"count":0,"tracked":false,"asked":true,"recipients":3,
          "status":"replied","status_at":1800000300000,"status_by":"ana@cloudbox.example",
          "events":[{"kind":"reply","at":1800000300000,"who":"ana@cloudbox.example","basis":"reference","entry":"m-10"},
                    {"kind":"bounce","at":1800000100000,"who":"cleo@nowhere.example","basis":"report","entry":null},
                    {"kind":"teleported","at":1800000200000,"who":"x@example.com"}]}]}
        """#
        let r = try #require(try ReceiptClient.decode(Data(json.utf8)).first)
        #expect(!r.tracked && r.asked && r.recipients == 3)
        #expect(r.status == .replied && r.statusAt == Date(timeIntervalSince1970: 1_800_000_300) && r.statusBy == "ana@cloudbox.example")
        #expect(r.events.map(\.kind) == [.reply, .bounce], "an unknown kind is left out")
        #expect(r.events[0].entry == InboxUI.MessageID("m-10") && r.events[0].basis == "reference" && r.events[1].entry == nil)
    }

    @Test func anOlderPayloadReadsAsBefore() throws {
        let json = #"{"messages":[{"message":"m-1","sent_at":1800000000000,"count":1,"first":1800000060000,"last":1800000060000,"opens":[{"at":1800000060000,"via":"direct"}]}]}"#
        let r = try #require(try ReceiptClient.decode(Data(json.utf8)).first)
        #expect(r.tracked && !r.asked && r.status == nil && r.events.isEmpty && r.recipients == nil)
        let unknown = #"{"messages":[{"message":"m-2","sent_at":1800000000000,"count":0,"status":"vanished"}]}"#
        #expect(try ReceiptClient.decode(Data(unknown.utf8)).first?.status == nil, "an unknown status falls back")
    }

    @Test func settingsReadSignalsAndTheDefault() throws {
        let s = try ReceiptClient.decodeSettings(Data(#"{"enabled":true,"ready":true,"signals":["reply","mdn","bounce"],"ask_by_default":true}"#.utf8))
        #expect(s.canAsk && s.askByDefault && s.signals == ["reply", "mdn", "bounce"])
        let old = try ReceiptClient.decodeSettings(Data(#"{"enabled":true}"#.utf8))
        #expect(!old.canAsk && !old.askByDefault && old.signals.isEmpty)
    }

    @Test func askByDefaultGoesOnlyToAMacThatCanAsk() async throws {
        let mac = AskMac()
        mac.replies = [(200, #"{"enabled":true,"signals":["reply"]}"#)]
        let client = ReceiptClient(baseURL: base, auth: StaticTokenAuth("t"), transport: mac)
        await #expect(throws: ReceiptError.unsupported) { try await client.setAskByDefault(true) }
        #expect(mac.requests.map(\.httpMethod) == ["GET"], "a PUT went to an older Mac")

        let able = AskMac()
        able.replies = [(200, #"{"enabled":true,"signals":["mdn"]}"#), (204, "")]
        let client2 = ReceiptClient(baseURL: base, auth: StaticTokenAuth("t"), transport: able)
        try await client2.setAskByDefault(true)
        #expect(able.requests.map(\.httpMethod) == ["GET", "PUT"])
        let body = try #require(try JSONSerialization.jsonObject(with: able.requests[1].httpBody ?? Data()) as? [String: Any])
        #expect(body.count == 1 && body["ask_by_default"] as? Bool == true)
        // Turning receipts on or off never carries it.
        able.replies = [(204, "")]
        try await client2.setEnabled(true)
        let on = try #require(try JSONSerialization.jsonObject(with: able.requests.last?.httpBody ?? Data()) as? [String: Any])
        #expect(Set(on.keys) == ["enabled"])
    }
}

/// `ask_receipt` on the draft: sent only when the phone chose it (a Mac that can ask), never to an
/// older Mac, and read back from a draft that has it.
@Test func askReceiptTravelsOnlyWhenChosen() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts": return .json(J.draft("d1", revision: 2, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    var draft = try await live.newDraft(.new)
    #expect(draft.askReceipt == nil, "an older Mac's draft says nothing")
    draft.to = ["ana@x.example"]
    draft.subject = "Plans"
    draft.body = "Hi"
    _ = try await live.saveDraft(draft)
    let first = try unwrap(mac.commands("SaveDraftParts").first)
    #expect(first["fields"]?["ask_receipt"] == nil, "ask_receipt went to an older Mac")

    var asking = draft
    asking.body = "Hi again"
    asking.askReceipt = true
    _ = try await live.saveDraft(asking)
    let second = try unwrap(mac.commands("SaveDraftParts").last)
    #expect(second["fields"]?["ask_receipt"] == .bool(true))
}

@Test func aDraftThatAsksReadsBack() throws {
    let json = #"{"answer":{"Draft":{"server":"Local","quote":"","from":"work@mail.example","id":"d1","account":"work","revision":2,"mode":"New","fields":{"to":[],"cc":[],"bcc":[],"subject":"","body":"","ask_receipt":true},"thread":null,"parent_id":null,"refs":[],"attachments":[]}}}"#
    guard case .draft(let d) = try Fixture.answer(json: json) else { throw TestFailure(description: "draft") }
    #expect(d.fields.askReceipt == true)
    #expect(LiveMap.draft(d, account: nil).askReceipt == true)
    let plain = DraftFields(to: ["a@example.com"])
    let encoded = try JSONEncoder().encode(plain)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("ask_receipt"))
}

/// The Mac sends the conversation's change notice when a receipt changes. With no new messages
/// (no `reader`), the open conversation's receipts are read; with them, both.
@Test func aReceiptNoticeReadsTheOpenConversationsReceipts() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    let open = LiveID.conversation(WireKey(account: WireAccountID("work"), id: WireConversationID("t1")))
    _ = try await live.conversation(open)
    let log = ChangeLog()
    await log.follow(live)
    #expect(await eventually { await live.streamState == .up })
    await log.clear()
    mac.push(#"{"type":"notice","notice":{"Changed":{"revision":40,"accounts":["work"],"threads":[{"account":"work","id":"t1"}],"directory":false,"list":false,"reader":false,"whole_account":false}}}"#)
    #expect(await eventually { await log.contains(.receipts(open)) })
    #expect(await !log.contains(.conversation(open)), "the messages were reloaded for a receipt")
    await log.clear()
    mac.push(#"{"type":"notice","notice":{"Changed":{"revision":41,"accounts":["work"],"threads":[{"account":"work","id":"t1"}],"directory":false,"list":true,"reader":true,"whole_account":false}}}"#)
    #expect(await eventually { await log.contains(.conversation(open)) })
    #expect(await log.contains(.receipts(open)))
    await log.clear()
    // Another conversation's notice: nothing for this one.
    mac.push(#"{"type":"notice","notice":{"Changed":{"revision":42,"accounts":["work"],"threads":[{"account":"work","id":"t9"}],"directory":false,"list":true,"reader":true,"whole_account":false}}}"#)
    #expect(await eventually { await log.contains(.list) })
    #expect(await !log.contains(.receipts(open)))
    #expect(await !log.contains(.conversation(open)))
    await log.stop()
}
