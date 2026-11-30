import Foundation
import Testing
@testable import InboxUI

@Suite struct TabRulesTests {
    let tabs = [
        TabInfo(tab: .important, title: "Important", unread: 6, total: 20),
        TabInfo(tab: .other, title: "Other", unread: 12, total: 15),
        TabInfo(tab: .label("r"), title: "Receipts", unread: 0, total: 4),
        TabInfo(tab: .label("t"), title: "Travel", unread: 2, total: 3),
    ]

    @Test func countsAreUnreadAndOnlyWhenTrue() {
        let shown = ListRules.tabs(tabs, current: .important, firstDownload: false)
        #expect(shown.map(\.count) == [6, 12, nil, 2])
        #expect(shown.map(\.isCurrent) == [true, false, false, false])
    }

    @Test func noCountsDuringAFirstDownload() {
        #expect(ListRules.tabs(tabs, current: .important, firstDownload: true).allSatisfy { $0.count == nil })
    }

    @Test func noSplitCountsWhileALabelIsOnScreen() {
        let shown = ListRules.tabs(tabs, current: .label("t"), firstDownload: false)
        #expect(shown.map(\.count) == [nil, nil, nil, 2])
    }

    @Test func anEmptySplitHidesUnlessOnScreen() {
        var t = tabs
        t[1] = TabInfo(tab: .other, title: "Other", unread: 0, total: 0)
        #expect(ListRules.tabs(t, current: .important, firstDownload: false).map(\.tab) == [.important, .label("r"), .label("t")])
        #expect(ListRules.tabs(t, current: .other, firstDownload: false).map(\.tab) == [.important, .other, .label("r"), .label("t")])
    }

    @Test func anEmptyLabelStays() {
        var t = tabs
        t[2] = TabInfo(tab: .label("r"), title: "Receipts", unread: 0, total: 0)
        #expect(ListRules.tabs(t, current: .important, firstDownload: false).count == 4)
    }
}

@Suite struct ListRulesTests {
    @Test func sectionsFollowDayHeadingsInOrder() {
        let rows = [row("a", date(2026, 11, 25, 11, 0)), row("b", date(2026, 11, 25, 9, 0)),
                    row("c", date(2026, 11, 24, 18, 0)), row("d", date(2026, 10, 2))]
        let s = ListRules.sections(rows, clock: gbClock())
        #expect(s.map(\.title) == ["Today", "Yesterday", "October"])
        #expect(s[0].rows.map(\.id.rawValue) == ["a", "b"])
    }

    @Test func accountLettersOnlyForSeveralAccounts() {
        #expect(!ListRules.showsAccountLetters([row("a", fixedNow), row("b", fixedNow)]))
        #expect(ListRules.showsAccountLetters([row("a", fixedNow), row("b", fixedNow, account: "z")]))
    }

    func acct(_ name: String, first: Bool = true, _ sync: SyncActivity) -> Account {
        Account(id: AccountID(name), name: name, address: "\(name)@x.example", kind: .imap, firstSync: first, sync: sync)
    }

    @Test func emptyLineSaysWhatsTrue() {
        let up = ConnectionState.Status.upToDate(at: fixedNow)
        #expect(ListRules.emptyLine(placeName: "Important", accounts: [acct("Work", .syncing)], connection: up) == "Syncing Work…")
        #expect(ListRules.emptyLine(placeName: "Important", accounts: [acct("Work", .syncing), acct("Home", .syncing)], connection: up) == "Syncing 2 accounts…")
        #expect(ListRules.emptyLine(placeName: "Important", accounts: [acct("Work", .retrying)], connection: up) == "Waiting for Work to be reachable.")
        #expect(ListRules.emptyLine(placeName: "Important", accounts: [acct("Work", .signInNeeded)], connection: up) == "Work needs to be signed in again.")
        #expect(ListRules.emptyLine(placeName: "Important", accounts: [acct("Work", first: false, .idle)], connection: up) == "Nothing in Important.")
        #expect(ListRules.emptyLine(placeName: "Spam", accounts: [acct("Work", .idle)], connection: .offline(since: nil)) == Words.offlineLine)
    }

    @Test func offlineTroubleIsntALineOfItsOwn() {
        var a = acct("Work", first: false, .idle)
        a.trouble = AccountTrouble(.offline, since: fixedNow)
        var b = acct("Home", first: false, .idle)
        b.trouble = AccountTrouble(.signIn)
        #expect(ListRules.troubled([a, b]).map(\.name) == ["Home"])
    }
}

@Suite struct ConversationRulesTests {
    func msgs(_ unread: [Bool]) -> [Message] {
        unread.enumerated().map { i, u in
            Message(id: MessageID("m\(i)"), fromName: "A", fromAddress: "a@x", toLine: "to me", date: fixedNow, unread: u, preview: "", body: .text(""))
        }
    }

    @Test func newestAndNewestUnreadOpen() {
        let m = msgs([false, true, false])
        #expect(ConversationRules.openMessages(m, unfolded: []) == ["m1", "m2"])
        #expect(ConversationRules.openMessages(m, unfolded: ["m0"]) == ["m0", "m1", "m2"])
    }

    @Test func newGoesBeforeTheFirstUnread() {
        #expect(ConversationRules.firstNewIndex(msgs([false, false, true])) == 2)
        #expect(ConversationRules.firstNewIndex(msgs([true, true])) == nil)
        #expect(ConversationRules.firstNewIndex(msgs([false, false])) == nil)
    }

    @Test func sixBeforeOpensOnIt() {
        #expect(ConversationRules.scrollAnchor(msgs([false, false, false, false, false, false, true])) == "m5")
        #expect(ConversationRules.scrollAnchor(msgs([false, false, false, false, false, true])) == nil)
    }

    @Test func loadingBars() {
        #expect(ConversationRules.loadingBars(nil) == 3)
        #expect(ConversationRules.loadingBars(5) == 5)
        #expect(ConversationRules.loadingBars(400) == 12)
        #expect(ConversationRules.loadingBars(0) == 1)
    }
}

@Suite struct WordsTests {
    let clock = gbClock()

    @Test func troubleWording() {
        let since = date(2026, 11, 25, 9, 40)
        let next = date(2026, 11, 25, 9, 52)
        #expect(Words.trouble(AccountTrouble(.offline, since: since), server: "Gmail", clock: clock) == "Offline since 09:40")
        #expect(Words.trouble(AccountTrouble(.serverUnreachable, since: since, nextTry: next), server: "Gmail", clock: clock) == "Can't reach Gmail since 09:40 · trying again at 09:52")
        #expect(Words.trouble(AccountTrouble(.signIn), server: "Gmail", clock: clock) == "Needs to be signed in again")
        #expect(Words.trouble(AccountTrouble(.certificate), server: "the server", clock: clock) == "The server's certificate isn't trusted")
        #expect(Words.trouble(AccountTrouble(.serverRefusing, since: since), server: "", clock: clock) == "The server has refused \(AppIdentity.displayName) since 09:40")
        #expect(Words.trouble(AccountTrouble(.rateLimited), server: "", clock: clock) == "The server asked \(AppIdentity.displayName) to slow down")
        #expect(Words.trouble(AccountTrouble(.unavailable, since: since), server: "", clock: clock) == "The server has been unavailable since 09:40")
        #expect(Words.trouble(AccountTrouble(.storage), server: "", clock: clock) == "Mail couldn't be saved on this Mac")
        #expect(Words.trouble(AccountTrouble(.other, since: date(2026, 11, 24)), server: "", clock: clock) == "Not syncing since Tue")
    }

    @Test func troubleThatNeedsThePerson() {
        #expect(AccountTrouble(.signIn).needsPerson && AccountTrouble(.certificate).needsPerson && AccountTrouble(.storage).needsPerson)
        #expect(!AccountTrouble(.offline).needsPerson && !AccountTrouble(.serverUnreachable).needsPerson)
    }

    @Test func connectionLines() {
        #expect(Words.connectionLine(.upToDate(at: date(2026, 11, 25, 9, 41)), clock: clock) == "Up to date at 09:41")
        #expect(Words.connectionLine(.upToDate(at: date(2026, 11, 24, 9, 41)), clock: clock) == "Up to date at Tue 24 Nov, 09:41")
        #expect(Words.connectionLine(.offline(since: date(2026, 11, 25, 9, 40)), clock: clock) == "Offline since 09:40")
        #expect(Words.connectionLine(.offline(since: nil), clock: clock) == "Offline")
        #expect(Words.connectionLine(.reconnecting, clock: clock) == "Reconnecting…")
    }

    @Test func smallWords() {
        #expect(Words.replyTo("Sasha Ellis") == "Reply to Sasha")
        #expect(Words.messages(1) == "1 message")
        #expect(Words.messages(3) == "3 messages")
        #expect(Words.nothingMatches("lunch") == "Nothing matches “lunch” anywhere.")
    }

    @Test func theAppsNameIsOneConstant() {
        #expect(AppIdentity.displayName == "Box Mail")
        #expect(Words.connectLead.hasPrefix("Box Mail runs on your Mac."))
        #expect(Words.readOnlyLine == "Box Mail can read this account's mail but not change it.")
    }
}
