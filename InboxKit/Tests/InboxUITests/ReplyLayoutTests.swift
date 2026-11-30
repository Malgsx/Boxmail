import Foundation
import Testing
@testable import InboxUI

/// Newest on top, and a reply that starts clean above its quote.
@Suite struct ReplyLayoutTests {
    func m(_ i: Int, unread: Bool = false) -> Message {
        Message(id: MessageID("m\(i)"), fromName: "A", fromAddress: "a@x", toLine: "to me",
                date: fixedNow.addingTimeInterval(Double(i) * 60), unread: unread, preview: "", body: .text("text \(i)"))
    }

    // MARK: Order

    @Test func newestFirstOrderFoldingAndNew() {
        let messages = [m(1), m(2), m(3, unread: true), m(4, unread: true)]
        #expect(ConversationRules.displayed(messages, newestFirst: true).map(\.id.rawValue) == ["m4", "m3", "m2", "m1"])
        #expect(ConversationRules.displayed(messages, newestFirst: false).map(\.id.rawValue) == ["m1", "m2", "m3", "m4"])
        // Folding doesn't depend on order: the newest and the newest unread are open, the rest fold.
        #expect(ConversationRules.openMessages(messages, unfolded: []) == [MessageID("m4")])
        // "New" heads the unread ones: at the top when newest first, before m3 when oldest first.
        #expect(ConversationRules.firstNewIndex(messages, newestFirst: true) == 0)
        #expect(ConversationRules.firstNewIndex(messages, newestFirst: false) == 2)
        // All read, or all unread: no "New".
        #expect(ConversationRules.firstNewIndex([m(1), m(2)], newestFirst: true) == nil)
        #expect(ConversationRules.firstNewIndex([m(1, unread: true), m(2, unread: true)], newestFirst: true) == nil)
        // An unread one below a newer read one (marked unread by hand): "New" above it.
        #expect(ConversationRules.firstNewIndex([m(1), m(2, unread: true), m(3)], newestFirst: true) == 1)
    }

    @Test func newestFirstOpensAtTheTop() {
        let long = (1...9).map { m($0, unread: $0 == 9) }
        #expect(ConversationRules.scrollAnchor(long, newestFirst: false) == MessageID("m8"))
        #expect(ConversationRules.scrollAnchor(long, newestFirst: true) == nil)
    }

    @Test func theSettingIsOnByDefaultAndKept() throws {
        let suite = "boxmail-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(MessageOrder.newestFirst(defaults))
        MessageOrder.set(newestFirst: false, defaults)
        #expect(!MessageOrder.newestFirst(defaults))
        #expect(MessageOrder.title == "Most recent message on top")
    }

    // MARK: The words and the quote apart

    let quote = "On Mon, 30 Nov 2026 11:41:40 -0500, Sender Name <sender@example.com> wrote:\n> Hi\n>\n> ————————\n> Sender Name\n> Example Co.\n"

    /// The shape seen on the phone: an IMAP reply draft whose text is the attribution and the
    /// quoted lines, nothing recorded apart.
    @Test func anIMAPReplyDraftWithTheQuoteInItsText() {
        let parts = DraftText.split(body: quote, quote: "")
        #expect(parts.body == "")
        #expect(parts.quote == quote)
        // Sent: the words, a blank line, the quote, once.
        #expect(DraftText.join(body: "Thanks, see you there.", quote: parts.quote) == "Thanks, see you there.\n\n" + quote)
        #expect(DraftText.join(body: "", quote: parts.quote) == "\n\n" + quote)
    }

    @Test func theEnginesOwnShapeSplitsExactly() {
        // make_draft: body "\n\n" + quote, quote recorded.
        let fresh = DraftText.split(body: "\n\n" + quote, quote: quote)
        #expect(fresh.body == "" && fresh.quote == quote)
        #expect(DraftText.join(body: fresh.body, quote: fresh.quote) == "\n\n" + quote)
        // Words written, saved by parts (set_parts), read back.
        let saved = "Line one\n\nLine two\n" + "\n\n" + quote
        let back = DraftText.split(body: saved, quote: quote)
        #expect(back.body == "Line one\n\nLine two\n" && back.quote == quote)
        #expect(DraftText.join(body: back.body, quote: back.quote) == saved)
        // The same with nothing recorded (a legacy save): the trailing block is found.
        let legacy = DraftText.split(body: saved, quote: "")
        #expect(legacy.body == back.body && legacy.quote == quote)
        #expect(DraftText.join(body: legacy.body, quote: legacy.quote) == saved)
        // CRLF from another client reads the same.
        #expect(DraftText.split(body: saved.replacingOccurrences(of: "\n", with: "\r\n"), quote: "").body == back.body)
    }

    @Test func undatedAttributionNestedQuotesAndForwards() {
        let nested = "Ana <ana@x.example> wrote:\n> Sure.\n>\n>> Earlier words\n"
        #expect(DraftText.split(body: "Ok!\n\n" + nested, quote: "") == ("Ok!", nested))
        let forward = DraftText.forwardMark + "\nFrom: Ana <ana@x.example>\nSubject: Plans\n\nSee below.\n"
        #expect(DraftText.split(body: "\n\n" + forward, quote: forward) == ("", forward))
        #expect(DraftText.split(body: "FYI\n\n" + forward, quote: "") == ("FYI", forward))
    }

    @Test func wordsThatOnlyLookLikeAQuoteStay() {
        // "wrote:" followed by ordinary lines isn't a quote block; nor a quote mid-text.
        let text = "Ana wrote: a lovely note\nthat I read twice.\n\n> a quoted line\nand my answer"
        #expect(DraftText.split(body: text, quote: "") == (text, nil))
        #expect(DraftText.split(body: "Just words.", quote: "") == ("Just words.", nil))
        // A quote recorded that the text no longer ends with: the text is all the words.
        #expect(DraftText.split(body: "Mine", quote: quote) == ("Mine", quote))
    }

    @Test func theAttributionIsTheEnginesFormat() throws {
        let zone = try #require(TimeZone(secondsFromGMT: -5 * 3600))
        let date = Date(timeIntervalSince1970: 1_796_056_900)  // Mon 30 Nov 2026 16:41:40 UTC
        let q = DraftText.replyQuote(from: "Sender Name <sender@example.com>", date: date, text: "Hi\n\n> old", timeZone: zone)
        #expect(q == "On Mon, 30 Nov 2026 11:41:40 -0500, Sender Name <sender@example.com> wrote:\n> Hi\n> \n>> old\n")
        #expect(DraftText.split(body: q, quote: "") == ("", q))
    }

    // MARK: The composer's start

    @Test func whereTheCursorStarts() {
        var reply = Draft(id: DraftID("d"), replyTo: ConversationID("c"), accountID: AccountID("a"), fromName: "", fromAddress: "",
                          to: ["Ana"], subject: "Re: x", quoted: quote)
        #expect(ComposeFocus.initial(for: reply) == .body)
        reply.replyTo = nil
        #expect(ComposeFocus.initial(for: reply) == .body)  // a reply draft reopened from Drafts
        let forward = Draft(id: DraftID("f"), accountID: AccountID("a"), fromName: "", fromAddress: "", subject: "Fwd: x",
                            quoted: DraftText.forwardMark + "\nFrom: A\n\nHi\n")
        #expect(ComposeFocus.initial(for: forward) == .to)
        var addressed = forward
        addressed.to = ["Ana"]
        #expect(ComposeFocus.initial(for: addressed) == .body)
        #expect(ComposeFocus.initial(for: Draft(id: DraftID("n"), accountID: AccountID("a"), fromName: "", fromAddress: "")) == nil)
    }

    @Test @MainActor func aDemoReplyStartsEmptyAboveItsQuoteAndSendsReplyOnTop() async throws {
        let s = demo()
        let model = InboxModel(service: s)
        await model.start()
        let pip = try #require(model.rows.first { $0.subject == "Pip's party on Saturday" })
        await model.reply(to: pip.id)
        let compose = try #require(model.compose)
        #expect(compose.draft.body == "")
        #expect(compose.initialFocus == .body)
        #expect(compose.showsQuoted)
        let q = try #require(compose.draft.quoted)
        #expect(q.hasPrefix("On ") && q.contains(" wrote:\n> Perfect. The party starts at 4"))
        compose.body = "We'll be there at 3:30."
        #expect(compose.draft.messageText == "We'll be there at 3:30.\n\n" + q)
        let hold = try await s.send(compose.draft)
        await s.deliver(hold.id)
        let sent = try await s.conversation(pip.id).messages.last
        #expect(sent?.body == .text("We'll be there at 3:30.\n\n" + q))
    }

    @Test @MainActor func aDemoForwardStartsInTo() async throws {
        let s = demo()
        let model = InboxModel(service: s)
        await model.start()
        let pip = try #require(model.rows.first { $0.subject == "Pip's party on Saturday" })
        await model.forward(pip.id)
        let compose = try #require(model.compose)
        #expect(compose.draft.body == "" && compose.draft.to.isEmpty)
        #expect(compose.initialFocus == .to)
        #expect(compose.draft.quoted?.hasPrefix(DraftText.forwardMark) == true)
    }

    /// The saved demo draft has the IMAP shape (words, blank line, attribution and quoted lines):
    /// reopened, the person's words are the message and the quote is apart.
    @Test func theSavedDemoDraftKeepsItsWordsAboveTheQuote() async throws {
        let s = demo()
        let d = try await s.draft(DraftID("d-saturday"))
        #expect(d.body == "10:30 is fine. I'll")
        #expect(d.quoted?.hasPrefix("On ") == true && d.quoted?.contains("Ana Duarte <") == true)
        #expect(d.quoted?.contains("> Actually the forecast says rain until 10, so maybe 10:30.") == true)
        #expect(ComposeFocus.initial(for: d) == .body)
    }
}
