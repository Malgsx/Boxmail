import Foundation
import Testing
import InboxAPI
import InboxPush
import InboxUI
@testable import InboxLive

/// Following a conversation whose id no longer opens (its mail merged into another thread).

private func cid(_ account: String, _ id: String) -> InboxUI.ConversationID {
    LiveID.conversation(WireKey(account: WireAccountID(account), id: WireConversationID(id)))
}

private func arrival(_ seq: Int, account: String, conversation: String, message: String) -> String {
    #"{"seq":\#(seq),"key":{"account":"\#(account)","id":"\#(conversation)"},"message":"\#(message)","from":"Ana","subject":"Re: Plans","preview":"","arrived_ms":1,"date_ms":1}"#
}

@Test func theArrivalsSayWhereAMessageIsNow() async throws {
    let mac = FakeMac { name, command, _ in
        guard name == "NewMail" else { return standard(name, command) }
        if command["limit"] == .int(1) { return .json(#"{"answer":{"Arrivals":{"items":[],"last":40}}}"#) }
        let items = [arrival(38, account: "work", conversation: "t-solo", message: "m-9"),
                     arrival(40, account: "work", conversation: "t-real", message: "m-9")]
        return .json(#"{"answer":{"Arrivals":{"items":[\#(items.joined(separator: ","))],"last":40}}}"#)
    }
    let live = service(mac)
    let found = try await live.locate(message: InboxUI.MessageID("m-9"), account: InboxUI.AccountID("work"), notIn: cid("work", "t-solo"))
    #expect(found == cid("work", "t-real"))
    let asked = try unwrap(mac.commands("NewMail").last)
    #expect(asked["after"] == .int(0), "the newest arrivals weren't the ones read")
    #expect(mac.commands("Reader").isEmpty, "conversations were read when the arrivals said")
}

@Test func otherwiseTheNewestConversationsAreReadForIt() async throws {
    let mac = FakeMac { name, command, _ in
        if name == "NewMail" { return .json(#"{"answer":{"Arrivals":{"items":[],"last":0}}}"#) }
        return standard(name, command)
    }
    let live = service(mac)
    // The standard Mac's All mail lists work:t1 and home:t2; work:t1 has m1 and m2.
    let found = try await live.locate(message: InboxUI.MessageID("m2"), account: InboxUI.AccountID("work"), notIn: cid("work", "t9"))
    #expect(found == cid("work", "t1"))
    #expect(mac.commands("Reader").count == 1, "another account's conversation was read")
    let none = try await live.locate(message: InboxUI.MessageID("nowhere"), account: InboxUI.AccountID("work"), notIn: cid("work", "t9"))
    #expect(none == nil)
}

@Test func anAnswerForAnotherKeyIsThatConversation() async throws {
    let mac = FakeMac { name, command, _ in
        // Asked for t-solo, the Mac answers with where the mail is now.
        if name == "Reader" { return .json(J.reader("work", "t-real", messages: [J.message("m1")])) }
        return standard(name, command)
    }
    let live = service(mac)
    let c = try await live.conversation(cid("work", "t-solo"))
    #expect(c.id == cid("work", "t-real"))
    #expect(LiveMailService.current(asked: WireKey(account: WireAccountID("work"), id: WireConversationID("t-solo")),
                                    page: try readerPage("work", "t-real")).id == WireConversationID("t-real"))
}

@Test func aConversationThatDoesntOpenIsGoneNotSomeOtherError() async throws {
    let mac = FakeMac { name, command, _ in name == "Reader" ? .json(J.fault("Invalid")) : standard(name, command) }
    let live = service(mac)
    await #expect(throws: MailError.gone) { _ = try await live.conversation(cid("work", "t-solo")) }
}

@Test func aNotificationsMessageIsTheScreensMessage() {
    let target = PushPayload.Target(account: "work", conversation: "work:t:1", message: "work:m:7")
    #expect(PushLink.messageID(target) == InboxUI.MessageID("work:m:7"))
    #expect(PushLink.messageID(PushPayload.Target(account: "work", conversation: "work:t:1")) == nil)
    #expect(PushPayload.Target(userInfo: ["account": "work", "conversation": "c", "message": "m"])?.message == "m")
}

private func readerPage(_ account: String, _ id: String) throws -> ReaderPage {
    guard case .reader(let page) = try Fixture.answer(json: J.reader(account, id, messages: [J.message("m1")])) else {
        throw TestFailure(description: "reader")
    }
    return page
}
// MARK: The Mac's redirect (wire shape: \`key\` is where the mail is now, \`moved_from\` the old key)

private func movedReader(next: String?, messages: [String]) -> String {
    let n = next.map { "\"\($0)\"" } ?? "null"
    return """
    {"answer":{"Reader":{"failed":0,"ready":1,"key":{"account":"work","id":"t-real"},"moved_from":{"account":"work","id":"t-solo"},
     "title":"Plans","revision":12,"total":3,"messages":[\(messages.joined(separator: ","))],"next":\(n)}}}
    """
}

@Test func theRedirectIsDecoded() throws {
    guard case .reader(let page) = try Fixture.answer(json: movedReader(next: nil, messages: [J.message("m1")])) else {
        throw TestFailure(description: "reader")
    }
    #expect(page.key.id == WireConversationID("t-real"))
    #expect(page.movedFrom?.id == WireConversationID("t-solo"))
    let plain = try readerPage("work", "t1")
    #expect(plain.movedFrom == nil)
    let withBodies = """
    {"answer":{"ReaderWithBodies":{"page":{"failed":0,"ready":1,"key":{"account":"work","id":"t-real"},"moved_from":{"account":"work","id":"t-solo"},
      "title":"Plans","revision":12,"total":1,"messages":[\(J.message("m1"))],"next":null},"bodies":[]}}}
    """
    guard case .readerWithBodies(let both) = try Fixture.answer(json: withBodies) else { throw TestFailure(description: "readerWithBodies") }
    #expect(both.page.key.id == WireConversationID("t-real") && both.page.movedFrom?.id == WireConversationID("t-solo"))
}

@Test func aRedirectedConversationIsReadAndActedOnByItsCurrentKey() async throws {
    let mac = FakeMac { name, command, _ in
        switch name {
        case "View": return .json(J.view(rows: [J.summary("work", "t-solo")]))
        case "Reader":
            // The first page answers for the old key; the rest is asked for by the current one.
            if command["after"] == nil || command["after"] == .null {
                return .json(movedReader(next: "c2", messages: [J.message("m1"), J.message("m2")]))
            }
            return .json(J.reader("work", "t-real", messages: [J.message("m3")]))
        case "SubmitMail": return .json(#"{"answer":{"Action":3}}"#)
        default: return standard(name, command)
        }
    }
    let live = service(mac)
    _ = try await live.listPage(place: .inbox(InboxUI.AccountID("work")), tab: .important, after: nil, limit: 20)
    let c = try await live.conversation(cid("work", "t-solo"))
    #expect(c.id == cid("work", "t-real"))
    #expect(c.messages.count == 3)
    let readers = mac.commands("Reader")
    #expect(readers.count == 2)
    #expect(readers.last?["key"]?["id"] == .string("t-real"), "the rest of the conversation was asked for by the old key")
    _ = try await live.archive(c.id)
    let submit = try unwrap(mac.commands("SubmitMail").last)
    #expect(submit["key"] == .object(["account": .string("work"), "id": .string("t-real")]),
            "acted with the old key (list keys and actions don't follow moves)")
    #expect(submit["scope"] == .string("work:inbox"), "where it was listed didn't carry over to the current key")
}