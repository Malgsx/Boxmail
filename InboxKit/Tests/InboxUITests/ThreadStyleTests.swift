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

    @Test func keepsTextThatOnlyLooksLikeAQuote() {
        #expect(ThreadStyle.own("On Friday we ship.\nBring cake.") == "On Friday we ship.\nBring cake.")
        #expect(ThreadStyle.own("> only a quote") == "> only a quote")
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
