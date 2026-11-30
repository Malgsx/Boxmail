import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

private func directoryPage(_ name: String) throws -> DirectoryPage {
    guard case .directory(let d) = try Fixture.answer(name) else { throw TestFailure(description: "not a directory") }
    return d
}

@Test func directoryFixtureMapsAccountsPlacesAndCounts() throws {
    let page = try directoryPage("answer_directory_full.json")
    let now = Date(ms: 1_795_925_755_410)
    let dir = LiveMap.directory(page, drafts: 2, now: now)
    #expect(dir.accounts.map(\.name) == ["alpha", "beta", "gamma", "delta"])
    let alpha = try unwrap(dir.accounts.first)
    #expect(alpha.kind == .google)
    #expect(alpha.address == "alpha@inbox-fixture.invalid")
    #expect(alpha.letter == "A")
    // write_rights read/star: changes are offered.
    #expect(alpha.readOnly == false)
    // Offline with reason networkGone, no next try.
    #expect(alpha.trouble == AccountTrouble(.offline, since: Date(ms: 1_795_925_700_000), nextTry: nil))
    // Google, Partial, of_about above what's here: counts are still climbing.
    #expect(alpha.firstSync)
    #expect(alpha.sync == .retrying)
    #expect(dir.accounts[1].sync == .syncing)
    #expect(dir.accounts[3].sync == .idle) // "Hibernating", a state this client doesn't know
    #expect(alpha.labels.map(\.name) == ["Projects/Inbox app"])
    // Only @inboxes is unified here; Drafts comes after it. Unsettled: the provider's count.
    #expect(dir.places.map(\.place) == [.allInboxes, .drafts])
    #expect(dir.places[0].name == "All inboxes")
    #expect(dir.places[0].count == 3)
    #expect(dir.places[1].count == 2)
    #expect(dir.firstDownload)
    // Every account offline: the Mac is offline, since the earliest.
    #expect(LiveMap.status(page, stream: .up, now: now) == .offline(since: Date(ms: 1_795_925_700_000)))
    #expect(LiveMap.status(page, stream: .down, now: now) == .reconnecting)
    #expect(LiveMap.status(nil, stream: .connecting, now: now) == .connecting)
}

@Test func placesFollowTheUnifiedScopes() throws {
    guard case .directory(let page) = try Fixture.answer(json: J.directory()) else { throw TestFailure(description: "dir") }
    let dir = LiveMap.directory(page, drafts: nil, now: Date())
    #expect(dir.places.map(\.place) == [.allInboxes, .starred, .drafts, .allMail, .trash])
    #expect(dir.places.map(\.name) == ["All inboxes", "Starred", "Drafts", "All mail", "Trash"])
    #expect(dir.places[0].count == 2)
    #expect(dir.places[1].count == nil)
    let work = try unwrap(dir.account(UIAccountID("work")))
    #expect(work.labels == [MailLabel(id: LabelID("work:receipts"), name: "Receipts", unread: 2, depth: 0, leaf: "Receipts")])
    #expect(work.kind == .imap && !work.readOnly && !work.firstSync)
    let home = try unwrap(dir.account(UIAccountID("home")))
    #expect(home.readOnly)
    #expect(LiveMap.box(for: .inbox(UIAccountID("work")), in: page) == BoxID("work:inbox"))
    #expect(LiveMap.box(for: .allMail, in: page) == .live)
    #expect(LiveMap.scope(for: .starred, in: page) == .starred)
    #expect(LiveMap.scope(for: .label(UIAccountID("work"), LabelID("work:receipts")), in: page) == .mailbox("work:receipts"))
    // "Up to date at" the oldest account's newest check.
    #expect(LiveMap.status(page, stream: .up, now: Date()) == .upToDate(at: Date(ms: 1_796_000_000_000)))
}

@Test func readOnlyFollowsUpstreamRights() throws {
    func one(_ json: String) throws -> InboxAPI.Account {
        guard case .directory(let d) = try Fixture.answer(json: J.directory(accounts: [json])) else { throw TestFailure(description: "dir") }
        return try unwrap(d.accounts.first)
    }
    #expect(!LiveMap.readOnly(try one(J.account("a", name: "A"))))
    #expect(LiveMap.readOnly(try one(J.account("a", name: "A", writable: false))))
    // Synthetic accounts go by their capabilities (dir.rs Rights::of), write_rights aside.
    let synthetic = J.account("s", name: "S", kind: "synthetic", writable: false)
    #expect(!LiveMap.readOnly(try one(synthetic)))
    let refused = synthetic.replacingOccurrences(of: "\"Remote\"", with: "\"Refused\"")
    #expect(LiveMap.readOnly(try one(refused)))
    // A Google account waiting for its upgrade is read-only for now.
    let upgrade = J.account("g", name: "G", kind: "google").replacingOccurrences(of: "\"upgrade\":false", with: "\"upgrade\":true")
    #expect(LiveMap.readOnly(try one(upgrade)))
}

@Test func sendingIsApartFromWriteRights() throws {
    func one(_ json: String) throws -> InboxAPI.Account {
        guard case .directory(let d) = try Fixture.answer(json: J.directory(accounts: [json])) else { throw TestFailure(description: "dir") }
        return try unwrap(d.accounts.first)
    }
    func ui(_ json: String) throws -> InboxUI.Account {
        guard case .directory(let d) = try Fixture.answer(json: J.directory(accounts: [json])) else { throw TestFailure(description: "dir") }
        return try unwrap(LiveMap.directory(d, drafts: nil, now: Date()).accounts.first)
    }
    // An IMAP account with SMTP and a passed send check, whose writes aren't allowed: it sends.
    let sendsOnly = try ui(J.account("nm", name: "Nightmail", writable: false, canSend: true))
    #expect(sendsOnly.readOnly && sendsOnly.canSend && !sendsOnly.synthetic)
    // Writes allowed, no SMTP (or no send check yet): it doesn't.
    let writesOnly = try ui(J.account("nm", name: "Nightmail", writable: true, canSend: false))
    #expect(!writesOnly.readOnly && !writesOnly.canSend)
    // The demo's accounts send whatever can_send says (compose.rs can_account).
    let demo = try ui(J.account("s", name: "S", kind: "synthetic", canSend: false))
    #expect(demo.canSend && demo.synthetic)
    #expect(!LiveMap.canSend(try one(J.account("g", name: "G", kind: "google", canSend: false))))
}

@Test func theDefaultSenderKeepsItsOldPickAndThenSends() throws {
    func page(_ accounts: [String]) throws -> [InboxAPI.Account] {
        guard case .directory(let d) = try Fixture.answer(json: J.directory(accounts: accounts)) else { throw TestFailure(description: "dir") }
        return d.accounts
    }
    let nightmailReadOnly = J.account("nm", name: "Nightmail", writable: false, canSend: true)
    let gmail = J.account("gm", name: "Gmail", kind: "google", writable: true, canSend: true)
    // As before: the first that can send and can be changed, wherever it is.
    #expect(LiveMap.defaultSender(try page([nightmailReadOnly, gmail]))?.id.rawValue == "gm")
    // Gmail not able to send yet: the read-only account that can, not Gmail.
    let gmailNoSend = J.account("gm", name: "Gmail", kind: "google", writable: true, canSend: false)
    #expect(LiveMap.defaultSender(try page([gmailNoSend, nightmailReadOnly]))?.id.rawValue == "nm")
    // Nothing can send: as before, one that isn't read-only.
    let nmNoSend = J.account("nm", name: "Nightmail", writable: false, canSend: false)
    #expect(LiveMap.defaultSender(try page([nmNoSend, gmailNoSend]))?.id.rawValue == "gm")
    // The demo's mail alone: its first changeable account.
    let s1 = J.account("s1", name: "S1", kind: "synthetic", canSend: false).replacingOccurrences(of: "\"Remote\"", with: "\"Refused\"")
    let s2 = J.account("s2", name: "S2", kind: "synthetic", canSend: false)
    #expect(LiveMap.defaultSender(try page([s1, s2]))?.id.rawValue == "s2")
    #expect(LiveMap.defaultSender([]) == nil)
}

@Test func troubleWording() {
    let now = Date(ms: 2_000)
    func t(_ json: String) -> InboxAPI.Trouble { try! JSONDecoder().decode(InboxAPI.Trouble.self, from: Data(json.utf8)) }
    #expect(LiveMap.trouble(t(#"{"kind":"Offline","since_ms":1000,"attempts":1,"next_attempt_ms":5000,"reason":"serverUnreachable"}"#), now: now)
            == AccountTrouble(.serverUnreachable, since: Date(ms: 1000), nextTry: Date(ms: 5000)))
    #expect(LiveMap.trouble(t(#"{"kind":"SignIn","since_ms":1000,"attempts":1,"next_attempt_ms":1500}"#), now: now)
            == AccountTrouble(.signIn, since: Date(ms: 1000), nextTry: nil))
    #expect(LiveMap.trouble(t(#"{"kind":"Brand new","since_ms":0,"attempts":1}"#), now: now)?.kind == .other)
}

@Test func viewRowsFixtureMapsConversationRowsOnly() throws {
    guard case .view(let page) = try Fixture.answer("answer_view_rows.json") else { throw TestFailure(description: "view") }
    // Thread and Member rows are conversations; Heading, Stack, More and an unknown kind are not.
    #expect(page.conversations.count == 2)
    let row = LiveMap.row(page.conversations[0], account: nil)
    #expect(row.id == LiveID.conversation(WireKey(account: "alpha", id: "alpha:g:t:1")))
    #expect(LiveID.key(row.id) == WireKey(account: "alpha", id: "alpha:g:t:1"))
    #expect(row.accountLetter == "A")
    #expect(row.senders == "beta Alias")
    #expect(row.messageCount == 2)
    #expect(row.subject == "Fixture letter 3")
    #expect(row.unread && row.hasAttachment && !row.starred && !row.hasDraft)
    #expect(row.date == Date(ms: 1_795_925_689_808))
    // One section: Important alone, with the engine's count.
    #expect(LiveMap.splitTabs(page) == [TabInfo(tab: .important, title: "Important", unread: 3, total: 3)])
}

@Test func emptySplitsAreAPlaceNotTabs() throws {
    guard case .view(let page) = try Fixture.answer(json: J.view(rows: [], important: (0, 0), other: (0, 0))) else { throw TestFailure(description: "view") }
    #expect(LiveMap.splitTabs(page).isEmpty)
}

@Test func subjectsAndDraftRows() throws {
    #expect(LiveMap.subject("  ") == Words.noSubject)
    let rows = try JSONDecoder().decode([DraftRow].self, from: Data(#"""
    [{"on_server":false,"account":"work","id":"d-1","local":true,"revision":2,"conversation":null,"to":["Ana Duarte <ana@x.example>"],"subject":"","preview":"Hi","date":1796000000000},
     {"on_server":true,"account":"work","id":"r-9","local":false,"revision":0,"conversation":null,"to":[],"subject":"Server","preview":"","date":1}]
    """#.utf8))
    let mapped = rows.compactMap { LiveMap.draftRow($0, account: nil) }
    #expect(mapped.count == 1)
    #expect(mapped[0].senders == "To Ana")
    #expect(mapped[0].subject == Words.noSubject)
    #expect(mapped[0].draftID == UIDraftID("d-1"))
    #expect(LiveID.key(mapped[0].id) == nil)
}

@Test func readerFixtureMapsMessagesAndBodies() throws {
    guard case .readerWithBodies(let r) = try Fixture.answer("answer_reader_with_bodies.json") else { throw TestFailure(description: "reader") }
    guard case .directory(let d) = try Fixture.answer("answer_directory_doc.json") else { throw TestFailure(description: "dir") }
    let alpha = d.accounts.first
    let c = LiveMap.conversation(r.page, messages: r.page.messages, account: alpha, failures: [:], offline: false)
    #expect(c.subject == "Fixture letter 3")
    #expect(c.accountName == "alpha" && c.accountLetter == "A")
    #expect(c.messages.count == 1)
    let m = c.messages[0]
    #expect(m.id == UIMessageID("alpha:g:m:1a2258345d000013"))
    #expect(m.fromName == "beta Alias" && m.fromAddress == "beta@fixture-alias.invalid")
    #expect(!m.isMe && m.unread)
    // The account's own address is "me".
    #expect(m.toLine == "to me")
    #expect(m.body == .text("Body of letter 3, sent by the stand-in."))
}

@Test func bodiesNotHereLoadOrSayWhy() throws {
    guard case .reader(let page) = try Fixture.answer(json: J.reader("work", "t1", messages: [
        J.message("m1", text: nil), J.message("m2", text: nil, fetchable: false), J.message("m3", text: nil),
    ])) else { throw TestFailure(description: "reader") }
    let failures: [WireMessageID: String] = ["m3": "This message couldn't be downloaded."]
    let c = LiveMap.conversation(page, messages: page.messages, account: nil, failures: failures, offline: false)
    #expect(c.messages[0].body == .loading(expectedLines: 10))
    #expect(c.messages[1].body == .failed(reason: LiveMap.notDownloaded))
    #expect(c.messages[2].body == .failed(reason: "This message couldn't be downloaded."))
    #expect(c.messages[0].attachments == [Attachment(id: "p1", name: "plan.pdf", byteCount: 2048)])
    let offline = LiveMap.conversation(page, messages: page.messages, account: nil, failures: [:], offline: true)
    #expect(offline.messages[0].body == .failed(reason: Words.offlineLine))
}

@Test func draftMapping() throws {
    guard case .draft(let d) = try Fixture.answer("answer_draft_saved.json") else { throw TestFailure(description: "draft") }
    let ui = LiveMap.draft(d, account: nil)
    #expect(ui.id == UIDraftID("9fd59d86-5c8a-4cc6-8d0a-27dd5f834dd5"))
    #expect(ui.to == ["beta@inbox-fixture.invalid"] && ui.subject == "From the phone")
    #expect(ui.fromAddress == "alpha@inbox-fixture.invalid")
    #expect(ui.replyTo == nil && ui.quoted == nil)
    guard case .draft(let reply) = try Fixture.answer(json: J.draft("d2", revision: 1, mode: "Reply", thread: "t1")) else { throw TestFailure(description: "draft") }
    #expect(LiveMap.draft(reply, account: nil).replyTo == LiveID.conversation(WireKey(account: "work", id: "t1")))
}

@Test func faultsReadAsSentences() {
    #expect(LiveMap.mailError(InboxError.fault(.readOnly), mac: nil).message == Words.readOnlyLine)
    #expect(LiveMap.mailError(InboxError.fault(.stale), mac: nil).message == "The mailbox changed. Try again.")
    #expect(LiveMap.mailError(InboxError.transport(URLError(.timedOut)), mac: "Studio Mac").message == "Studio Mac didn't answer.")
    #expect(LiveMap.mailError(InboxError.unauthorized, mac: nil).message == LiveMap.pairAgain)
    #expect(LiveMap.mailError(InboxError.fault(.provider(ProviderFailure(kind: .notFound, reason: "gone"))), mac: nil).message
            == "This mail is no longer on the server.")
    #expect(LiveMap.mailError(MailError("as is"), mac: nil).message == "as is")
}

@Test func idsRoundTrip() {
    let key = WireKey(account: "acc:with:colons", id: "t:1")
    #expect(LiveID.key(LiveID.conversation(key)) == key)
    #expect(LiveID.key(UIConversationID("no separator")) == nil)
    #expect(LiveID.operation(LiveID.undo(OperationID(42))) == OperationID(42))
    #expect(LiveID.operation(LiveID.undo(nil)) == nil)
    #expect(LiveID.submission(LiveID.outgoing(SubmissionID(6))) == SubmissionID(6))
}

@Test func launchOptions() {
    #expect(LaunchOptions.parse(arguments: ["app", "-BoxMailDemo"], environment: [:]).demo == .standard)
    #expect(LaunchOptions.parse(arguments: ["app", "-BoxMailDemo", "offline"], environment: [:]).demo == .offline)
    #expect(LaunchOptions.parse(arguments: ["app"], environment: ["BOXMAIL_DEMO": "firstSync"]).demo == .firstSync)
    #expect(LaunchOptions.parse(arguments: ["app", "-BoxMailDemo", "twoSenders"], environment: [:]).demo == .twoSenders)
    let pair = LaunchOptions.parse(arguments: ["app", "-BoxMailPairingLink", loopbackLink, "-BoxMailEphemeral"], environment: [:])
    #expect(pair.pairingLink == loopbackLink && pair.ephemeral && pair.demo == nil)
    #expect(LaunchOptions.parse(arguments: ["app"], environment: ["BOXMAIL_PAIRING_LINK": loopbackLink]).pairingLink == loopbackLink)
    #expect(LaunchOptions.parse(arguments: ["app"], environment: [:]) == LaunchOptions())
}
