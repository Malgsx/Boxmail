import Foundation
import InboxUI

/// The launch arguments and environment a DEBUG build reads, so UI tests in a simulator can drive
/// the app without a camera or a real Mac. The app consults this only inside `#if DEBUG`.
///
/// - `-BoxMailDemo [standard|empty|firstSync|offline|signInNeeded|allSignInNeeded|listFails|notPaired|twoSenders|links|ask|receipts]`, or
///   `BOXMAIL_DEMO=<scenario>`: the demo mail, no Mac.
/// - `-BoxMailPairingLink <url>`, or `BOXMAIL_PAIRING_LINK=<url>`: pair with this link at
///   launch (a DEBUG build of InboxAuth accepts `http://127.0.0.1:<port>/auth/connect/<code>`).
/// - `-BoxMailEphemeral`, or `BOXMAIL_EPHEMERAL=1`: keep the device key and session in memory,
///   not the Keychain, so a test run starts clean and leaves nothing behind.
public struct LaunchOptions: Sendable, Equatable {
    public var demo: DemoMailService.Scenario?
    public var pairingLink: String?
    public var ephemeral: Bool

    public init(demo: DemoMailService.Scenario? = nil, pairingLink: String? = nil, ephemeral: Bool = false) {
        self.demo = demo
        self.pairingLink = pairingLink
        self.ephemeral = ephemeral
    }

    public static func scenario(_ name: String) -> DemoMailService.Scenario? {
        switch name.lowercased() {
        case "", "standard", "1", "yes", "true": .standard
        case "empty": .empty
        case "firstsync": .firstSync
        case "offline": .offline
        case "signinneeded": .signInNeeded
        case "allsigninneeded": .allSignInNeeded
        case "listfails": .listFails
        case "notpaired": .notPaired
        case "twosenders": .twoSenders
        case "links": .links
        case "ask": .ask
        case "receipts": .receipts
        default: nil
        }
    }

    public static func parse(arguments: [String], environment: [String: String]) -> LaunchOptions {
        var out = LaunchOptions()
        func value(after flag: String) -> String?? {
            guard let i = arguments.firstIndex(of: flag) else { return nil }
            let next = arguments.index(after: i)
            guard next < arguments.endIndex, !arguments[next].hasPrefix("-") else { return .some(nil) }
            return .some(arguments[next])
        }
        if let demo = value(after: "-BoxMailDemo") {
            out.demo = scenario(demo ?? "standard") ?? .standard
        } else if let demo = environment["BOXMAIL_DEMO"] {
            out.demo = scenario(demo)
        }
        if case .some(.some(let link)) = value(after: "-BoxMailPairingLink") {
            out.pairingLink = link
        } else if let link = environment["BOXMAIL_PAIRING_LINK"], !link.isEmpty {
            out.pairingLink = link
        }
        out.ephemeral = arguments.contains("-BoxMailEphemeral") || ["1", "true", "yes"].contains(environment["BOXMAIL_EPHEMERAL"]?.lowercased() ?? "")
        return out
    }
}
