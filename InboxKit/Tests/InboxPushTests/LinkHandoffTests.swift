import Foundation
import Testing
@testable import InboxPush

@Suite struct LinkHandoffTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func optionalWireShapeAndOldPreferences() throws {
        let old = try JSONDecoder().decode(PushPreferences.self, from: Data(#"{"v":1,"previews":false}"#.utf8))
        #expect(old.handoffs.isEmpty)
        #expect(try old.jsonObject()["handoffs"] == nil)
        let full = try #require(LinkHandoff(url: "https://example.com/form", title: "Form", from: "a@example.com", subject: "Invitation", now: now))
        let minimal = try #require(LinkHandoff(url: "http://example.com", now: now))
        let prefs = PushPreferences(handoffs: [full, minimal])
        let object = try prefs.jsonObject()
        let list = try #require(object["handoffs"] as? [[String: Any]])
        #expect(Set(list[0].keys) == ["id", "url", "title", "from", "subject", "at"])
        #expect(list[0]["id"] as? String == full.id.uuidString)
        #expect(list[0]["at"] as? Int64 == 1_800_000_000_000)
        #expect(Set(list[1].keys) == ["id", "url", "at"])
        #expect(try JSONDecoder().decode(PushPreferences.self, from: JSONEncoder().encode(prefs)) == prefs)
    }

    @Test func capsAndLossyParsingKeepTheLastFiveValidRequests() throws {
        let root = "https://example.com/"
        let maxURL = root + String(repeating: "x", count: 2048 - root.count)
        let long = String(repeating: "x", count: 300)
        let rows: [[String: Any]] = (0..<7).map { i in
            ["id": UUID().uuidString, "url": i == 6 ? maxURL : root + "\(i)", "at": 1_800_000_000_000,
             "title": long, "from": long, "subject": long]
        }
        let invalid: [[String: Any]] = [
            ["id": UUID().uuidString, "url": maxURL + "x", "at": 1_800_000_000_000],
            ["id": UUID().uuidString, "url": "file:///etc/hosts", "at": 1_800_000_000_000],
            ["id": "invalid", "url": root, "at": 1_800_000_000_000]
        ]
        let json = try JSONSerialization.data(withJSONObject: ["handoffs": rows + invalid])
        let prefs = try JSONDecoder().decode(PushPreferences.self, from: json)
        #expect(prefs.handoffs.count == 5)
        #expect(prefs.handoffs.first?.url == root + "2")
        let last = try #require(prefs.handoffs.last)
        #expect(last.url == maxURL)
        #expect(last.title?.count == 200)
        #expect(last.from?.count == 254)
        #expect(last.subject?.count == 200)
    }

    @Test func prunesExpiredAndFarFutureEntries() throws {
        let url = "https://example.com/"
        let edge = try #require(LinkHandoff(url: url, now: now.addingTimeInterval(-600)))
        let expired = try #require(LinkHandoff(url: url, now: now.addingTimeInterval(-600.001)))
        let future = try #require(LinkHandoff(url: url, now: now.addingTimeInterval(601)))
        var prefs = PushPreferences(handoffs: [edge, expired, future])
        prefs.pruneHandoffs(now: now)
        #expect(prefs.handoffs == [edge])
    }

    @Test func fittingTheRegistrationKeepsChoicesAndTheNewestHandoff() throws {
        let text = String(repeating: "𐀀", count: 254)
        let links = try (0..<5).map { i in
            try #require(LinkHandoff(url: "https://example.com/\(i)" + String(repeating: "x", count: 2000),
                                     title: text, from: text, subject: text, now: now))
        }
        var prefs = PushPreferences(previews: false, vip: ["a@example.com"], handoffs: links)
        try prefs.fitHandoffsToRegistration()
        #expect(prefs.handoffs.count < 5)
        #expect(prefs.handoffs.last == links.last)
        #expect(!prefs.previews && prefs.vip == ["a@example.com"])
    }
}
