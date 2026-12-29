import Foundation
import Testing
import InboxAPI

@Suite struct SignatureWireTests {
    private func check(_ command: Command, _ json: String) throws {
        let actual = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? NSDictionary
        let expected = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary
        #expect(actual == expected)
    }

    @Test func readAndClear() throws {
        try check(.getSignature(account: "work"), #"{"GetSignature":{"account":"work"}}"#)
        try check(.setSignature(account: "work", text: "", html: "", image: nil),
                  #"{"SetSignature":{"account":"work","text":"","html":"","image":null}}"#)
        let answer = try JSONDecoder().decode(Answer.self, from: Data(#"{"Signature":null}"#.utf8))
        #expect(answer == .signature(nil))
    }

    @Test func withoutImage() throws {
        let json = #"{"Signature":{"text":"Hi","html":"<b>Hi</b>","image":null}}"#
        let answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
        #expect(answer == .signature(SignatureWire(text: "Hi", html: "<b>Hi</b>")))
    }

    @Test func imageRoundTrip() throws {
        let json = #"{"Signature":{"text":"Hi","html":"<div>Hi</div>","image":{"mime":"image/gif","data":"/w==","size":1}}}"#
        let answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
        let image = SignatureImageWire(mime: "image/gif", data: "/w==", size: 1)
        #expect(answer == .signature(SignatureWire(text: "Hi", html: "<div>Hi</div>", image: image)))
        try check(.setSignature(account: "a", text: "Hi", html: "<div>Hi</div>", image: image),
                  #"{"SetSignature":{"account":"a","text":"Hi","html":"<div>Hi</div>","image":{"mime":"image/gif","data":"/w=="}}}"#)
    }
}
