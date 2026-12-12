import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

@Suite struct PeopleTests {
    @Test func peopleSendsCommandAndMapsHitsInEngineOrder() async throws {
        let mac = FakeMac { name, command, _ in
            if name == "People" {
                return .json("""
                {"answer":{"People":[
                    {"name":"Ana Duarte","address":"ana@x.example","written_to":true,"last_seen_ms":1796000000000,"written_recently":4},
                    {"name":"Malik Osei","address":"malik@example.com","written_to":false,"last_seen_ms":1795000000000,"written_recently":0}
                ]}}
                """)
            }
            return standard(name, command)
        }
        let live = service(mac)

        let hits = try await live.people(matching: "  mal ", account: nil, limit: 8)
        #expect(hits == [
            PersonSuggestion(name: "Ana Duarte", address: "ana@x.example"),
            PersonSuggestion(name: "Malik Osei", address: "malik@example.com"),
        ])

        let sent = try unwrap(mac.commands("People").last)
        #expect(sent["account"] == .null)
        #expect(sent["query"] == .string("mal"))
        #expect(sent["limit"] == .int(8))
    }

    @Test func peopleForwardsAccountAndClampsLimit() async throws {
        let mac = FakeMac { name, command, _ in
            if name == "People" {
                return .json(#"{"answer":{"People":[{"name":"","address":"team@work.example","written_to":true,"last_seen_ms":1,"written_recently":1}]}}"#)
            }
            return standard(name, command)
        }
        let live = service(mac)

        let hits = try await live.people(matching: "team", account: UIAccountID("work"), limit: 100)
        #expect(hits == [PersonSuggestion(name: "", address: "team@work.example")])

        let sent = try unwrap(mac.commands("People").last)
        #expect(sent["account"] == .string("work"))
        #expect(sent["query"] == .string("team"))
        #expect(sent["limit"] == .int(32))
    }

    @Test func peopleSkipsWhitespaceOnlyQuery() async throws {
        let mac = FakeMac { name, command, _ in standard(name, command) }
        let live = service(mac)

        let hits = try await live.people(matching: "   ", account: nil, limit: 5)
        #expect(hits.isEmpty)
        #expect(mac.commands("People").isEmpty)
    }
}