import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// What goes to the Mac as `context` with follow-ups and feedback.
@Suite struct AskAttachmentWireTests {
    let id = UUID(uuidString: "6f9619ff-8b86-d011-b42d-00c04fc964ff")!
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func screen(_ n: Int = 2, subject: String = "Receipt") -> AskContext {
        let items = (0..<n).map { i in
            AskContext.Item(account: LiveID.account(WireAccountID("work")),
                            conversation: LiveID.conversation(WireKey(account: WireAccountID("work"), id: WireConversationID("t\(i)"))),
                            from: "Shop", subject: subject, unread: false)
        }
        return AskContext(screen: .list, title: "Receipts", account: nil, tab: nil, selected: false, items: items)
    }

    private func context(_ body: Data) throws -> [String: Any] {
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(object["context"] as? [String: Any])
    }

    @Test func aRequestCarriesTheEarlierExchangesBesideTheScreen() throws {
        let earlier = [AskAttachment.Earlier(question: "create a folder Receipts", answer: "Created it. Want me to move the 2 receipts into it?", at: at)]
        let c = try context(try AskClient.body(id: id, text: "Yes.", attachment: AskAttachment(screen: screen(), earlier: earlier)))
        #expect(c["screen"] as? String == "list" && (c["items"] as? [Any])?.count == 2, "the screen's keys stay where they were")
        let asks = try #require(c["asks"] as? [[String: Any]])
        #expect(asks.count == 1)
        #expect(asks[0]["q"] as? String == "create a folder Receipts")
        #expect((asks[0]["a"] as? String)?.hasSuffix("into it?") == true)
        #expect(asks[0]["at"] as? Int64 == 1_800_000_000_000)
        #expect(c["kind"] == nil)
    }

    @Test func exchangesAloneStillGo() throws {
        let earlier = [AskAttachment.Earlier(question: "q", answer: "a", at: at)]
        let c = try context(try AskClient.body(id: id, text: "do it", attachment: AskAttachment(earlier: earlier)))
        #expect(Set(c.keys) == ["asks"])
        let none = try JSONSerialization.jsonObject(with: try AskClient.body(id: id, text: "hi", attachment: AskAttachment())) as? [String: Any]
        #expect(none?["context"] == nil)
    }

    @Test func feedbackIsItsOwnShape() throws {
        let app = AskAttachment.App(build: "28", ios: "26.1.0", device: "iPhone17,1")
        let a = AskAttachment(kind: .feedback, screen: screen(), earlier: [.init(question: "q", answer: "a", at: at)], app: app)
        let c = try context(try AskClient.body(id: id, text: "The list jumps", attachment: a))
        #expect(c["kind"] as? String == "feedback")
        #expect((c["screen"] as? [String: Any])?["title"] as? String == "Receipts")
        #expect((c["asks"] as? [Any])?.count == 1)
        #expect(c["app"] as? [String: String] == ["build": "28", "ios": "26.1.0", "device": "iPhone17,1"])
        let bare = try context(try AskClient.body(id: id, text: "x", attachment: AskAttachment(kind: .feedback, app: app)))
        #expect(Set(bare.keys) == ["kind", "app"])
    }

    @Test func tooBigTheOldestExchangesGoFirstThenTheRows() throws {
        let long = String(repeating: "w", count: 600)
        let earlier = (0..<5).map { AskAttachment.Earlier(question: "q\($0) " + long, answer: long, at: at.addingTimeInterval(Double($0))) }
        let a = AskAttachment(kind: .feedback, screen: screen(25, subject: String(repeating: "s", count: 80)), earlier: earlier,
                              app: .init(build: "28", ios: "26", device: "iPhone"))
        let body = try AskClient.body(id: id, text: "x", attachment: a)
        let c = try context(body)
        let size = try JSONSerialization.data(withJSONObject: c, options: AskClient.jsonOptions).count
        #expect(size <= AskContext.maxBytes)
        let asks = try #require(c["asks"] as? [[String: Any]])
        #expect(asks.count < 5 && (asks.last?["q"] as? String)?.hasPrefix("q4") == true, "the newest exchanges stay")
        #expect(((c["screen"] as? [String: Any])?["items"] as? [Any])?.count == 25, "rows went before old exchanges were all gone")
    }

    @Test func multiByteTextIsCountedInBytes() throws {
        let wide = String(repeating: "日本語🙂é", count: 120)   // far more bytes than characters
        let earlier = (0..<5).map { AskAttachment.Earlier(question: "\($0) " + wide, answer: wide, at: at) }
        for kind in [AskAttachment.Kind.ask, .feedback] {
            let a = AskAttachment(kind: kind, screen: screen(25, subject: String(wide.prefix(80))), earlier: earlier,
                                  app: kind == .feedback ? .init(build: "28", ios: "26", device: "iPhone") : nil)
            let c = try context(try AskClient.body(id: id, text: "x", attachment: a))
            let bytes = try JSONSerialization.data(withJSONObject: c, options: AskClient.jsonOptions)
            #expect(bytes.count <= AskContext.maxBytes, "\(kind): \(bytes.count) bytes")
            if kind == .feedback { #expect(c["kind"] as? String == "feedback", "the kind went with the trimming") }
        }
    }

    @Test func feedbackTooBigEvenBareIsRefusedNotSentAsARequest() {
        let app = AskAttachment.App(build: String(repeating: "b", count: 9000), ios: "26", device: "iPhone")
        #expect(throws: AskError.context) {
            _ = try AskClient.body(id: id, text: "x", attachment: AskAttachment(kind: .feedback, app: app))
        }
    }
}
