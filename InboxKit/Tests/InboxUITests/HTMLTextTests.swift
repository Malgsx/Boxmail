import Foundation
import Testing
@testable import InboxUI

/// HTMLText: readable plain text from the shapes real mail takes, never markup.
@Suite struct HTMLTextTests {
    /// No tag survives: nothing like "<td" or "</p>" anywhere.
    func noTags(_ s: String) -> Bool {
        s.range(of: "<\\/?[a-zA-Z!][^>]*>?", options: .regularExpression) == nil
    }

    @Test func tableLayoutMarketingEmail() {
        let html = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
        <html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8"><title>Your order</title>
        <!--[if gte mso 9]><xml><o:OfficeDocumentSettings><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml><![endif]-->
        <style>td{font-family:Arial} .x > a{color:red}</style></head>
        <body style="-ms-text-size-adjust:100%; -webkit-text-size-adjust:100%; margin:0; padding:0; width:100% !important; background:#eee">
        <table width="100%" cellpadding="0"><tr><td align="center">
          <table width="600"><tr><td><img src="https://x.example/logo.png" alt="Shop logo"></td></tr>
          <tr><td style="font-size:22px">Your order has shipped</td></tr>
          <tr><td>Arriving <b>Friday</b>.</td></tr>
          <tr><td>Order</td><td>#123-456</td></tr>
          <tr><td><a href="https://x.example/track?id=1&amp;u=2">Track package</a></td></tr>
          </table>
        </td></tr></table>
        <img src="https://t.example/o.gif" width="1" height="1">
        </body></html>
        """
        let text = HTMLText.plain(fromHTML: html)
        #expect(noTags(text))
        #expect(!text.contains("96"))
        #expect(!text.contains("font-family"))
        #expect(!text.contains("Your order\n"))  // the title is the head's, not the message's
        #expect(text.contains("Your order has shipped\nArriving Friday.\nOrder #123-456\nTrack package"))
        #expect(!text.contains("Shop logo"))
        #expect(!text.contains("https://"))
    }

    @Test func entityHeavyText() {
        let html = "<p>Fish &amp; chips &mdash; &pound;8.50 &times; 2 &hellip; &ldquo;caf&eacute;&rdquo; &#8217;n&#x2019; &#150; &copy;2026 &nbsp;&lt;not a tag&gt; AT&T &amp copy</p>"
        let text = HTMLText.plain(fromHTML: html)
        #expect(text == "Fish & chips — £8.50 × 2 … “café” ’n’ – ©2026 <not a tag> AT&T & copy")
    }

    @Test func preheaderWithZeroWidthPadding() {
        let pad = String(repeating: "&nbsp;&#847;&zwnj;", count: 60) + String(repeating: "\u{200B}\u{FEFF}\u{034F}", count: 10)
        let html = """
        <body><div style="display: none; max-height:0; overflow:hidden;">Big news inside \(pad)</div>
        <span style="color:transparent;display:none!important">Also hidden</span>
        <p>Visible\u{200B}\u{200C} words\u{2060}.</p>\(pad)</body>
        """
        let text = HTMLText.plain(fromHTML: html)
        #expect(text == "Visible words.")
        // The service's own preview, padding and all, as one clean line.
        #expect(HTMLText.previewLine("Big news inside \u{034F}\u{200C} \u{034F}\u{200C} \u{00A0}\u{FEFF} and more") == "Big news inside and more")
    }

    @Test func boxDrawingRuns() {
        let html = "<p>Above</p><p>━━━━━━━━━━━━━━━━━━━━</p><p>Below ═══ │ x │ y</p><div>▬▬▬▬▬▬</div>"
        #expect(HTMLText.plain(fromHTML: html) == "Above\n\nBelow │ x │ y")
        #expect(HTMLText.readable("Total\n────────────\n£12\n┌──┐") == "Total\n\n£12")
    }

    @Test func breaksAndParagraphs() {
        let html = "<div>Hi Jordan,<br>Line two<br/><br />After a gap</div><p>Para one.</p><p>Para   two\nwraps  here.</p><h2>Heading</h2>tail"
        #expect(HTMLText.plain(fromHTML: html) == "Hi Jordan,\nLine two\n\nAfter a gap\n\nPara one.\n\nPara two wraps here.\n\nHeading\n\ntail")
    }

    @Test func nestedLists() {
        let html = "<p>Changes:</p><ul><li>One</li><li>Two<ul><li>Two a</li><li>Two b</li></ul></li><li>Three</li></ul><ol><li>First</li><li>Second</li></ol>"
        let text = HTMLText.plain(fromHTML: html)
        #expect(text == "Changes:\n\n• One\n• Two\n  • Two a\n  • Two b\n• Three\n\n1. First\n2. Second")
    }

    @Test func linksKeepTheirWords() {
        let html = #"Read <a href="https://example.com/a?b=1&amp;c=2" title="x">the changelog</a> or <a href="mailto:a@b.example">write to us</a>.<a href="https://t.example/x"><img src="x.png" alt="pic"></a>"#
        #expect(HTMLText.plain(fromHTML: html) == "Read the changelog or write to us.")
    }

    @Test func scriptsStylesCommentsAndOddMarkup() {
        let html = """
        <style>p { color: red } /* <p>not text</p> */</style><script>if (a < b) { document.write("<p>no</p>") }</script>
        <!-- a comment <p>hidden</p> --><!--> <p>after empty comment</p> <![CDATA[ x ]]><?xml version="1.0"?>
        <p title="a > b">quoted &gt; in attribute</p><svg><text>svg words</text></svg><noscript>no script</noscript>
        <p>3 < 5 and 7 > 2</p>
        """
        #expect(HTMLText.plain(fromHTML: html) == "after empty comment\n\nquoted > in attribute\n\n3 < 5 and 7 > 2")
    }

    @Test func preKeepsItsLines() {
        let html = "<p>Log:</p><pre>line 1\n  indented\nline 3</pre><p>end</p>"
        #expect(HTMLText.plain(fromHTML: html) == "Log:\n\nline 1\n  indented\nline 3\n\nend")
    }

    /// The service's preview of an Outlook-made message, cut short inside a long tag: what the
    /// list showed as "96 <body style=…".
    @Test func cutShortPreviewOfMarkup() {
        let preview = #"96 <body style="-ms-text-size-adjust:100%; -webkit-text-size-adjust:100%; margin:0; padding:0; width:100% !important; font-family:-apple-system"#
        #expect(HTMLText.looksLikeMarkup(preview))
        #expect(HTMLText.previewLine(preview) == "")
        let longer = #"96 <body style="margin:0"> <table><tr><td>Your developer account renewal is due</td></tr></table> <a href="https://x"#
        #expect(HTMLText.previewLine(longer) == "Your developer account renewal is due")
    }

    @Test func plainTextIsLeftAlone() {
        let text = "Hi Ana,\r\n\r\nUse <b> for bold, and a < b.\r\n\r\n\r\n\r\nThanks   both\r\n"
        #expect(!HTMLText.looksLikeMarkup(text))
        #expect(HTMLText.readable(text) == "Hi Ana,\n\nUse <b> for bold, and a < b.\n\nThanks   both")
    }

    @Test func markupIsRecognised() {
        #expect(HTMLText.looksLikeMarkup("<!DOCTYPE html><p>x"))
        #expect(HTMLText.looksLikeMarkup("<div>Hello</div>"))
        #expect(HTMLText.looksLikeMarkup("<!--[if mso]><table><![endif]-->"))
        #expect(HTMLText.looksLikeMarkup("text <BODY>"))
        #expect(!HTMLText.looksLikeMarkup("I <3 this; x<y; <b> is bold"))
        #expect(!HTMLText.looksLikeMarkup("Reply to <ana@x.example> please"))
    }

    @Test func anOpenHiddenElementDoesNotHideEverything() {
        #expect(HTMLText.plain(fromHTML: #"<div style="display:none">Hidden but nothing else <p>is closed"#) == "Hidden but nothing else\n\nis closed")
    }

    @Test func largeMailIsQuick() {
        let cell = "<tr><td style=\"padding:4px;font:14px Arial\">Item &amp; more</td><td>&pound;1.00</td></tr>"
        let html = "<html><body><table>" + String(repeating: cell, count: 8_000) + "</table></body></html>"
        let start = Date()
        let text = HTMLText.plain(fromHTML: html)
        #expect(text.hasPrefix("Item & more £1.00\nItem & more"))
        #expect(Date().timeIntervalSince(start) < 3)
    }

    /// Every demo message's list line and text is readable: no markup.
    @Test func demoPreviewsAndBodiesHaveNoMarkup() async throws {
        let s = demo()
        for place: (Place, ListTab?) in [(.allInboxes, .important), (.allInboxes, .other)] {
            let page = try await s.listPage(place: place.0, tab: place.1, after: nil, limit: 100)
            for row in page.rows {
                #expect(noTags(row.preview), "row \(row.subject)")
                let c = try await s.conversation(row.id)
                for m in c.messages {
                    #expect(noTags(m.preview), "preview of \(row.subject)")
                    if case .text(let t) = m.body { #expect(noTags(t), "text of \(row.subject)") }
                }
            }
        }
    }

    @Test func demoHTMLMessages() async throws {
        let s = demo()
        let important = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50)
        let parcel = try #require(important.rows.first { $0.senders == "Parcelpath" })
        #expect(parcel.preview == "Your Pinecone Books order has shipped. It should arrive Friday.")
        let notice = try await s.conversation(parcel.id).messages[0]
        #expect(notice.html != nil)
        guard case .text(let text) = notice.body else { Issue.record("no text"); return }
        #expect(text.hasPrefix("PARCELPATH\nYour Pinecone Books order has shipped\nIt should arrive Friday, 5 December."))
        #expect(text.contains("Order PB‑20931\nCarrier Parcelpath Standard\nItems 2 books × £8.99"))
        #expect(!text.contains("96") && !text.contains("Your Pinecone Books order is on its way"))
        let other = try await s.listPage(place: .allInboxes, tab: .other, after: nil, limit: 50)
        let weekly = try #require(other.rows.first { $0.subject == "This week in Northwind" })
        let issue = try await s.conversation(weekly.id).messages[0]
        #expect(issue.html?.inlineImages.count == 1)
        let issueHTML = try #require(issue.html)
        let prepared = ReaderHTML.prepare(issueHTML, showImages: false, dark: false)
        #expect(prepared.hiddenImages == 1)
        #expect(prepared.document.contains("data:image/png;base64,"))
    }
}
