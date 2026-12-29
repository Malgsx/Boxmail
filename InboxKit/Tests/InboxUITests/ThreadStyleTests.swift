import Foundation
import Testing
@testable import InboxUI

@Suite struct ThreadStyleTests {
    @Test func cutsTheQuotedReply() {
        #expect(ThreadStyle.own("Sounds good.\n\nOn Tue, 3 Dec 2026 at 18:24, Ana <ana@x.example> wrote:\n> Lunch?\n> Thai?") == "Sounds good.")
        #expect(ThreadStyle.own("Yes!\r\n\r\nOn Tue, 3 Dec 2026 at 18:24, Ana Longname\r\n<ana@x.example> wrote:\r\n> Lunch?") == "Yes!")
        #expect(ThreadStyle.own("See below\n> old line\nmore") == "See below")
        #expect(ThreadStyle.own("FYI\n\n-----Original Message-----\nFrom: x") == "FYI")
    }

    @Test func cutsTheSignature() {
        let text = "Hello sir\n\n--\n*Jordan Example *\nCo - Founder\n\n555-0100 | j@x.example\n<https://social.example/in/x/>"
        #expect(ThreadStyle.own(text) == "Hello sir")
        #expect(ThreadStyle.cuts(text))
        #expect(!ThreadStyle.cuts("Hello sir"))
        #expect(ThreadStyle.own("A -- B\nstill here") == "A -- B\nstill here")
    }

    @Test func linksForCardsComeFromWhatWasWritten() {
        let text = "Look: https://shop.example/item/1 and https://shop.example/item/1 again, http://b.example\nftp://no.example mailto:a@x.example https://c.example\n\n--\nMe\nhttps://sig.example"
        #expect(LinkPreviews.links(in: text).map(\.absoluteString) == ["https://shop.example/item/1", "http://b.example"])
        #expect(LinkPreviews.links(in: "no links here").isEmpty)
        #expect(LinkPreviews.opensDirectly(URL(string: "https://shop.example/item/1")!))
        #expect(!LinkPreviews.opensDirectly(URL(string: "https://user:pw@shop.example/")!))
        #expect(!LinkPreviews.opensDirectly(URL(string: "http://192.168.1.4/")!))
        #expect(!LinkPreviews.opensDirectly(URL(string: "https://shop.example:8443/")!))
    }

    /// A signature with no "--" line (as formatted mail turns to text) is still told apart;
    /// its links give no card, its repeats are tidied, and a real link above it gets the card.
    @Test func signatureWithoutTheDashesAndItsLinks() {
        let sig = "Jordan Example\nBusiness Analyst\n555-010-0199 <tel:555-010-0199> |\njordan@x.example\n<mailto:jordan@x.example>\n <http://www.social.example/in/jordan/>"
        #expect(ThreadStyle.parts(sig).body.isEmpty)
        #expect(ThreadStyle.own(sig) == "Jordan Example\nBusiness Analyst\n555-010-0199 |\njordan@x.example\nhttp://www.social.example/in/jordan/")
        #expect(LinkPreviews.links(in: sig).isEmpty)
        #expect(!ThreadStyle.cuts(sig))
        let mail = "Here is the wish list: https://shop.example/hz/wishlist/ls/ABC123\nand the doc <https://docs.example/d/42>\n\n" + sig
        #expect(ThreadStyle.own(mail) == "Here is the wish list: https://shop.example/hz/wishlist/ls/ABC123\nand the doc https://docs.example/d/42")
        #expect(LinkPreviews.links(in: mail).map(\.absoluteString) == ["https://shop.example/hz/wishlist/ls/ABC123", "https://docs.example/d/42"])
        #expect(ThreadStyle.cuts(mail))
        // Two short lines with a number in them are words, not a signature.
        #expect(ThreadStyle.parts("Sounds good.\n\nCall me on 555-010-0199\nafter five").signature == nil)
    }

    /// A table signature turned to text (pipes, "[photo]", numbered links) is a signature too.
    @Test func tableSignatureIsLeftOutAndTidied() {
        let sig = "[photo]|**Jordan Example **\n|Business Analyst\n|\n\n|[555-010-0199][1]\n|| [jordan@x.example][2]\n\n|\n\n|[][3]\n\n[1]: tel:555-010-0199\n[2]: mailto:jordan@x.example\n[3]: https://social.example/in/jordan"
        let mail = "Hiiiiii\n\n" + sig
        #expect(ThreadStyle.own(mail) == "Hiiiiii")
        #expect(ThreadStyle.cuts(mail))
        #expect(LinkPreviews.links(in: mail).isEmpty)
        #expect(ThreadStyle.own(sig) == "Jordan Example\nBusiness Analyst\n\n555-010-0199\njordan@x.example")
        // A table in what was written (one line) isn't taken for a signature.
        #expect(ThreadStyle.parts("Totals below\n|A|B|").signature == nil)
    }

    // MARK: Signature corpus
    //
    // Every signature shape the bubble leaves out, and look-alikes it must keep, as one line
    // each: (message, what the bubble shows). Add a new shape here when one turns up.
    static let jordan = "Jordan Example\nCo-Founder @ XYZ\nArtist\nSide Project open.news.example/pub/jordan\n\nContact : jordan@mail.example"
    static let emRule = String(repeating: "\u{2014}", count: 12)
    static let corpus: [(String, String)] = [
        // "--" (RFC 3676), with and without the trailing space, and a lone em dash.
        ("Hello sir\n\n--\nJordan Example\n555-0100", "Hello sir"),
        ("Hello sir\n\n-- \nJordan Example", "Hello sir"),
        ("Hello sir\n\n\u{2014}\nJordan Example", "Hello sir"),
        // A rule line, in each rule character (the user's shape first).
        ("Hello\n\n\(emRule)\n\(jordan)", "Hello"),
        ("Hello\n\n" + String(repeating: "\u{2500}", count: 20) + "\n\(jordan)", "Hello"),
        ("Hello\n\n" + String(repeating: "\u{2501}", count: 20) + "\n\(jordan)", "Hello"),
        ("Hello\n\n" + String(repeating: "\u{2015}", count: 20) + "\n\(jordan)", "Hello"),
        ("Hello\n\n" + String(repeating: "\u{2013}", count: 20) + "\n\(jordan)", "Hello"),
        ("Hello\n\n____________________\n\(jordan)", "Hello"),
        ("Hello\n\n--------------------\n\(jordan)", "Hello"),
        ("Hello\n\n====================\n\(jordan)", "Hello"),
        ("Hello\n\n***\n\(jordan)", "Hello"),
        ("Hello\n\n~~~~~~~~\n\(jordan)", "Hello"),
        // Spaced out, trailing spaces, CRLF, straight under the words, name and title only.
        ("Hello\n\n- - - - - -\n\(jordan)", "Hello"),
        ("Hello\n\n\(emRule)   \n\(jordan)", "Hello"),
        ("Hello\r\n\r\n\(emRule)\r\n" + jordan.replacingOccurrences(of: "\n", with: "\r\n"), "Hello"),
        ("Thanks!\n\(emRule)\nJordan Example\nCo-Founder", "Thanks!"),
        // In a reply chain: the quote under the signature is cut too.
        ("Hello\n\n\(emRule)\n\(jordan)\n\nOn Tue, 3 Dec 2026 at 18:24, Ana <ana@x.example> wrote:\n> Lunch?\n> https://quoted.example/x", "Hello"),
        // A table signature turned to text, and a closing contact block.
        ("Hiiiiii\n\n[photo]|**Jordan Example **\n|Business Analyst\n\n[1]: tel:555-010-0199", "Hiiiiii"),
        ("See you then.\n\nBest,\nJordan Example\nCo-Founder\n555-010-0199", "See you then."),
        // Look-alikes that stay whole (a divider of four or more is taken out of the bubble's
        // words; "---" and "***" stay).
        ("Notes\n=====\nShip on Friday", "Notes\n\nShip on Friday"),
        ("Plan\n\n---\nWe will ship the new build on Friday after the review is done.", "Plan\n\n---\nWe will ship the new build on Friday after the review is done."),
        ("Part one.\n\n***\nPart two starts here.", "Part one.\n\n***\nPart two starts here."),
        // The rule doesn't take these; the older checks do, as they did before the rule (pipe
        // rows at the end read as table leftovers, an Outlook header as a contact block).
        ("Totals\n\n-------\n| A | 1 |\n| B | 2 |", "Totals"),
        ("Below.\n\n________________________________\nFrom: Ana <ana@x.example>\nSent: Tuesday\nSubject: Lunch", "Below."),
        ("A -- B\nstill here", "A -- B\nstill here"),
        ("FYI\n\n---------- Forwarded message ---------\nFrom: x", "FYI"),
        ("FYI\n\n-----Original Message-----\nFrom: x", "FYI"),
    ]

    @Test(arguments: corpus) func signatureCorpus(_ message: String, _ shown: String) {
        #expect(ThreadStyle.own(message) == shown)
    }

    /// The user's thread: "Hello", a rule of em dashes, a signature with a link and an address.
    @Test func ruleLineSignatureIsLeftOut() {
        let mail = "Hello\n\n\(Self.emRule)\n\(Self.jordan)"
        let p = ThreadStyle.parts(mail)
        #expect(p.body == "Hello")
        #expect(p.signature == Self.jordan)
        #expect(ThreadStyle.cuts(mail))          // the "···" under the bubble
        #expect(LinkPreviews.links(in: mail).isEmpty)
        // A link in what was written still gets its card, and shows live and short.
        let linked = "Hello, the doc: https://docs.example/d/42\n\n\(Self.emRule)\n\(Self.jordan)"
        #expect(LinkPreviews.links(in: linked).map(\.absoluteString) == ["https://docs.example/d/42"])
        let shown = ThreadStyle.display(ThreadStyle.own(linked))
        #expect(String(shown.characters) == "Hello, the doc: docs.example/d/42")
        #expect(shown.runs.compactMap(\.link).map(\.absoluteString) == ["https://docs.example/d/42"])
        // In a reply chain, the signature's and the quote's links give no card.
        let reply = mail + "\n\nOn Tue, 3 Dec 2026 at 18:24, Ana <ana@x.example> wrote:\n> https://quoted.example/x"
        #expect(LinkPreviews.links(in: reply).isEmpty)
        #expect(ThreadStyle.cuts(reply))
        // Only the rule and the signature: the signature is the bubble, without the rule.
        let only = "\(Self.emRule)\n\(Self.jordan)"
        #expect(ThreadStyle.parts(only).body.isEmpty)
        #expect(ThreadStyle.own(only) == Self.jordan)
        #expect(LinkPreviews.links(in: only).isEmpty)
    }

    @Test func ruleLines() {
        #expect(ThreadStyle.isRule("———"))
        #expect(ThreadStyle.isRule(" = = = "))
        #expect(!ThreadStyle.isRule("--"))
        #expect(!ThreadStyle.isRule("-=-=-="))
        #expect(!ThreadStyle.isRule("---- Forwarded ----"))
    }

    @Test func bubbleTextHasLiveShortLinks() {
        let shown = ThreadStyle.display("See https://www.shop.example/cart/ or mail ana@x.example")
        #expect(String(shown.characters) == "See shop.example/cart or mail ana@x.example")
        let links = shown.runs.compactMap(\.link).map(\.absoluteString)
        #expect(links == ["https://www.shop.example/cart/", "mailto:ana@x.example"])
    }

    @Test func keepsTextThatOnlyLooksLikeAQuote() {
        #expect(ThreadStyle.own("On Friday we ship.\nBring cake.") == "On Friday we ship.\nBring cake.")
        // A reply sent with nothing above the quote: no quote in the bubble, no card for a link
        // in the quote, and the whole message offered.
        let empty = "On Thu, 3 Dec 2026 18:57:28 -0500, Ana <ana@x.example> wrote:\n> Hello\n> <https://social.example/in/ana/>"
        #expect(ThreadStyle.own(empty) == ThreadStyle.onlyQuote)
        #expect(ThreadStyle.cuts(empty))
        #expect(LinkPreviews.links(in: empty).isEmpty)
        #expect(ThreadStyle.own("> only a quote") == ThreadStyle.onlyQuote)
        #expect(ThreadStyle.own("  Hello  \n") == "Hello")
    }

    /// A long message is a bubble too (it used to show in full on a card): its bubble shows
    /// its start. Text that isn't here yet isn't a text bubble (it shows bars in one).
    @Test func longTextIsABubbleCutShortAndMissingTextIsNot() {
        func message(_ body: MessageBody) -> Message {
            Message(id: "m", fromName: "Ana", fromAddress: "ana@x.example", toLine: "to me", date: Date(), preview: "", body: body)
        }
        #expect(ThreadStyle.isBubble(message(.text("Hi"))))
        #expect(!ThreadStyle.isLong(message(.text("Hi"))))
        #expect(ThreadStyle.isBubble(message(.text(String(repeating: "word ", count: 400)))))
        #expect(ThreadStyle.isLong(message(.text(String(repeating: "word ", count: 400)))))
        #expect(!ThreadStyle.isBubble(message(.loading(expectedLines: nil))))
    }
}
