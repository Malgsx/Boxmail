import Foundation
import Testing
@testable import InboxUI

/// ReaderHTML: what reaches the web view runs nothing and fetches nothing until Show.
@Suite struct ReaderHTMLTests {
    let hostile = """
    <html><head><meta http-equiv="refresh" content="0;url=https://evil.test/"><base href="https://evil.test/">
    <link rel="stylesheet" href="https://evil.test/a.css"><meta http-equiv="Content-Security-Policy" content="default-src *">
    <script>alert(1)</script><style>body{background:url(https://evil.test/bg.png)}</style></head>
    <body onload="steal()"><iframe src="https://evil.test/frame"></iframe><object data="x.swf"></object><embed src="x">
    <form action="https://evil.test/post" method="post"><input name="password" value="x"><textarea>t</textarea><button>Go</button></form>
    <a href="javascript:alert(1)">js</a> <a href=" JaVaScRiPt:alert(2)">js2</a> <a href="data:text/html,<b>x</b>">data</a>
    <a href="https://ok.example/page" onclick="x()">ok</a> <a href="#top">top</a>
    <img src="https://img.example/hero.jpg" srcset="https://img.example/2x.jpg 2x" width="600" height="300" alt="Hero">
    <img src="http://img.example/plain.jpg" alt="Plain">
    <img src="//img.example/proto.jpg" alt="Proto">
    <img src="https://t.example/pixel.gif" width="1" height="1">
    <img src="https://t.example/pixel2.gif" style="width:1px;height:1px">
    <img src="file:///etc/passwd"> <img src="cid:logo@x" alt="Logo"> <img src="cid:missing@x">
    <td background="https://img.example/bg.jpg">cell</td>
    <video src="https://evil.test/v.mp4"></video>
    </body></html>
    """
    let png = MessageHTML.InlineImage(contentID: "<logo@x>", mime: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))

    @Test func nothingRunsAndNothingLoadsBeforeShow() throws {
        let p = ReaderHTML.prepare(MessageHTML(source: hostile, inlineImages: [png]), showImages: false, dark: false)
        let d = p.document.lowercased()
        // Ours is the only policy, and it comes first.
        let policyAt = try #require(d.range(of: "content-security-policy"))
        #expect(d.components(separatedBy: "content-security-policy").count == 2)
        #expect(d.distance(from: d.startIndex, to: policyAt.lowerBound) < 120)
        #expect(d.contains("default-src 'none'; img-src data:; style-src 'unsafe-inline'"))
        #expect(d.contains("form-action 'none'") && d.contains("base-uri 'none'") && d.contains("script-src 'none'"))
        for gone in ["<script", "alert(1)", "<iframe", "<object", "<embed", "<base", "<link", "http-equiv=\"refresh\"",
                     "onload", "onclick", "<input", "<textarea", "<form", "javascript:", "data:text/html", "srcset", "<video",
                     "file:///"] {
            #expect(!d.contains(gone), "still has \(gone)")
        }
        // Remote pictures wait under another name; trackers are gone; the part is written in.
        #expect(!d.contains(" src=\"https://img.example") && d.contains("data-inbox-src=\"https://img.example/hero.jpg\""))
        #expect(!d.contains("pixel.gif") && !d.contains("pixel2.gif"))
        #expect(d.contains("data-inbox-background=\"https://img.example/bg.jpg\""))
        #expect(d.contains("src=\"data:image/png;base64,iVBORw==\"") || d.contains("data:image/png;base64,"))
        #expect(d.contains("href=\"https://ok.example/page\"") && d.contains("href=\"#top\""))
        #expect(p.hiddenImages == 4)
        #expect(p.hasHiddenContent)
    }

    @Test func showAllowsHTTPSPicturesOnly() {
        let p = ReaderHTML.prepare(MessageHTML(source: hostile), showImages: true, dark: false)
        let d = p.document
        #expect(d.contains("img-src data: https:;"))
        #expect(d.contains("src=\"https://img.example/hero.jpg\""))
        #expect(d.contains("src=\"https://img.example/proto.jpg\""))
        // http stays blocked, and trackers never come.
        #expect(d.contains("data-inbox-src=\"http://img.example/plain.jpg\""))
        #expect(!d.contains("pixel.gif"))
        #expect(p.hiddenImages == 1)
        // The sender trusted on the Mac shows without asking.
        let trusted = ReaderHTML.prepare(MessageHTML(source: hostile, imagesAllowed: true), showImages: false, dark: false)
        #expect(trusted.document.contains("img-src data: https:;"))
    }

    @Test func theDoctypeStaysFirst() {
        let p = ReaderHTML.prepare(MessageHTML(source: "\u{FEFF}  <!DOCTYPE html PUBLIC \"x\"><html><body>Hi</body></html>"), showImages: false, dark: false)
        #expect(p.document.hasPrefix("<!DOCTYPE html PUBLIC \"x\"><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\""))
        let bare = ReaderHTML.prepare(MessageHTML(source: "<p>Hi</p>"), showImages: false, dark: false)
        #expect(bare.document.hasPrefix("<meta charset=\"utf-8\">"))
        #expect(!bare.hasHiddenContent)
    }

    @Test func darkModeSurfaces() {
        let designed = MessageHTML(source: "<table bgcolor=\"#ffffff\"><tr><td>Sale</td></tr></table>")
        #expect(ReaderHTML.prepare(designed, showImages: false, dark: true).surface == .lightBand)
        #expect(ReaderHTML.prepare(designed, showImages: false, dark: true).forcesLight)
        #expect(ReaderHTML.prepare(designed, showImages: false, dark: false).surface == .page)
        let unstyled = MessageHTML(source: "<div style=\"color:#222\">Thanks, see you then.</div>")
        let u = ReaderHTML.prepare(unstyled, showImages: false, dark: true)
        #expect(u.surface == .page && !u.forcesLight && u.document.contains("color-scheme\" content=\"light dark\""))
        let aware = MessageHTML(source: "<style>@media (prefers-color-scheme: dark){body{background:#000}}</style><p>x</p>")
        #expect(ReaderHTML.prepare(aware, showImages: false, dark: true).surface == .page)
    }

    @Test func linksSayWhereTheyGo() throws {
        let plainURL = try #require(URL(string: "https://northwind.example/changelog/48?utm_source=weekly"))
        let plain = MailLink(url: plainURL)
        #expect(plain.opens == .browser && plain.host == "northwind.example" && !plain.doubtful)
        let relayURL = try #require(URL(string: "https://click.mailrelay.example/r/8812"))
        let relay = MailLink(url: relayURL, words: "northwind.example/account")
        #expect(relay.namedHost == "northwind.example/account".split(separator: "/").first.map(String.init))
        #expect(relay.doubtful)
        #expect(Words.linkGoesTo(relay).contains("It goes to click.mailrelay.example."))
        let sameURL = try #require(URL(string: "https://links.bank.example/x"))
        let sameSite = MailLink(url: sameURL, words: "email.bank.example")
        #expect(sameSite.namedHost == nil)
        let credsURL = try #require(URL(string: "https://bank.example@evil.test:8443/"))
        let creds = MailLink(url: credsURL)
        #expect(creds.host == "evil.test" && creds.credentials && creds.port == 8443)
        let ipURL = try #require(URL(string: "http://192.168.1.4/login"))
        let ip = MailLink(url: ipURL)
        #expect(ip.ipHost && Words.linkGoesTo(ip).contains("secure"))
        for (address, opens) in [("javascript:alert(1)", MailLink.Opens.never), ("tel:+441234", .never), ("mailto:a@b.example", .composer)] {
            let url = try #require(URL(string: address))
            #expect(MailLink(url: url).opens == opens)
        }
        #expect(MailLink.registrable("a.b.shop.co.uk") == "shop.co.uk")
        #expect(MailLink.namedHost("Click here") == nil && MailLink.namedHost("invoice.pdf") == nil)
    }

    @Test func aLinksWordsAreFoundInItsMail() throws {
        let html = #"<p><a href="https://click.mailrelay.example/r/8812?dest=account&amp;x=1">northwind.example/account</a></p>"#
        let url = try #require(URL(string: "https://click.mailrelay.example/r/8812?dest=account&x=1"))
        #expect(MailLink.words(for: url, in: html) == "northwind.example/account")
        // Canonical host casing and trailing slash still match, and a benign decoy anchor does not hide a spoofed one.
        let decoy = #"<a href="https://EVIL.TEST">Click</a> <a href="https://evil.test/">bank.example</a>"#
        let target = try #require(URL(string: "https://evil.test/"))
        #expect(MailLink.words(for: target, in: decoy) == "bank.example")
    }

    @Test func sanitizerHandlesQuotedAnglesSlashSeparatorsAndTrackerStyles() {
        let tricky = """
        <img alt="Next >" src="https://img.example/arrow.png">
        <img/src="https://img.example/slash.png"/onerror="alert(1)">
        <img src="https://img.example/tight.png"onerror="alert(2)">
        <img alt="x src=data:image/png;base64,AA==" src="https://img.example/decoy.png">
        <img src="https://img.example/real.png" style="border-width:0;line-height:0">
        <img src="https://t.example/hidden-pixel.gif" style="max-width:600px;width:1px;height:1px">
        """
        let p = ReaderHTML.prepare(MessageHTML(source: tricky), showImages: false, dark: false)
        let d = p.document.lowercased()
        #expect(!d.contains("onerror"))
        #expect(!d.contains(" src=\"https://"))
        #expect(d.contains("data-inbox-src=\"https://img.example/arrow.png\""))
        #expect(d.contains("data-inbox-src=\"https://img.example/slash.png\""))
        #expect(d.contains("data-inbox-src=\"https://img.example/tight.png\""))
        #expect(d.contains("data-inbox-src=\"https://img.example/decoy.png\""))
        #expect(d.contains("data-inbox-src=\"https://img.example/real.png\""))
        #expect(!d.contains("hidden-pixel.gif"))
        #expect(p.hiddenImages == 5)
    }

    @Test func mailtoFillsANewMessage() throws {
        let url = try #require(URL(string: "mailto:help@parcelpath.example,b@x.example?subject=Order%20PB-20931&body=Hi%0Athere&cc=c@x"))
        let f = try #require(MailtoFields(url))
        #expect(f.to == ["help@parcelpath.example", "b@x.example"])
        #expect(f.subject == "Order PB-20931" && f.body == "Hi\nthere")
        let web = try #require(URL(string: "https://x.example"))
        #expect(MailtoFields(web) == nil)
    }
}
