import Foundation
import Testing
@testable import InboxUI

/// The sanitizer reads any mail in time that grows with its length alone, and reads real-world
/// markup (unquoted values, single quotes, mixed case) the way a web view does.
@Suite struct SanitizerSpeedTests {
    static let size = 200_000
    /// 50 ms in an optimised build; unoptimised Swift (`swift test`'s default) runs several times
    /// slower, so the bound there is wider. Either is far from the minutes a backtracking
    /// pattern took; `timeGrowsWithLengthAlone` checks the shape of the growth itself.
    #if DEBUG
    static let bound: Duration = .milliseconds(150)
    #else
    static let bound: Duration = .milliseconds(50)
    #endif

    /// Each hostile shape, about 200 KB.
    static let hostile: [(String, String)] = [
        ("<a and spaces, never closed", "<a" + String(repeating: " ", count: size)),
        ("<meta and quotes", "<meta " + String(repeating: "\"'", count: size / 2)),
        ("<meta and one quote kind", "<meta " + String(repeating: "\"", count: size)),
        ("an unclosed quote then text", "<a href=\"" + String(repeating: "x>", count: size / 2)),
        ("unclosed quotes into many tags", String(repeating: "<a href=\"x><b>", count: size / 14)),
        ("many unclosed scripts", String(repeating: "<script>", count: size / 8)),
        ("many unclosed iframes and styles", String(repeating: "<iframe><style>", count: size / 15)),
        ("many links without an end", String(repeating: "<a href=https://x.example/p>w ", count: size / 30)),
        ("url( and spaces", "<style>a{background:url(" + String(repeating: " ", count: size) + "x)}</style>"),
        ("many url(", String(repeating: "url(  '  ", count: size / 9)),
        ("an unclosed comment", "<!--" + String(repeating: "-", count: size)),
        ("many comment starts", String(repeating: "<!--", count: size / 4)),
        ("only <", String(repeating: "<", count: size)),
        ("attributes without end", "<img" + String(repeating: " a=b", count: size / 4)),
        ("equals signs", "<img " + String(repeating: "=", count: size)),
        ("slashes", "<a" + String(repeating: "/", count: size)),
        ("end tags without end", String(repeating: "</a ", count: size / 4)),
        ("doctypes", String(repeating: "<!doctype ", count: size / 10)),
    ]

    private func time(_ body: () -> Void) -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        body()
        return clock.now - start
    }

    @Test func everyHostileShapeIsQuick() {
        // A warm-up, so the first case doesn't pay for loading.
        _ = ReaderHTML.prepare(MessageHTML(source: "<p>hi</p>"), showImages: false, dark: false)
        for (label, html) in Self.hostile {
            var hidden = 0
            let took = time {
                hidden = ReaderHTML.prepare(MessageHTML(source: html), showImages: false, dark: false).hiddenImages
            }
            #expect(took < Self.bound, "\(label): \(took)")
            _ = hidden
        }
    }

    @Test func findingALinksWordsIsQuick() {
        let url = URL(string: "https://x.example/p")!
        for (label, html) in Self.hostile {
            let took = time { _ = MailLink.words(for: url, in: html) }
            #expect(took < Self.bound, "\(label): \(took)")
        }
    }

    /// Twice the mail, about twice the time (a backtracking shape would take 4 times or far more).
    @Test func timeGrowsWithLengthAlone() {
        for (label, unit, count) in [("unclosed quotes", "<a href=\"x><b>", 7_000), ("<a and spaces", " ", 100_000),
                                      ("<meta quotes", "\"'", 50_000), ("url( and spaces", " ", 100_000)] {
            let lead = label == "<a and spaces" ? "<a" : label == "<meta quotes" ? "<meta " : label == "url( and spaces" ? "<style>url(" : ""
            let one = lead + String(repeating: unit, count: count)
            let two = lead + String(repeating: unit, count: count * 2)
            _ = ReaderHTML.sanitize(one, showImages: false, inline: [])
            let a = (0..<3).map { _ in time { _ = ReaderHTML.sanitize(one, showImages: false, inline: []) } }.min()!
            let b = (0..<3).map { _ in time { _ = ReaderHTML.sanitize(two, showImages: false, inline: []) } }.min()!
            #expect(b < a * 3 + .milliseconds(2), "\(label): \(a) then \(b) for twice the length")
        }
    }

    @Test func aHugeMessageIsCutWithALine() {
        let big = String(repeating: "<p>Hello there, reader.</p>", count: 60_000)   // 1.6 MB
        let p = ReaderHTML.prepare(MessageHTML(source: big), showImages: false, dark: false)
        #expect(p.document.utf8.count < HTMLScan.maxBytes + 2_000)
        #expect(p.document.contains("too long to show here"))
        let small = ReaderHTML.prepare(MessageHTML(source: "<p>Short</p>"), showImages: false, dark: false)
        #expect(!small.document.contains("too long"))
    }

    @Test func aCutNeverSplitsACharacter() {
        let big = String(repeating: "é", count: HTMLScan.maxBytes)   // 2 bytes each
        let (bytes, clipped) = HTMLScan.bytes(big)
        #expect(clipped)
        #expect(String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]) != nil)
    }
}

@Suite struct SanitizerMarkupTests {
    private func clean(_ html: String, show: Bool = false, inline: [MessageHTML.InlineImage] = []) -> ReaderHTML.Cleaned {
        ReaderHTML.sanitize(html, showImages: show, inline: inline)
    }

    @Test func unquotedLinksAndImagesKeepTheirPaths() {
        let c = clean("<a href=https://shop.example/sale/today?x=1&amp;y=2>Sale</a><IMG SRC=https://img.example/a/b/hero.png width=600>",
                      show: true)
        #expect(c.html.contains("<a href=\"https://shop.example/sale/today?x=1&amp;y=2\">Sale</a>"))
        #expect(c.html.contains("SRC=\"https://img.example/a/b/hero.png\""))
        #expect(c.hidden == 0)
        let hidden = clean("<img src=https://img.example/a/b/hero.png width=600>")
        #expect(hidden.html.contains("data-inbox-src=\"https://img.example/a/b/hero.png\""))
        #expect(hidden.hidden == 1)
    }

    @Test func aSelfClosingTagAfterAnUnquotedValue() {
        let c = clean("<img src=https://img.example/x.png />", show: true)
        #expect(c.html == "<img src=\"https://img.example/x.png\"/>")
        let path = clean("<a href=https://x.example/p/>p</a>")
        #expect(path.html == "<a href=\"https://x.example/p/\">p</a>", "an unquoted value ending in / is its own")
    }

    @Test func singleQuotesAndMixedCase() {
        let c = clean("<TD Style='color:#333; font-family:\"Helvetica\"' BGCOLOR='#fff' OnClick='x()'>Hi</TD>")
        #expect(c.html == "<TD Style=\"color:#333; font-family:&quot;Helvetica&quot;\" BGCOLOR=\"#fff\">Hi</TD>")
        let js = clean("<A HREF='JavaScript:alert(1)' onMouseOver=\"x()\">x</A>")
        #expect(js.html == "<A>x</A>")
    }

    @Test func cidAndDataPicturesStay() {
        let png = MessageHTML.InlineImage(contentID: "<logo@x>", mime: "image/png", data: Data([1, 2, 3]))
        let c = clean("<img src=cid:logo@x alt=Logo><img src='data:image/gif;base64,R0lGOD=='><img src=\"cid:gone@x\">", inline: [png])
        #expect(c.html.contains("<img src=\"data:image/png;base64,AQID\" alt=\"Logo\">"))
        #expect(c.html.contains("<img src=\"data:image/gif;base64,R0lGOD==\">"))
        #expect(c.html.contains("<img>"), "a missing part's src goes")
        #expect(c.hidden == 0)
    }

    @Test func styleBlocksStay() {
        let css = "<style type=\"text/css\"><!-- .a > .b { color: red } @media (max-width:600px){ td{display:block} } --></style><p class=a>x</p>"
        let c = clean(css)
        #expect(c.html.contains("<style type=\"text/css\"> .a > .b { color: red } @media (max-width:600px){ td{display:block} } </style>"))
        #expect(c.html.contains("<p class=\"a\">x</p>"))
        // Nothing in a style sheet reads as a tag.
        let sneaky = clean("<svg><style><img src=https://evil.test/x onerror=alert(1)></style></svg>")
        #expect(!sneaky.html.contains("<img"))
        #expect(!sneaky.html.lowercased().contains("<img"))
    }

    @Test func anUnbalancedQuoteSwallowsNothing() {
        let c = clean("<a href=\"https://x.example/p>Read more</a><p>Next paragraph</p><img src=\"https://evil.test/t.gif\" onerror=\"x()\">")
        #expect(c.html.contains("Read more"))
        #expect(c.html.contains("<p>Next paragraph</p>"))
        #expect(!c.html.contains("onerror"))
        #expect(!c.html.contains(" src=\"https://evil.test"), "a remote src survived")
        let handler = clean("<img src=x.png alt=\"oops onerror=alert(1)>text after")
        #expect(handler.html.contains("text after"))
        // The value ends at the '>': the handler is words in it, not an attribute.
        #expect(handler.html == "<img alt=\"oops onerror=alert(1)\">text after")
        let atEnd = clean("<p>Before</p><img src=\"https://evil.test/x.gif")
        #expect(atEnd.html == "<p>Before</p>")
    }

    @Test func aQuotedValueMayHoldAGreaterThan() {
        let c = clean("<img alt=\"a > b\" src=\"cid:none\"><p>after</p>")
        #expect(c.html.contains("alt=\"a > b\""))
        #expect(c.html.contains("<p>after</p>"))
    }

    @Test func commentsAndConditionalsGoTheirContentStays() {
        let c = clean("<!--[if mso]><table><tr><td>Outlook</td></tr></table><![endif]--><!--[if !mso]><!--><p>Everyone</p><!--<![endif]-->")
        #expect(c.html == "<p>Everyone</p>")
        let odd = clean("<!--> <p>a</p> <!---> <p>b</p> <!-- x --!> <p>c</p>")
        #expect(odd.html.contains("<p>a</p>") && odd.html.contains("<p>b</p>") && odd.html.contains("<p>c</p>"))
    }

    @Test func strayLessThansAreText() {
        let c = clean("<p>1 < 2 and 3 <4</p><p>a <-- b</p>")
        #expect(c.html == "<p>1 &lt; 2 and 3 &lt;4</p><p>a &lt;-- b</p>")
    }

    @Test func aRealNewsletter() {
        let html = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
        <html xmlns=http://www.w3.org/1999/xhtml><head><meta charset=utf-8><title>Weekly</title>
        <style>@media screen{.wrap{width:100%!important}}</style></head>
        <body style='margin:0' onload=track()><table role=presentation width=100% cellpadding=0><tr>
        <td align=center><a href=https://news.example/r/abc?u=1 target=_blank><img src=https://cdn.example/i/logo.png alt=News width=120 height=40 border=0></a>
        <img src=https://t.example/o/abc.gif width=1 height=1></td></tr></table></body></html>
        """
        let c = clean(html)
        #expect(c.html.hasPrefix("<!DOCTYPE html PUBLIC"))
        #expect(c.html.contains("<html xmlns=\"http://www.w3.org/1999/xhtml\">"))
        #expect(!c.html.contains("<meta"))
        #expect(c.html.contains("<title>Weekly</title>"))
        #expect(c.html.contains("<style>@media screen{.wrap{width:100%!important}}</style>"))
        #expect(c.html.contains("<body style=\"margin:0\">"))
        #expect(c.html.contains("<a href=\"https://news.example/r/abc?u=1\" target=\"_blank\">"))
        #expect(c.html.contains("data-inbox-src=\"https://cdn.example/i/logo.png\""))
        #expect(!c.html.contains("t.example"), "the tracking pixel stayed")
        #expect(c.hidden == 1)
    }

    @Test func theLinkWordsFollowUnquotedHrefs() {
        let html = "<a href=https://evil.example/login>https://bank.example</a> <a href=https://ok.example/x>ok</a>"
        #expect(MailLink.words(for: URL(string: "https://evil.example/login")!, in: html) == "https://bank.example")
        #expect(MailLink.words(for: URL(string: "https://ok.example/x")!, in: html) == "ok")
        // A link left open ends where the next starts.
        let open = "<a href=https://a.example/>first <a href=https://b.example/>second</a>"
        #expect(MailLink.words(for: URL(string: "https://a.example/")!, in: open) == "first")
    }
}
@MainActor
@Suite struct PreparedAwayTests {
    @Test func aLongMessageIsMadeAwayFromTheMainActorThenShown() async throws {
        let demo = DemoMailService(options: .init(scenario: .standard, latency: .zero, bodyDelay: .zero))
        let model = InboxModel(service: demo)
        let conversation = ConversationModel(id: ConversationID("c1"), service: demo, parent: model)
        let long = String(repeating: "<p>Paragraph of a long newsletter.</p>", count: 3_000)
        let message = Message(id: MessageID("m-long"), fromName: "News", fromAddress: "news@example.com", toLine: "to me",
                              date: Date(), unread: false, preview: "", body: .text("x"), html: MessageHTML(source: long))
        #expect(long.utf8.count >= ConversationModel.backgroundPrepareBytes)
        #expect(conversation.prepared(message, dark: false) == nil, "a long message was cleaned on the main actor")
        #expect(conversation.isPreparing(message, dark: false))
        for _ in 0..<500 where conversation.isPreparing(message, dark: false) { try await Task.sleep(for: .milliseconds(2)) }
        let done = try #require(conversation.prepared(message, dark: false))
        #expect(done.document.contains("Paragraph of a long newsletter."))
        #expect(!conversation.isPreparing(message, dark: false))
        // A short one is made at once.
        let short = Message(id: MessageID("m-short"), fromName: "A", fromAddress: "a@example.com", toLine: "to me",
                            date: Date(), unread: false, preview: "", body: .text("x"), html: MessageHTML(source: "<p>Hi</p>"))
        #expect(conversation.prepared(short, dark: false) != nil)
    }
}
