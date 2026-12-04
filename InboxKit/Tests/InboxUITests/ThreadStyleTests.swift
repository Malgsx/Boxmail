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
