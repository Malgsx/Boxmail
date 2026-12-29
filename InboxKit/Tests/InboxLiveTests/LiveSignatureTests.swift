import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

@Suite struct LiveSignatureTests {
    @Test func cacheFollowsOnlyConfirmedWrites() async throws {
        let id = UIAccountID(UUID().uuidString)
        defer { Signature.store(nil, for: id) }
        let mac = FakeMac { _, _, _ in .json(J.answer("Configured")) }
        let live = service(mac)
        let logo = SignatureImage(mime: "image/gif", data: Data([255]), width: 40, height: 20)
        let sig = RichSignature(text: "Test", links: [.init(label: "Web", url: "https://example.test")], image: logo)
        try await live.saveSignature(sig, for: id)
        let cmd = try #require(mac.commands("SetSignature").first)
        #expect(cmd["account"] == .string(id.rawValue))
        #expect(cmd["image"]?["data"] == .string("/w=="))
        #expect(cmd["text"] == .string(Signature.text(for: id)))
        #expect(cmd["html"] == .string(SignatureBuilder.html(for: sig)))
        #expect(Signature.rich(for: id) == sig)
        mac.answer { _, _, _ in .json(J.answer("NoChange")) }
        await #expect(throws: MailError.self) { try await live.saveSignature(nil, for: id) }
        #expect(Signature.rich(for: id) == sig)
        mac.answer { _, _, _ in .json(J.answer("Configured")) }
        try await live.saveSignature(.init(), for: id)
        #expect(Signature.rich(for: id) == nil)
        #expect(mac.commands("SetSignature").last?["image"] == .null)
    }

    @Test func serverReadAndRemoval() async throws {
        let id = UIAccountID(UUID().uuidString)
        defer { Signature.store(nil, for: id) }
        let mac = FakeMac { _, _, _ in
            .json(#"{"answer":{"Signature":{"text":"Hello","html":"<div>Hello</div>","image":null}}}"#)
        }
        let live = service(mac)
        #expect(try await live.signature(for: id)?.text == "Hello")
        #expect(Signature.text(for: id) == "Hello")
        mac.answer { _, _, _ in .json(#"{"answer":{"Signature":null}}"#) }
        #expect(try await live.signature(for: id) == nil)
        #expect(Signature.text(for: id).isEmpty)
        #expect(mac.commands("SetSignature").isEmpty)
    }
}
