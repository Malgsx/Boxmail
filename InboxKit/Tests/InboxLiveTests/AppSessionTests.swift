import Foundation
import Testing
import InboxAPI
import InboxAuth
import InboxUI
@testable import InboxLive

@MainActor
// The Ask history in memory: tests never touch the real file in Application Support.
private func makeSession(stores: AuthStores = .inMemory(), auth: FakeAuthHTTP = FakeAuthHTTP(),
                         mac: FakeMac = FakeMac { name, command, _ in standard(name, command) },
                         askHistory: AskHistoryStore = .inMemory(),
                         drawerOrder: DrawerOrder = testDrawerOrder()) -> AppSession {
    AppSession(stores: stores, deviceName: "Test iPhone", authHTTP: auth, transport: { _ in mac },
               options: .init(coalesce: .zero, reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5)),
               askHistory: askHistory, drawerOrder: drawerOrder)
}

/// The drawer's order in its own defaults: tests never touch the runner's own.
@MainActor
private func testDrawerOrder() -> DrawerOrder {
    let name = "drawer-order-\(UUID().uuidString.lowercased())"
    UserDefaults().removePersistentDomain(forName: name)
    return DrawerOrder(defaults: UserDefaults(suiteName: name)!)
}

@MainActor
@Test func withNothingSavedItShowsConnect() async {
    let session = makeSession()
    #expect(session.phase == .starting)
    await session.restore()
    #expect(session.phase == .connect)
    #expect(session.service is UnpairedMailService)
    #expect(await session.service.connection().status == .notPaired)
}

@MainActor
@Test func pairingOpensTheMailAndALaterLaunchRestoresIt() async throws {
    let stores = AuthStores.inMemory()
    let auth = FakeAuthHTTP()
    let session = makeSession(stores: stores, auth: auth)
    await session.restore()
    let before = session.generation
    #expect(await session.pair(link: "not a link") == "That isn't a pairing link from Inbox on your Mac.")
    #expect(session.phase == .connect)
    let problem = await session.pair(link: loopbackLink)
    #expect(problem == nil)
    #expect(session.phase == .mail)
    #expect(session.generation > before)
    #expect(session.service is LiveMailService)
    #expect(session.macAddress == URL(string: "http://127.0.0.1:49790"))
    #expect(await eventuallyOnMain { session.macName == "Studio Mac" })
    #expect(session.hasSavedSession)
    #expect(await Array(auth.paths.prefix(4)) == ["POST /auth/connect/…", "GET /api/info", "GET /api/mesh", "POST /api/devices/key"])
    // Then only the roster, read from the Mac now in use.
    #expect(await auth.paths.dropFirst(4).allSatisfy { $0 == "GET /api/mesh" })

    // The next launch finds the pairing.
    let relaunch = makeSession(stores: stores, auth: auth)
    await relaunch.restore()
    #expect(relaunch.phase == .mail)
    #expect(relaunch.service is LiveMailService)
    let dir = try await relaunch.service.directory()
    #expect(dir.accounts.count == 2)
}

@MainActor
@Test func signOutRevokesAndReturnsToConnect() async throws {
    let stores = AuthStores.inMemory()
    let auth = FakeAuthHTTP()
    let session = makeSession(stores: stores, auth: auth)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    let said = await session.signOut()
    #expect(said == nil)
    #expect(session.phase == .connect)
    #expect(session.macName == nil && session.macAddress == nil)
    #expect(!session.hasSavedSession)
    #expect(await auth.paths.last?.hasPrefix("DELETE /api/devices/") == true)

    // A Mac that can't confirm: signed out here all the same, and it says so.
    await auth.setRevokeStatus(503)
    #expect(await session.pair(link: loopbackLink) == nil)
    let unconfirmed = await session.signOut()
    #expect(unconfirmed?.contains("couldn't confirm") == true)
    #expect(session.phase == .connect && !session.hasSavedSession)
}

@MainActor
@Test func forgettingTheMacAsksNoMac() async throws {
    let stores = AuthStores.inMemory()
    let auth = FakeAuthHTTP()
    let session = makeSession(stores: stores, auth: auth)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    let asked = await auth.paths.count
    await session.forgetThisMac()
    #expect(session.phase == .connect)
    #expect(!session.hasSavedSession)
    #expect(try stores.keys.publicKey() == nil)
    // Nothing but the roster read that began as the mail opened.
    #expect(await auth.paths.dropFirst(asked).allSatisfy { $0 == "GET /api/mesh" })
    // And it pairs again from scratch.
    #expect(await session.pair(link: loopbackLink) == nil)
    #expect(session.phase == .mail)
}

@MainActor
@Test func theMacTurningThisIPhoneAwayReturnsToConnect() async throws {
    let mac = FakeMac { _, _, _ in .status(401) }
    mac.streamStatus = { _, _ in 401 }
    let auth = FakeAuthHTTP()
    let session = makeSession(auth: auth, mac: mac)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    let generation = session.generation
    // The key session the 401 asks for is refused too (the stub has no challenge route).
    _ = try? await session.service.directory()
    #expect(await eventuallyOnMain { session.phase == .connect })
    #expect(session.notice == LiveMap.pairAgain)
    #expect(session.generation > generation)
    #expect(session.service is UnpairedMailService)
    // Pairing again works without forgetting by hand.
    mac.answer { name, command, _ in standard(name, command) }
    mac.streamStatus = { _, _ in 200 }
    #expect(await session.pair(link: loopbackLink) == nil)
    #expect(session.phase == .mail)
    #expect(session.notice == nil)
}

@MainActor
@Test func theDemoNeedsNoMac() async {
    let session = makeSession()
    session.showDemo(.standard)
    #expect(session.phase == .demo)
    #expect(session.service is DemoMailService)
    #expect(await session.pair(link: loopbackLink) == "This build is showing the demo mail.")
}

@MainActor
@Test func signingOutOrForgettingTheMacClearsTheAskHistory() async throws {
    let history = AskHistoryStore.inMemory()
    let kept = AskExchange(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000c1")!, request: "move them", asked: Date(),
                           outcome: .answered("Moved."), finished: Date())
    let session = makeSession(askHistory: history)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    #expect(session.askHistory === history && session.asker is AskClient)
    history.save([kept])
    _ = await session.signOut()
    #expect(history.load().isEmpty)

    #expect(await session.pair(link: loopbackLink) == nil)
    history.save([kept])
    await session.forgetThisMac()
    #expect(history.load().isEmpty)
}

@MainActor
@Test func theDemoStartsWithNoAskHistory() async {
    let history = AskHistoryStore.inMemory()
    history.save([AskExchange(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000c2")!, request: "kept", asked: Date())])
    let session = makeSession(askHistory: history)
    session.showDemo(.ask)
    #expect(session.askHistory !== history && session.askHistory.load().isEmpty)
    #expect(session.asker is DemoAsker)
}

@MainActor
@Test func signingOutOrForgettingTheMacResetsTheDrawerOrder() async throws {
    let order = testDrawerOrder()
    let session = makeSession(drawerOrder: order)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    order.move("work", to: "home", in: .accounts, current: ["home", "work"])
    #expect(order.saved(.accounts) == ["work", "home"])
    _ = await session.signOut()
    #expect(order.saved(.accounts).isEmpty)
    #expect(await session.pair(link: loopbackLink) == nil)
    order.move("work", to: "home", in: .accounts, current: ["home", "work"])
    await session.forgetThisMac()
    #expect(order.saved(.accounts).isEmpty)
}

// MARK: Leaving and being turned away

@MainActor
@Test func forgettingTheMacTakesThePushRegistrationAwayFirst() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let stores = AuthStores.inMemory()
    let session = makeSession(stores: stores, mac: mac)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    await session.forgetThisMac()
    #expect(mac.other.contains { $0.hasPrefix("DELETE ") }, "the Mac goes on notifying a phone that forgot it")
    #expect(!session.hasSavedSession)
}

@MainActor
@Test func aMacThatDoesntAnswerHoldsForgettingAMomentAtMost() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let session = makeSession(mac: mac)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    mac.otherDelay = .seconds(30)
    session.unregisterTimeout = .milliseconds(150)
    let clock = ContinuousClock()
    let start = clock.now
    await session.forgetThisMac()
    #expect(clock.now - start < .seconds(2))
    #expect(mac.other.contains { $0.hasPrefix("DELETE ") })
    #expect(session.phase == .connect && !session.hasSavedSession)
}

@MainActor
@Test func aRefusalThatIsntFinalKeepsThePairing() async throws {
    // The key renews, but the Mac still answers 401: this iPhone goes to Connect, its pairing kept
    // (the next launch carries on without a new scan).
    let mac = FakeMac { _, _, _ in .status(401) }
    mac.streamStatus = { _, _ in 401 }
    let stores = AuthStores.inMemory()
    let auth = FakeAuthHTTP()
    await auth.setChallengeWorks(true)
    let session = makeSession(stores: stores, auth: auth, mac: mac)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    _ = try? await session.service.directory()
    #expect(await eventuallyOnMain { session.phase == .connect })
    #expect(session.hasSavedSession, "a 401 that may pass wiped the pairing")
    #expect(try stores.keys.publicKey() != nil)
    mac.answer { name, command, _ in standard(name, command) }
    mac.streamStatus = { _, _ in 200 }
    let relaunch = makeSession(stores: stores, auth: auth, mac: mac)
    await relaunch.restore()
    #expect(relaunch.phase == .mail)
}

@MainActor
@Test func aMacThatNoLongerKnowsThisIPhoneWipesItAndTheNextLaunchShowsConnect() async throws {
    let mac = FakeMac { _, _, _ in .status(401) }
    mac.streamStatus = { _, _ in 401 }
    let stores = AuthStores.inMemory()
    let auth = FakeAuthHTTP()   // the challenge answers 401: this device is unknown there
    let session = makeSession(stores: stores, auth: auth, mac: mac)
    await session.restore()
    #expect(await session.pair(link: loopbackLink) == nil)
    _ = try? await session.service.directory()
    #expect(await eventuallyOnMain { session.phase == .connect })
    #expect(session.notice == LiveMap.pairAgain)
    #expect(!session.hasSavedSession)
    let relaunch = makeSession(stores: stores, auth: auth, mac: mac)
    await relaunch.restore()
    #expect(relaunch.phase == .connect)
}
