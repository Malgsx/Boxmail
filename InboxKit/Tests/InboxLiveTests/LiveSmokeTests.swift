import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// A run of `LiveMailService` against a real Inbox service (a TEST profile), skipped unless
/// the environment names one:
///
///     INBOX_LIVE_URL=http://127.0.0.1:49790 INBOX_LIVE_TOKEN=<bearer> swift test --filter liveSmoke
///
/// or, on the service's own computer, `INBOX_LIVE_SERVICE_JSON=<profile>/service.json` instead of a
/// token: the test (never the app) reads the profile's local secret from it. The mailbox is left
/// as it was: the one conversation archived is put back with Undo.
enum LiveEnv {
    static var url: URL? { ProcessInfo.processInfo.environment["INBOX_LIVE_URL"].flatMap(URL.init(string:)) }

    static var token: String? {
        let env = ProcessInfo.processInfo.environment
        if let t = env["INBOX_LIVE_TOKEN"], !t.isEmpty { return t }
        guard let path = env["INBOX_LIVE_SERVICE_JSON"], let data = FileManager.default.contents(atPath: path),
              let json = try? JSONValue.parse(data) else { return nil }
        return json["secret"]?.stringValue
    }

    static var configured: Bool { url != nil && token != nil }
}

private func log(_ line: String) { print("LIVE \(line)") }

@Test(.enabled(if: LiveEnv.configured), .timeLimit(.minutes(2)))
func liveSmoke() async throws {
    let url = try unwrap(LiveEnv.url)
    let live = LiveMailService(baseURL: url, auth: StaticTokenAuth(try unwrap(LiveEnv.token)),
                               transport: URLSessionTransport(session: LiveTransport.urlSession(for: nil)))
    let changes = ChangeLog()
    await changes.follow(live)

    // The directory and the Mac.
    let dir = try await live.directory()
    log("accounts: \(dir.accounts.map { "\($0.name) [\($0.letter)\($0.readOnly ? ", read-only" : "")]" }.joined(separator: ", "))")
    log("places: \(dir.places.map { "\($0.name)\($0.count.map { " \($0)" } ?? "")" }.joined(separator: ", "))")
    #expect(!dir.accounts.isEmpty)
    #expect(dir.places.first?.place == .allInboxes)
    #expect(await eventually(1_000) { await live.streamState == .up })
    let connection = await live.connection()
    log("mac: \(connection.macName ?? "nil"), status: \(connection.status)")
    #expect(connection.macName != nil)
    switch connection.status {
    case .upToDate, .syncing, .offline: break
    default: Issue.record("unexpected connection \(connection.status)")
    }

    // The unified inbox, both splits.
    let important = try await live.listPage(place: .allInboxes, tab: .important, after: nil, limit: 25)
    log("All inboxes › Important: \(important.rows.count) rows, tabs \(important.tabs.map { "\($0.title) \($0.unread)/\($0.total)" })")
    #expect(important.tabs.map(\.tab).starts(with: [.important, .other]))
    let other = try await live.listPage(place: .allInboxes, tab: .other, after: nil, limit: 25)
    log("All inboxes › Other: \(other.rows.count) rows, next page: \(other.next != nil)")
    let all = important.rows + other.rows
    #expect(!all.isEmpty)
    #expect(all.allSatisfy { LiveID.key($0.id) != nil && !$0.subject.isEmpty && $0.messageCount >= 1 })
    let sections = ListRules.sections(important.rows, clock: .current)
    log("day sections: \(sections.map { "\($0.title) (\($0.rows.count))" }.joined(separator: ", "))")
    if let cursor = other.next {
        let more = try await live.listPage(place: .allInboxes, tab: .other, after: cursor, limit: 25)
        log("Other, page 2: \(more.rows.count) rows")
    }

    // One conversation of our own: the oldest writable row on Other's first page (the end of
    // the list, away from what a person or another test is likely to be reading).
    let row = try unwrap(other.rows.last { !$0.readOnly } ?? important.rows.last { !$0.readOnly }, "a writable row")
    log("picked: \(row.subject) (\(row.senders), \(row.messageCount) messages, unread \(row.unread))")
    let conversation = try await live.conversation(row.id)
    #expect(conversation.id == row.id)
    #expect(!conversation.messages.isEmpty)
    #expect(conversation.subject == row.subject)
    log("opened: \(conversation.messages.count) messages; bodies \(conversation.messages.map { describe($0.body) })")
    // Text not here yet is fetched ahead and announced.
    if conversation.messages.contains(where: { if case .loading = $0.body { true } else { false } }) {
        let came = await eventually(1_000) { await changes.contains(.conversation(row.id)) }
        let again = try await live.conversation(row.id)
        log("after fetching ahead (announced: \(came)): \(again.messages.map { describe($0.body) })")
    }

    // Archive and undo, each checked through the list.
    let token = try await live.archive(row.id)
    log("archived: token \(token.rawValue)")
    #expect(LiveID.operation(token) != nil || LiveID.localOperation(token) != nil)
    let gone = await eventually(400) {
        let page = try? await live.listPage(place: .allInboxes, tab: .other, after: nil, limit: 100)
        return page.map { !$0.rows.contains { $0.id == row.id } } ?? false
    }
    #expect(gone)
    log("archived: gone from Other \(gone)")
    try await live.undo(token)
    let back = await eventually(400) {
        let page = try? await live.listPage(place: .allInboxes, tab: .other, after: nil, limit: 100)
        return page.map { $0.rows.contains { $0.id == row.id } } ?? false
    }
    #expect(back)
    log("undo: back in Other \(back)")
    if let page = try? await live.listPage(place: .allInboxes, tab: .other, after: nil, limit: 100),
       let restored = page.rows.first(where: { $0.id == row.id }) {
        #expect(restored.unread == row.unread)
        log("restored row unread \(restored.unread) (was \(row.unread))")
    }

    // Search finds it by its subject.
    let found = try await live.search(row.subject, limit: 20)
    log("search “\(row.subject)”: \(found.count) rows, includes it \(found.contains { $0.id == row.id })")
    let changesSeen = await changes.changes
    log("changes heard: \(Set(changesSeen.map { "\($0)".prefix(24) }).sorted())")
    await changes.stop()
    await live.close()
}

private func describe(_ body: InboxUI.MessageBody) -> String {
    switch body {
    case .text(let t): "text(\(t.count))"
    case .loading: "loading"
    case .failed(let why): "failed(\(why))"
    }
}
