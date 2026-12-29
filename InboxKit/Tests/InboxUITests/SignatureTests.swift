import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import InboxUI

@Suite struct SignatureTests {
    private let logo = SignatureImage(mime: "image/png", data: Data([255]), width: 140, height: 70,
                                      alt: "A & B", linkURL: "https://example.test/")
    private let link = SignatureLink(label: "Site", url: "https://example.test/")

    @Test func inlineAndExplicitLinks() {
        let sig = RichSignature(text: "Hi\n[Profile](https://example.test/me)", links: [link])
        let text = SignatureBuilder.plainText(for: sig)
        #expect(text == "Hi\nProfile (https://example.test/me)\nSite: https://example.test/")
        let html = SignatureBuilder.html(for: sig)
        #expect(html.contains(#"Hi<br><a href="https://example.test/me">Profile</a>"#))
        #expect(html.contains(#"<a href="https://example.test/">Site</a>"#))
        let parsed = SignatureBuilder.parse(text: text, html: html, image: nil)
        #expect(parsed.text == sig.text)
        #expect(parsed.links.first?.url == link.url)
        #expect(SignatureBuilder.html(for: parsed) == html)
    }

    @Test func automaticLinks() {
        let html = SignatureBuilder.html(for: .init(text: "(http://example.test/a?x=1&b=2), hello+work@example.test."))
        #expect(html.contains(#"(<a href="http://example.test/a?x=1&amp;b=2">http://example.test/a?x=1&amp;b=2</a>),"#))
        #expect(html.contains(#"<a href="mailto:hello+work@example.test">hello+work@example.test</a>."#))
        #expect(SignatureLink.href(" MAILTO:test@example.test ") == "mailto:test@example.test")
        for url in ["https:///foo", "https://", "mailto:", "javascript:x", "data:x", "https://x a", "https://a\\b"] {
            #expect(SignatureLink.href(url) == nil)
        }
    }

    @Test func placementAndWhitelist() {
        for placement in SignatureImagePlacement.allCases {
            let sig = RichSignature(text: "Hello", links: [link], image: logo, placement: placement)
            let html = SignatureBuilder.html(for: sig)
            #expect(html.contains(#"<a href="https://example.test/"><img src="cid:signature-image" alt="A &amp; B" width="140" height="70"></a>"#))
            switch placement {
            case .above: #expect(html.contains("</a><br>Hello"))
            case .below: #expect(html.contains("</span><br><a"))
            case .leading: #expect(html.contains("<table><tr><td"))
            }
            for tag in html.matches(of: /<\/?([a-z]+)/) {
                #expect(["div", "br", "a", "img", "span", "table", "tr", "td"].contains(String(tag.1)))
            }
            for style in html.matches(of: /style="([^"]*)"/) { #expect(style.1 == "vertical-align:middle") }
            let parsed = SignatureBuilder.parse(text: SignatureBuilder.plainText(for: sig), html: html,
                                                image: .init(mime: logo.mime, data: logo.data, width: 1, height: 1))
            #expect(parsed.image == logo)
            #expect(parsed.placement == placement)
            #expect(SignatureBuilder.html(for: parsed) == html)
        }
    }

    @Test func safePreview() {
        var image = logo
        image.alt = #"" onerror="alert(1)"#
        image.linkURL = "javascript:alert(1)"
        let sig = RichSignature(text: "<script>x</script> [bad](javascript:x) & cid:signature-image",
                                links: [.init(label: "<b>", url: "https://test/\"")], image: image)
        let preview = SignatureBuilder.previewHTML(for: sig)
        #expect(preview.contains("data:image/png;base64,/w=="))
        #expect(preview.contains("&lt;script&gt;x&lt;/script&gt;"))
        #expect(preview.contains("&amp; cid:signature-image"))
        #expect(!preview.contains("<script"))
        #expect(!preview.contains("href="))
        #expect(!preview.contains(#"" onerror="#))
        #expect(!SignatureBuilder.html(for: sig).contains("data:image"))
    }

    @Test func byteCapsAndImageOnly() {
        for value in ["🎉", "\"", "https://a ", "&"] {
            let sig = RichSignature(text: String(repeating: value, count: 5000), image: logo)
            #expect(SignatureBuilder.plainText(for: sig).utf8.count <= 4096)
            let html = SignatureBuilder.html(for: sig)
            #expect(html.utf8.count <= 32768)
            #expect(html.hasSuffix("</div>"))
        }
        #expect(SignatureBuilder.plainText(for: .init(image: logo)) == logo.alt)
        #expect(SignatureBuilder.html(for: .init()) == "")
        #expect(RichSignature(text: "  \n").isEmpty)
    }

    @Test func localMigrationDraftAndClear() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let account = AccountID("work")
        defaults.set("Old", forKey: Signature.key(account))
        #expect(Signature.legacy(for: account, defaults)?.text == "Old")
        let sig = RichSignature(text: "Name", links: [link], image: logo)
        Signature.store(sig, for: account, defaults)
        #expect(Signature.rich(for: account, defaults) == sig)
        #expect(Signature.legacy(for: account, defaults) == nil)
        let draft = Signature.starting("Hi", signature: Signature.text(for: account, defaults))
        #expect(draft == "Hi\n\n" + SignatureBuilder.plainText(for: sig))
        Signature.store(nil, for: account, defaults)
        #expect(Signature.text(for: account, defaults).isEmpty)
        #expect(Signature.rich(for: account, defaults) == nil)
    }

    @Test func demoIsPerAccount() async throws {
        let demo = DemoMailService()
        let a = AccountID("one")
        try await demo.saveSignature(.init(text: "Hi"), for: a)
        #expect(try await demo.signature(for: a)?.text == "Hi")
        #expect(try await demo.signature(for: AccountID("two")) == nil)
        try await demo.saveSignature(.init(), for: a)
        #expect(try await demo.signature(for: a) == nil)
    }

    @Test func oversizedPNGReencodesAsJPEG() throws {
        let context = try #require(CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8,
                                             bytesPerRow: 2048, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        arc4random_buf(bytes, 512 * 2048)
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        #expect(data.length > 256 * 1024)
        let result = try #require(SignatureImage.prepare(from: data as Data, maxDisplayWidth: 256))
        #expect(result.mime == "image/jpeg")
        #expect(result.data.count <= 256 * 1024)
    }

    @Test func retinaThumbnail() throws {
        let context = try #require(CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        let result = try #require(SignatureImage.prepare(from: data as Data, maxDisplayWidth: 160))
        #expect(result.width == 160 && result.height == 80)
        #expect(result.mime == "image/png")
        #expect(result.data.count <= 256 * 1024)
        let source = try #require(CGImageSourceCreateWithData(result.data as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 320 && decoded.height == 160)
        #expect(SignatureImage.prepare(from: Data([0])) == nil)
    }

    @MainActor @Test func composeEditableBodyKeepsPlainTextSignatureInSyncForCrypt() {
        let sig = RichSignature(
            text: "--\nAda Vale\nCo-Founder",
            links: [SignatureLink(label: "LinkedIn", url: "https://www.linkedin.com/in/adavale")]
        )
        let plain = SignatureBuilder.plainText(for: sig)
        let draft = Draft(id: DraftID("d1"), accountID: AccountID("work"), fromName: "Ada", fromAddress: "ada@example.com",
                          to: ["bob@example.com"], subject: "Hello", body: "Hi Bob,\n\n" + plain)
        let model = ComposeModel(draft: draft, service: DemoMailService(), parent: nil)
        model.richSignature = sig

        #expect(model.visualSignature == sig)
        #expect(model.editableBody == "Hi Bob,")

        model.editableBody = "Hi Bob, quick update."
        #expect(model.body == "Hi Bob, quick update.\n\n" + plain)
        #expect(model.body.hasSuffix(plain))

        model.removeSignatureForThisDraft()
        #expect(model.visualSignature == nil)
        #expect(model.body == "Hi Bob, quick update.")
    }
}
