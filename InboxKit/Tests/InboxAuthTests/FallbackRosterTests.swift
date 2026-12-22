import CryptoKit
import Foundation
import Testing
@testable import InboxAuth

// The person's fallback pick in the roster: which Mac to go to first when the preferred one stops
// answering. Three Macs: a Mac mini that leads, a Mac Studio and a MacBook Air that follow in step.

private struct FallbackFailure: Error, CustomStringConvertible { let description: String }

private func must<T>(_ value: T?, line: UInt = #line) throws -> T {
    guard let value else { throw FallbackFailure(description: "missing value at line \(line)") }
    return value
}

private struct Key {
    let text: String
    let id: String
    init() {
        let point = P256.Signing.PrivateKey().publicKey.x963Representation
        text = Base64URL.encode(point)
        id = "s_" + (try! DeviceIdentity.id(for: point))
    }
}

private let mini = Key()
private let studio = Key()
private let air = Key()
private let phone = "026c10fd93a074cd"

private func view(lead: String = mini.id, airState: String = "connected", airRemoved: Bool = false,
                  airAddresses: Bool = true) throws -> AuthMesh {
    func server(_ k: Key, _ name: String, _ kind: String, _ state: String, _ host: String, addresses: Bool = true) -> String {
        let list = addresses ? #"[{"via":"tunnel","url":"wss://\#(host)","trust":"web"}]"# : "[]"
        return #"{"id":"\#(k.id)","name":"\#(name)","kind":"\#(kind)","key":"\#(k.text)","protocol":1,"state":"\#(state)","addresses":\#(list)}"#
    }
    func standing(_ k: Key) -> String {
        let role = k.id == lead ? "lead" : "follow"
        return #"{"server":"\#(k.id)","role":"\#(role)","behind_ms":0,"copying":null}"#
    }
    let json = """
    {"mesh":"m_1","revision":1,"self":"\(mini.id)",
     "servers":[\(server(mini, "Mac mini", "desktop", "here", "mini.example")),
                \(server(studio, "Mac Studio", "desktop", "connected", "studio.example")),
                \(server(air, "MacBook Air", "portable", airRemoved ? "removed" : airState, "air.example", addresses: airAddresses))],
     "accounts":[{"id":"work","lead":"\(lead)","servers":[\(standing(mini)),\(standing(studio)),\(standing(air))]}],
     "devices":[{"id":"\(phone)","key":"KEY","removed_ms":null}]}
    """
    return try JSONDecoder().decode(AuthMesh.self, from: Data(json.utf8))
}

private func roster(_ v: AuthMesh, over existing: MacRoster? = nil) throws -> MacRoster {
    try must(MacRoster.taking(v, toldBy: mini.id, deviceID: phone, over: existing, paired: mini.id))
}

@Test func withoutAFallbackTheOrderIsTheAutomaticOne() throws {
    let r = try roster(view())
    #expect(r.fallback == nil && r.activeFallback == nil)
    #expect(r.preferred == mini.id)
    #expect(r.failoverOrder(from: mini.id) == [studio.id, air.id], "desktops ahead of portables")
}

@Test func theFallbackIsTriedFirstThenTheOthers() throws {
    var r = try roster(view())
    r.fallback = air.id
    #expect(r.activeFallback == air.id)
    #expect(r.failoverOrder(from: mini.id) == [air.id, studio.id])
    // Even when the Mac in use says it isn't answering: the person picked it.
    var down = try roster(view(airState: "unreachable"))
    down.fallback = air.id
    #expect(down.failoverOrder(from: mini.id) == [air.id, studio.id])
    // On the fallback itself, it isn't tried again; the others are.
    #expect(r.failoverOrder(from: air.id) == [mini.id, studio.id] || r.failoverOrder(from: air.id) == [studio.id, mini.id])
    #expect(!r.failoverOrder(from: air.id).contains(air.id))
    // On another backup, the fallback still goes first.
    #expect(r.failoverOrder(from: studio.id).first == air.id)
}

@Test func aFallbackWithNoAddressIsPassedOver() throws {
    var r = try roster(view(airAddresses: false))
    r.fallback = air.id
    #expect(r.failoverOrder(from: mini.id) == [studio.id])
    #expect(!r.canBeFallback(air.id))
    r.directRoutes = [air.id: "https://vpn.example:49741"]
    #expect(r.failoverOrder(from: mini.id) == [air.id, studio.id])
    r.chosen = air.id
    #expect(r.returnTarget(from: mini.id) == air.id)
}

@Test func thePreferredMacCantBeTheFallback() throws {
    var r = try roster(view())
    #expect(!r.canBeFallback(mini.id))
    #expect(r.canBeFallback(air.id) && r.canBeFallback(studio.id))
    #expect(!r.canBeFallback("s_0000000000000000"))
    // Set anyway (an older roster, say): not acted on.
    r.fallback = mini.id
    #expect(r.activeFallback == nil)
    #expect(r.failoverOrder(from: studio.id).first == mini.id, "ordinary order: the leader first")
    // A fallback not in the roster: not acted on either.
    r.fallback = "s_0000000000000000"
    #expect(r.activeFallback == nil && r.failoverOrder(from: mini.id) == [studio.id, air.id])
}

@Test func aFallbackThatBecomesThePreferredMacIsSetAsideNotForgotten() throws {
    var r = try roster(view())
    r.fallback = air.id
    // The person picks the Air as their Mac: it can't be its own fallback.
    r.chosen = air.id
    #expect(r.preferred == air.id && r.activeFallback == nil && r.fallback == air.id)
    #expect(!r.canBeFallback(air.id) && r.canBeFallback(mini.id))
    r.chosen = nil
    #expect(r.activeFallback == air.id)

    // The automatic choice moves to the Air (it leads now): set aside too, then back.
    let airLeads = try roster(view(lead: air.id), over: r)
    #expect(airLeads.automaticPreferred == air.id && airLeads.fallback == air.id && airLeads.activeFallback == nil)
    #expect(airLeads.failoverOrder(from: air.id).first == mini.id || airLeads.failoverOrder(from: air.id).first == studio.id)
    let miniLeads = try roster(view(), over: airLeads)
    #expect(miniLeads.activeFallback == air.id)
    #expect(miniLeads.failoverOrder(from: mini.id) == [air.id, studio.id])
}

@Test func theFallbackStaysWithTheMeshAndLeavesWithItsMac() throws {
    var r = try roster(view())
    r.fallback = air.id
    let again = try roster(view(), over: r)
    #expect(again.fallback == air.id)
    let gone = try roster(view(airRemoved: true), over: again)
    #expect(gone.fallback == nil && gone.activeFallback == nil)
    #expect(gone.failoverOrder(from: mini.id) == [studio.id])
}

@Test func theFallbackIsKeptAndOlderRostersReadAsNone() throws {
    var r = try roster(view())
    r.fallback = studio.id
    let store = InMemorySessionStore()
    try MacRosterStore(store).save(r)
    #expect(MacRosterStore(store).load() == r)
    #expect(MacRosterStore(store).load()?.fallback == studio.id)
    let legacy = #"{"paired":"\#(mini.id)","servers":[],"accounts":[],"good":{},"keyListed":true,"chosen":null}"#
    let old = try JSONDecoder().decode(MacRoster.self, from: Data(legacy.utf8))
    #expect(old.fallback == nil && old.directRoutes == nil)
}

@Test func theReturnToThePreferredMacIsUnchangedByAFallback() throws {
    var r = try roster(view())
    r.fallback = air.id
    #expect(r.returnTarget(from: air.id) == mini.id)
    #expect(r.returnTarget(from: studio.id) == mini.id)
    #expect(r.returnTarget(from: mini.id) == nil)
}
