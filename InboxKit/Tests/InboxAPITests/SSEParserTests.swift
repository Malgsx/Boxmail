import Foundation
import Testing
@testable import InboxAPI

@Suite struct SSEParserTests {
    @Test func fixtureStream() throws {
        var p = SSEParser()
        let events = p.feed(try Fixture.data("events.sse"))
        #expect(events.count == 10)
        let decoded = try events.map { try JSONDecoder().decode(ServiceEvent.self, from: Data($0)) }
        guard case .hello(let h) = decoded[0] else { Issue.record("hello"); return }
        #expect(h.protocol == 1 && h.server == nil)
        #expect(decoded[1] == .ready)
        guard case .notice(.changed(let changed)) = decoded[2] else { Issue.record("changed"); return }
        #expect(changed.revision == 31 && changed.directory && changed.list && !changed.reader)
        #expect(decoded[2].requiresRefresh)
        guard case .notice(.account(let account, let state, _)) = decoded[3] else { Issue.record("account"); return }
        #expect(account == "alpha" && state == .idle)
        #expect(decoded[4] == .refreshRequired(missed: 7))
        guard case .outgoing(let o) = decoded[5] else { Issue.record("outgoing"); return }
        #expect(o.id == 6 && o.state == "accepted")
        guard case .draft(let d) = decoded[6] else { Issue.record("draft"); return }
        #expect(d.server == .saved(revision: 2, atMs: 1795925765000))
        #expect(decoded[7] == .repair(.string("Repairing")))
        guard case .unknown(let type, _) = decoded[8] else { Issue.record("unknown"); return }
        #expect(type == "brand_new_frame")
        #expect(decoded[9] == .stopped)
    }

    @Test func byteAtATimeAndLineEndings() {
        let text = "data: one\r\n\r\ndata: two\rdata: lines\r\rdata:three\n\n: comment\n\nid: 4\nretry: 9\nevent: x\n\ndata: tail-without-blank"
        var whole = SSEParser()
        let all = whole.feed(Data(text))
        #expect(all == ["one", "two\nlines", "three"])
        var bytewise = SSEParser()
        var got: [String] = []
        for b in Data(text) { got += bytewise.feed(Data([b])) }
        #expect(got == all)
    }

    @Test func crLfSplitAcrossChunks() {
        var p = SSEParser()
        var got = p.feed(Data("data: a\r"))
        got += p.feed(Data("\n\r"))
        got += p.feed(Data("\ndata: b\n\n"))
        #expect(got == ["a", "b"])
    }

    @Test func emptyDataStillDispatches() {
        var p = SSEParser()
        #expect(p.feed(Data("data\n\ndata:\n\n")) == ["", ""])
    }
}
