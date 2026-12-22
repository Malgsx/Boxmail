import CryptoKit
import Foundation
import Testing
import InboxAPI
import InboxAuth
import InboxUI
@testable import InboxLive

// The person's fallback pick, end to end through AppSession: a Mac mini (leads), a Mac Studio and a
// MacBook Air (both follow, in step). Without a pick the Studio is next after the mini (desktops
// first); with the Air picked, the Air is. Each Mac is a FakeMac for the mail and one ThreeMacs for
// signing in. Nothing touches a network.

private struct FallbackMacID {
    let key: String
    let id: String
    init() {
        let point = P256.Signing.PrivateKey().publicKey.x963Representation
        key = Base64URL.encode(point)
        id = "s_" + (try! DeviceIdentity.id(for: point))
    }
}

private let miniMac = FallbackMacID()
private let studioMac = FallbackMacID()
private let airMac = FallbackMacID()

private actor ThreeMacs: AuthHTTPClient {
    var up: [String: Bool] = ["mini": true, "studio": true, "air": true]
    /// Which Mac leads the account.
    var lead = "mini"
    private(set) var device = ""
    private(set) var log: [String] = []

    func set(_ mac: String, up: Bool) { self.up[mac] = up }
    func setLead(_ mac: String) { lead = mac }
    func signedIn(_ mac: String) -> Bool { log.contains("POST \(mac).example/auth/key/session") }

    private func id(_ mac: String) -> FallbackMacID {
        switch mac {
        case "studio": studioMac
        case "air": airMac
        default: miniMac
        }
    }

    private func session(_ id: String, token: String) -> AuthHTTPResponse {
        let expires = UInt64(Date().timeIntervalSince1970) + 3_600
        return AuthHTTPResponse(status: 200, body: Data(#"{"token":"\#(token)","expires":\#(expires),"device":{"id":"\#(id)","kind":"token"}}"#.utf8))
    }

    private func mesh(toldBy teller: String) -> String {
        func server(_ mac: String, _ name: String, _ kind: String) -> String {
            let m = id(mac)
            let state = mac == teller ? "here" : (up[mac] == true ? "connected" : "unreachable")
            return #"{"id":"\#(m.id)","name":"\#(name)","kind":"\#(kind)","key":"\#(m.key)","protocol":1,"state":"\#(state)","addresses":[{"via":"tunnel","url":"wss://\#(mac).example","trust":"web"}]}"#
        }
        func standing(_ mac: String) -> String {
            #"{"server":"\#(id(mac).id)","role":"\#(mac == lead ? "lead" : "follow")","behind_ms":0,"copying":null}"#
        }
        return """
        {"mesh":"m_1","revision":3,"self":"\(id(teller).id)",
         "servers":[\(server("mini", "Mac mini", "desktop")),\(server("studio", "Mac Studio", "desktop")),\(server("air", "MacBook Air", "portable"))],
         "accounts":[{"id":"work","lead":"\(id(lead).id)","servers":[\(standing("mini")),\(standing("studio")),\(standing("air"))]}],
         "devices":[{"id":"\(device)","key":"KEY","removed_ms":null}]}
        """
    }

    func send(_ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int) async throws -> AuthHTTPResponse {
        let host = request.url?.host ?? ""
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        log.append("\(method) \(host)\(path.hasPrefix("/auth/connect/") ? "/auth/connect/…" : path)")
        guard host.hasSuffix(".example") else { throw AuthError.networkFailure }
        let mac = String(host.dropLast(".example".count))
        guard up[mac] == true else { throw AuthError.networkFailure }
        let fields = (try? JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())) ?? [:]
        switch (method, path) {
        case ("POST", let p) where p.hasPrefix("/auth/connect/"):
            return session("d22997ff8f241b8c", token: "bootstrap")
        case ("GET", "/api/info"):
            return AuthHTTPResponse(status: request.value(forHTTPHeaderField: "Authorization") == nil ? 401 : 200,
                                    body: Data(#"{"protocol":1}"#.utf8))
        case ("GET", "/api/mesh"):
            return AuthHTTPResponse(status: 200, body: Data(mesh(toldBy: mac).utf8))
        case ("POST", "/api/devices/key"):
            let point = try unwrap(Base64URL.decode(fields["key"] ?? ""))
            device = try DeviceIdentity.id(for: point)
            return session(device, token: "claimed")
        case ("POST", "/auth/key/challenge"):
            let nonce = Base64URL.encode(Data(repeating: 7, count: 32))
            return AuthHTTPResponse(status: 200, body: Data(#"{"server":"\#(id(mac).id)","expires_in":30,"nonce":"\#(nonce)"}"#.utf8))
        case ("POST", "/auth/key/session"):
            return session(fields["device"] ?? "", token: "\(mac).session")
        case ("DELETE", _):
            return AuthHTTPResponse(status: 204)
        default:
            return AuthHTTPResponse(status: 404)
        }
    }
}

private struct FallbackRig {
    let session: AppSession
    let auth: ThreeMacs
    let macs: [String: FakeMac]
    let stores: AuthStores
}

@MainActor
private func fallbackRig() async throws -> FallbackRig {
    var macs: [String: FakeMac] = [:]
    for (mac, name) in [("mini", "Mac mini"), ("studio", "Mac Studio"), ("air", "MacBook Air")] {
        let fake = FakeMac { name, command, _ in standard(name, command) }
        fake.macName = name
        macs[mac] = fake
    }
    let ways = macs
    let auth = ThreeMacs()
    let stores = AuthStores.inMemory()
    let session = AppSession(
        stores: stores, deviceName: "Test iPhone", authHTTP: auth,
        transport: { endpoint in
            let host = endpoint.baseURL.host ?? ""
            return ways[String(host.dropLast(".example".count))] ?? ways["mini"]!
        },
        options: .init(coalesce: .zero, reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5),
                       unreachableAfter: .milliseconds(60), draftQuiet: .milliseconds(400)),
        askHistory: .inMemory(), drawerOrder: DrawerOrder(defaults: UserDefaults(suiteName: "fallback-\(UUID().uuidString)")!),
        failover: FailoverTiming(probe: .milliseconds(200), stagger: .milliseconds(10), reach: .seconds(2),
                                 retryAfter: .milliseconds(50), returnEvery: .seconds(60)))
    await session.restore()
    #expect(await session.pair(link: "https://mini.example/auth/connect/ABCDEFGHIJKLMNOPQRSTUA") == nil)
    #expect(await eventuallyOnMain { session.roster?.servers.count == 3 && session.roster?.keyListed == true })
    return FallbackRig(session: session, auth: auth, macs: macs, stores: stores)
}

private func goesAway(_ r: FallbackRig, _ mac: String) async {
    await r.auth.set(mac, up: false)
    let fake = r.macs[mac]!
    fake.answer { _, _, _ in .fail }
    fake.streamStatus = { _, _ in 502 }
    fake.drop()
}

private func comesBack(_ r: FallbackRig, _ mac: String) async {
    await r.auth.set(mac, up: true)
    let fake = r.macs[mac]!
    fake.answer { name, command, _ in standard(name, command) }
    fake.streamStatus = { _, _ in 200 }
}

@MainActor
@Test func theFallbackIsPickedFromTheMacsOtherThanThePreferredOneAndKept() async throws {
    let r = try await fallbackRig()
    #expect(r.session.fallbackServerID == nil)
    #expect(r.session.fallbackCandidates.map(\.id) == [studioMac.id, airMac.id], "every Mac but the mini, desktops first")
    #expect(!r.session.pairedMacs.contains { $0.isFallback })

    #expect(r.session.setFallbackServer(miniMac.id) == false, "the preferred Mac can't be its own fallback")
    #expect(r.session.setFallbackServer("s_0000000000000000") == false)
    #expect(r.session.fallbackServerID == nil)

    #expect(r.session.setFallbackServer(airMac.id))
    #expect(r.session.fallbackServerID == airMac.id)
    #expect(r.session.pairedMacs.filter(\.isFallback).map(\.id) == [airMac.id])
    #expect(try MacRosterStore(r.stores.roster).load()?.fallback == airMac.id, "the pick isn't kept")
    // Nothing moves on picking it.
    #expect(r.session.servingMac == miniMac.id)

    // A newer list from the mini keeps it.
    await r.session.refreshRoster()
    #expect(r.session.fallbackServerID == airMac.id)

    #expect(r.session.setFallbackServer(nil))
    #expect(r.session.fallbackServerID == nil)
    #expect(try MacRosterStore(r.stores.roster).load()?.fallback == nil)
}

@MainActor
@Test func withoutAFallbackTheStudioTakesOver() async throws {
    let r = try await fallbackRig()
    await goesAway(r, "mini")
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == studioMac.id })
    #expect(await r.auth.signedIn("air") == false)
}

@MainActor
@Test func theFallbackTakesOverFirstAndTheMiniIsReturnedTo() async throws {
    let r = try await fallbackRig()
    #expect(r.session.setFallbackServer(airMac.id))
    await goesAway(r, "mini")
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airMac.id })
    #expect(await r.auth.signedIn("studio") == false, "the Studio was tried ahead of the fallback")
    #expect(r.session.macAddress == URL(string: "https://air.example"))
    #expect(r.session.fallbackServerID == airMac.id)

    // Back to the mini once it answers.
    await comesBack(r, "mini")
    #expect(await eventuallyOnMain(1_000) {
        await r.session.considerReturn()
        return r.session.servingMac == miniMac.id
    })
    #expect(r.session.standby == nil)
    #expect(r.session.fallbackServerID == airMac.id)
}

@MainActor
@Test func aFallbackThatDoesntAnswerIsPassedOverForTheOthers() async throws {
    let r = try await fallbackRig()
    #expect(r.session.setFallbackServer(airMac.id))
    await goesAway(r, "air")
    await goesAway(r, "mini")
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == studioMac.id })
    #expect(await r.auth.log.contains { $0.hasPrefix("POST air.example/auth/key/") }, "the fallback wasn't tried")
    #expect(r.session.fallbackServerID == airMac.id, "a failed try dropped the pick")
}

@MainActor
@Test func aFallbackThatBecomesThePreferredMacIsSetAsideUntilItIsnt() async throws {
    let r = try await fallbackRig()
    #expect(r.session.setFallbackServer(airMac.id))

    // The person makes the Air their Mac: it can't be the fallback too.
    #expect(await r.session.selectMac(airMac.id))
    #expect(r.session.fallbackServerID == nil)
    #expect(!r.session.fallbackCandidates.contains { $0.id == airMac.id })
    #expect(r.session.fallbackCandidates.map(\.id) == [miniMac.id, studioMac.id])
    #expect(r.session.roster?.fallback == airMac.id, "set aside, not forgotten")
    #expect(r.session.setFallbackServer(airMac.id) == false)

    // Choosing automatically again: the mini is preferred, and the Air is the fallback once more.
    await r.session.useAutomaticMac()
    #expect(r.session.fallbackServerID == airMac.id)

    // The automatic choice moving to the Air (it leads now) sets it aside the same way.
    await r.auth.setLead("air")
    await r.session.refreshRoster()
    #expect(r.session.roster?.automaticPreferred == airMac.id)
    #expect(r.session.fallbackServerID == nil)
    #expect(r.session.fallbackCandidates.map(\.id) == [miniMac.id, studioMac.id])
    await r.auth.setLead("mini")
    await r.session.refreshRoster()
    #expect(r.session.fallbackServerID == airMac.id)
}

@MainActor
@Test func noFallbackIsPickedWhileTheMailIsClosed() async throws {
    let r = try await fallbackRig()
    #expect(r.session.setFallbackServer(airMac.id))
    _ = await r.session.signOut()
    #expect(r.session.fallbackServerID == nil && r.session.fallbackCandidates.isEmpty)
    #expect(r.session.setFallbackServer(studioMac.id) == false)
}
