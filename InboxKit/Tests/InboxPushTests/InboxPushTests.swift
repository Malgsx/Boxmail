import Foundation
import Testing
@testable import InboxPush

@Suite struct PushPreferencesTests {
    @Test func defaultsAlertForTheInboxAndForPeople() throws {
        let p = PushPreferences()
        #expect(p.enabled && p.previews)
        #expect(p.account("gmail") == .init(enabled: true, alerts: .inboxAndPeople))
        #expect(p.vip.isEmpty)
    }

    @Test func roundTripsAsTheMacKeepsIt() throws {
        var p = PushPreferences(previews: false)
        p.set(.init(enabled: false, alerts: .people), for: "gmail")
        let added = p.addVIP("  Friend@Example.TEST ")
        let again = p.addVIP("friend@example.test")
        let bad = p.addVIP("not an address")
        #expect(added)
        #expect(!again, "once")
        #expect(!bad)
        let object = try p.jsonObject()
        #expect(object["previews"] as? Bool == false)
        #expect((object["vip"] as? [String]) == ["friend@example.test"])
        let data = try JSONSerialization.data(withJSONObject: object)
        let back = try JSONDecoder().decode(PushPreferences.self, from: data)
        #expect(back == p)
    }

    @Test func readsWhatANewerOrOlderAppLeft() throws {
        let json = #"{"enabled":true,"accounts":{"nightmail":{"alerts":"somethingNew"},"gmail":{"enabled":false}},"vip":["A@B.CO","bad"],"extra":1}"#
        let p = try JSONDecoder().decode(PushPreferences.self, from: Data(json.utf8))
        #expect(p.previews, "missing: on")
        #expect(p.account("nightmail").alerts == .inboxAndPeople, "unknown choice: the default")
        #expect(p.account("gmail") == .init(enabled: false, alerts: .inboxAndPeople))
        #expect(p.vip == ["a@b.co"])
        #expect(p.isVIP("A@b.co"))
    }

    @Test func staysUnderTheMacsLimit() throws {
        var p = PushPreferences()
        for i in 0..<500 { p.addVIP("person\(i)@example.test") }
        #expect(p.vip.count == PushPreferences.maxVIPs)
        let data = try JSONSerialization.data(withJSONObject: try p.jsonObject())
        #expect(data.count < 16 * 1024)
    }
}

@Suite struct PushRulesTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func m(_ account: String = "gmail", category: String? = "Newsletters", inbox: Bool = false, from: String = "news@shop.test", age: TimeInterval = 60) -> ArrivalFacts {
        ArrivalFacts(account: account, category: category, inbox: inbox, address: from, arrived: now.addingTimeInterval(-age))
    }

    @Test func inboxAndPeopleAlertsForPeopleAtOnceAndTheInboxOnceSettled() {
        let p = PushPreferences()
        #expect(PushRules.decide(m(category: "People", age: 1), prefs: p, now: now) == .alert)
        // A newsletter just in: a filter may still move it.
        #expect(PushRules.decide(m(inbox: true, age: 1), prefs: p, now: now) == .wait)
        #expect(PushRules.decide(m(inbox: false, age: 1), prefs: p, now: now) == .wait)
        // Settled: in the inbox alerts, filed away doesn't (Gmail with Cora).
        #expect(PushRules.decide(m(inbox: true), prefs: p, now: now) == .alert)
        #expect(PushRules.decide(m(inbox: false), prefs: p, now: now) == .skip)
    }

    @Test func eachChoice() {
        var p = PushPreferences()
        p.set(.init(alerts: .everything), for: "gmail")
        #expect(PushRules.decide(m(age: 0), prefs: p, now: now) == .alert)
        p.set(.init(alerts: .people), for: "gmail")
        #expect(PushRules.decide(m(inbox: true), prefs: p, now: now) == .skip)
        #expect(PushRules.decide(m(category: "People"), prefs: p, now: now) == .alert)
        p.set(.init(alerts: .vipOnly), for: "gmail")
        #expect(PushRules.decide(m(category: "People", inbox: true), prefs: p, now: now) == .skip)
    }

    @Test func aVIPAlwaysAlertsUnlessItsAccountOrEverythingIsOff() {
        var p = PushPreferences(vip: ["boss@work.test"])
        p.set(.init(alerts: .vipOnly), for: "gmail")
        #expect(PushRules.decide(m(from: "Boss@Work.test", age: 0), prefs: p, now: now) == .alert)
        p.set(.init(enabled: false, alerts: .everything), for: "gmail")
        #expect(PushRules.decide(m(from: "boss@work.test"), prefs: p, now: now) == .skip)
        p.set(.init(), for: "gmail")
        p.enabled = false
        #expect(PushRules.decide(m(category: "People", from: "boss@work.test"), prefs: p, now: now) == .skip)
    }

    @Test func theBadgeCountsWhatAlertsAsItStandsNow() {
        let p = PushPreferences()
        #expect(PushRules.counts(m(category: "People", age: 0), prefs: p))
        #expect(PushRules.counts(m(inbox: true, age: 0), prefs: p))
        #expect(!PushRules.counts(m(inbox: false, age: 0), prefs: p))
    }
}

@Suite struct PushPayloadTests {
    @Test func aTapOpensTheConversationItNames() {
        let info: [AnyHashable: Any] = ["aps": ["alert": ["title": "x"]], "account": "nightmail", "conversation": "nightmail:t:1", "message": "nightmail:m:1"]
        #expect(PushPayload.Target(userInfo: info) == .init(account: "nightmail", conversation: "nightmail:t:1", message: "nightmail:m:1"))
        #expect(PushPayload.Target(userInfo: ["aps": [:], "kind": "summary"]) == nil)
        #expect(PushPayload.Target(userInfo: ["account": "", "conversation": "c"]) == nil)
    }

    @Test func actionsFollowWhatTheAccountAllows() {
        #expect(PushPayload.Category.of(canMarkRead: true, canArchive: true, canSend: true).actions == [.markRead, .markDone, .reply])
        // Gmail today: read-only here, can send.
        #expect(PushPayload.Category.of(canMarkRead: false, canArchive: false, canSend: true) == .reply)
        #expect(PushPayload.Category.of(canMarkRead: false, canArchive: false, canSend: false).actions.isEmpty)
        #expect(PushPayload.Action.reply.inBackground == false)
        #expect(PushPayload.Action.markDone.inBackground)
    }
}

@Suite struct InboxSettleTests {
    let arrived = Date(timeIntervalSince1970: 1_800_000_000)

    private func facts(inbox: Bool, category: String = "Newsletters") -> ArrivalFacts {
        ArrivalFacts(account: "a", category: category, inbox: inbox, address: "x@example.com", arrived: arrived)
    }

    @Test func inTheInboxAQuickSettleAlertsAtOnce() {
        let prefs = PushPreferences()
        #expect(PushRules.decide(facts(inbox: true), prefs: prefs, now: arrived) == .wait, "the default still settles")
        #expect(PushRules.decide(facts(inbox: true), prefs: prefs, now: arrived, inboxSettle: 0) == .alert)
        #expect(PushRules.decide(facts(inbox: true), prefs: prefs, now: arrived.addingTimeInterval(2), inboxSettle: 5) == .wait)
    }

    @Test func notInAnInboxAlwaysWaitsTheFullSettle() {
        let prefs = PushPreferences()
        #expect(PushRules.decide(facts(inbox: false), prefs: prefs, now: arrived, inboxSettle: 0) == .wait)
        #expect(PushRules.decide(facts(inbox: false), prefs: prefs, now: arrived.addingTimeInterval(21), inboxSettle: 0) == .skip)
    }

    @Test func theBadgeIsCountedAsBefore() {
        #expect(PushRules.counts(facts(inbox: true), prefs: PushPreferences()))
        #expect(!PushRules.counts(facts(inbox: false), prefs: PushPreferences()))
    }
}
