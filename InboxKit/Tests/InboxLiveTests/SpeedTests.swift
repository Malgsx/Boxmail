import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

/// What the phone waits on between the Mac's change notice and the screen.

@Test func changesArePassedOnAlmostAtOnce() {
    #expect(LiveMailService.Options().coalesce == .milliseconds(20))
    #expect(ReconnectPolicy().initialDelay <= 0.1)
}

/// Back in the foreground: the screens hear to read everything again before \`NewMail\` answers.
@Test func comingBackReadsWhatsOnScreenAtOnce() async throws {
    let mac = FakeMac { name, command, _ in
        if name == "NewMail" {
            Thread.sleep(forTimeInterval: 0.6)
            return .json(#"{"answer":{"Arrivals":{"items":[],"last":5}}}"#)
        }
        return standard(name, command)
    }
    let live = service(mac)
    _ = try await live.directory()
    let log = ChangeLog()
    await log.follow(live)
    #expect(await eventually { await live.streamState == .up })
    await log.clear()
    let clock = ContinuousClock()
    let start = clock.now
    let back = Task { await live.catchUp() }
    #expect(await eventually(60) { await log.contains(.list) }, "the list wasn't read again until NewMail answered")
    #expect(clock.now - start < .milliseconds(400))
    _ = await back.value
    await log.stop()
}

/// After a refresh (a reconnect, the foreground), the list's read doesn't wait for the
/// directory's: the one known serves its query.
@Test func aRefreshDoesntMakeTheListWaitForTheDirectory() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    _ = try await live.listPage(place: .allInboxes, tab: .important, after: nil, limit: 25)
    _ = await live.catchUp()
    let directoriesBefore = mac.commands("Directory").count
    _ = try await live.listPage(place: .allInboxes, tab: .important, after: nil, limit: 25)
    #expect(mac.commands("Directory").count == directoriesBefore, "the list read the directory first")
}

/// A conversation read again while open (a message came in) shows at once; HTML it hasn't had
/// follows with another \`.conversation\`. Opening it the first time still waits, so it doesn't
/// switch from text to formatted in front of the person.
@Test func aReloadDoesntWaitForTheNewMessagesHTML() async throws {
    final class Box: @unchecked Sendable { var newMessage = false }
    let box = Box()
    let mac = FakeMac { name, command, _ in
        switch name {
        case "ReaderWithBodies":
            Thread.sleep(forTimeInterval: 0.5)
            return .json(J.fault("Invalid"))
        case "Reader":
            let messages = [J.message("m1")] + (box.newMessage ? [J.message("m3", from: "Ana Duarte", text: "Here now.")] : [])
            return .json(J.reader("work", "t1", messages: messages))
        default:
            return standard(name, command)
        }
    }
    let live = service(mac)
    let t1 = LiveID.conversation(WireKey(account: WireAccountID("work"), id: WireConversationID("t1")))
    let clock = ContinuousClock()
    var start = clock.now
    _ = try await live.conversation(t1)
    #expect(clock.now - start >= .milliseconds(450), "opening didn't ask for HTML")
    box.newMessage = true
    let log = ChangeLog()
    await log.follow(live)
    start = clock.now
    let again = try await live.conversation(t1)
    #expect(clock.now - start < .milliseconds(300), "the reload waited for the new message's HTML")
    #expect(again.messages.map { $0.id.rawValue } == ["m1", "m3"])
    await log.stop()
}