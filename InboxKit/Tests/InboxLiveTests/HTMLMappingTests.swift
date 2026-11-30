import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

private let t1 = LiveID.conversation(WireKey(account: "work", id: "t1"))

/// The service's ReaderWithBodies answer as it comes for designed mail: the reader's text is
/// the HTML source (what showed as code), and 'bodies' carries the HTML.
enum HTMLFixture {
    static let source = ##"<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\"><html><head><title>Apple Developer</title><!--[if gte mso 9]><xml><o:OfficeDocumentSettings><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml><![endif]--><style>body{margin:0}</style></head><body style=\"-ms-text-size-adjust:100%; -webkit-text-size-adjust:100%; margin:0; padding:0;\"><div style=\"display:none\">Renew now&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;</div><table width=\"100%\" bgcolor=\"#f5f5f7\"><tr><td><table width=\"600\"><tr><td><img src=\"https://www.apple.example/logo.png\" width=\"40\" height=\"48\" alt=\"Apple\"></td></tr><tr><td><h1>Your membership renews soon</h1></td></tr><tr><td>Hi Jordan,<br><br>Your Apple Developer Program membership renews on 12&nbsp;December.</td></tr><tr><td><a href=\"https://developer.apple.example/account\">Manage your account</a></td></tr><tr><td>&copy; 2026 Apple &amp; friends</td></tr></table></td></tr></table><img src=\"https://t.apple.example/o.gif\" width=\"1\" height=\"1\"></body></html>"##

    static func message(_ id: String, text: String?, preview: String, mime: String = "multipart/alternative") -> String {
        let body = text.map { "\"\($0)\"" } ?? "null"
        return """
        {"authenticated_domain":"apple.example","content":"Loaded","from_me":false,"from_raw":"Apple Developer","markup":[],"text":"Here","text_cut":null,
         "header":{"automated":"bulk","images_allowed":false,"unsubscribe":null,"problem":null,"arrived_at":null,"starred":false,
          "size_estimate":48000,"unread":true,"parts":[],"mailboxes":[],"id":"\(id)","date":1796000000000,
          "from":{"name":"Apple Developer","address":"developer@email.apple.example"},"to":[{"name":"Work Person","address":"work@mail.example"}],"cc":[],
          "preview":"\(preview)","quoted":null,"invite":null,"attachments":[],"mime":"\(mime)","fetchable":true,"text":\(body),"clipped":false}}
        """
    }

    /// The source as it reads once the JSON is decoded.
    static var decoded: String { source.replacingOccurrences(of: "\\\"", with: "\"") }

    static let markupPreview = #"96 <body style=\"-ms-text-size-adjust:100%; -webkit-text-size-adjust:100%; margin:0; padding:0;"#

    static func readerWithBodies(messages: [String], bodies: [(String, String?)]) -> String {
        let pairs = bodies.map { id, html in
            html.map { #"["\#(id)",{"html":"\#($0)","inline_images":[],"legacy_metadata":false}]"# } ?? #"["\#(id)",null]"#
        }.joined(separator: ",")
        return """
        {"answer":{"ReaderWithBodies":{"page":{"failed":0,"ready":1,"key":{"account":"work","id":"t1"},"title":"Your membership",
          "revision":11,"total":\(messages.count),"messages":[\(messages.joined(separator: ","))],"next":null},
          "bodies":[\(pairs)]}}}
        """
    }

    static func reader(messages: [String]) -> String {
        """
        {"answer":{"Reader":{"failed":0,"ready":1,"key":{"account":"work","id":"t1"},"title":"Your membership",
         "revision":11,"total":\(messages.count),"messages":[\(messages.joined(separator: ","))],"next":null}}}
        """
    }
}

@Test func htmlMessageMapsToRenderedHTMLAndReadableText() throws {
    let m = HTMLFixture.message("m1", text: HTMLFixture.source, preview: HTMLFixture.markupPreview)
    guard case .readerWithBodies(let r) = try Fixture.answer(json: HTMLFixture.readerWithBodies(messages: [m], bodies: [("m1", HTMLFixture.source)])) else {
        throw TestFailure(description: "reader")
    }
    let bodies = Dictionary(uniqueKeysWithValues: r.bodies.compactMap { b in b.html.map { (b.message, $0) } })
    let c = LiveMap.conversation(r.page, messages: r.page.messages, account: nil, failures: [:], offline: false, bodies: bodies)
    let msg = c.messages[0]
    #expect(msg.html?.source.hasPrefix("<!DOCTYPE HTML PUBLIC") == true)
    #expect(msg.html?.imagesAllowed == false)
    guard case .text(let text) = msg.body else { throw TestFailure(description: "text") }
    #expect(text == "Your membership renews soon\n\nHi Jordan,\n\nYour Apple Developer Program membership renews on 12 December.\nManage your account\n© 2026 Apple & friends")
    #expect(!text.contains("<") && !msg.preview.contains("<"))
    #expect(msg.preview.hasPrefix("Your membership renews soon Hi Jordan,"))
}

/// Without the HTML beside it, markup in the reader's text still becomes its words.
@Test func markupTextWithoutHTMLStillReads() throws {
    guard case .reader(let page) = try Fixture.answer(json: HTMLFixture.reader(messages: [
        HTMLFixture.message("m1", text: HTMLFixture.source, preview: HTMLFixture.markupPreview),
    ])) else { throw TestFailure(description: "reader") }
    let c = LiveMap.conversation(page, messages: page.messages, account: nil, failures: [:], offline: false)
    guard case .text(let text) = c.messages[0].body else { throw TestFailure(description: "text") }
    #expect(text.hasPrefix("Your membership renews soon"))
    #expect(!text.contains("<") && !text.contains("96"))
    #expect(c.messages[0].html == nil)
}

/// A good plain-text part beside the HTML is the plain text as the sender wrote it.
@Test func aRealTextPartIsKept() throws {
    let m = HTMLFixture.message("m1", text: "Hi Jordan,\\r\\n\\r\\nYour membership renews soon.\\r\\n", preview: "Hi Jordan, Your membership renews soon.")
    guard case .readerWithBodies(let r) = try Fixture.answer(json: HTMLFixture.readerWithBodies(messages: [m], bodies: [("m1", "<p>Designed</p>")])) else {
        throw TestFailure(description: "reader")
    }
    let bodies = Dictionary(uniqueKeysWithValues: r.bodies.compactMap { b in b.html.map { (b.message, $0) } })
    let c = LiveMap.conversation(r.page, messages: r.page.messages, account: nil, failures: [:], offline: false, bodies: bodies)
    #expect(c.messages[0].body == .text("Hi Jordan,\n\nYour membership renews soon."))
    #expect(c.messages[0].html?.source == "<p>Designed</p>")
}

@Test func listRowsNeverShowMarkup() throws {
    let rows = [
        J.summary("work", "t1").replacingOccurrences(of: "Preview of t1", with: HTMLFixture.markupPreview),
        J.summary("work", "t2").replacingOccurrences(of: "Preview of t2", with: #"Sale ends ‌͏‌͏ tonight ━━━━━━━━ <b>now</b> <span>50%</span>"#),
        J.summary("work", "t3").replacingOccurrences(of: "Preview of t3", with: "Lunch at 1? Bring the <draft> notes"),
    ]
    guard case .view(let page) = try Fixture.answer(json: J.view(rows: rows)) else { throw TestFailure(description: "view") }
    let mapped = page.conversations.map { LiveMap.row($0, account: nil) }
    #expect(mapped.map(\.preview) == ["", "Sale ends tonight now 50%", "Lunch at 1? Bring the <draft> notes"])
}

/// Opening a conversation asks for its messages' HTML once (ReaderWithBodies naming them), keeps
/// it, and shows it; a refusal leaves the text.
@Test func conversationFetchesHTMLOnceAndKeepsIt() async throws {
    let m1 = HTMLFixture.message("m1", text: HTMLFixture.source, preview: HTMLFixture.markupPreview)
    let m2 = HTMLFixture.message("m2", text: "Plain reply.", preview: "Plain reply.", mime: "text/plain")
    let mac = FakeMac { name, command, _ in
        switch name {
        case "Reader": return .json(HTMLFixture.reader(messages: [m1, m2]))
        case "ReaderWithBodies": return .json(HTMLFixture.readerWithBodies(messages: [m1, m2], bodies: [("m1", HTMLFixture.source)]))
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    let c = try await live.conversation(t1)
    #expect(c.messages[0].html != nil)
    #expect(c.messages[1].html == nil)
    #expect(c.messages[1].body == .text("Plain reply."))
    let asked = mac.commands("ReaderWithBodies")
    #expect(asked.count == 1)
    // Only the message that may have HTML is named; the plain one isn't.
    #expect(asked.first?["bodies"] == .array([.string("m1")]))
    _ = try await live.conversation(t1)
    #expect(mac.commands("ReaderWithBodies").count == 1)
    #expect(try await live.conversation(t1).messages[0].html?.source == HTMLFixture.decoded)
}

@Test func aRefusedHTMLReadLeavesTheText() async throws {
    let m1 = HTMLFixture.message("m1", text: HTMLFixture.source, preview: HTMLFixture.markupPreview)
    let mac = FakeMac { name, command, _ in
        name == "Reader" ? .json(HTMLFixture.reader(messages: [m1])) : standard(name, command)
    }
    let live = service(mac)
    let c = try await live.conversation(t1)
    #expect(c.messages[0].html == nil)
    guard case .text(let text) = c.messages[0].body else { throw TestFailure(description: "text") }
    #expect(text.hasPrefix("Your membership renews soon"))
}
