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

    @Test func longOrMissingTextIsNotABubble() {
        func message(_ body: MessageBody) -> Message {
            Message(id: "m", fromName: "Ana", fromAddress: "ana@x.example", toLine: "to me", date: Date(), preview: "", body: body)
        }
        #expect(ThreadStyle.isBubble(message(.text("Hi"))))
        #expect(!ThreadStyle.isBubble(message(.text(String(repeating: "word ", count: 400)))))
        #expect(!ThreadStyle.isBubble(message(.loading(expectedLines: nil))))
    }
}
