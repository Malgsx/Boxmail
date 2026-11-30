// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InboxKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "InboxAPI", targets: ["InboxAPI"]),
        .library(name: "InboxAuth", targets: ["InboxAuth"]),
        .library(name: "InboxUI", targets: ["InboxUI"]),
        .library(name: "InboxLive", targets: ["InboxLive"]),
        .library(name: "InboxPush", targets: ["InboxPush"]),
    ],
    targets: [
        // The service protocol: commands, answers, faults, events.
        .target(name: "InboxAPI"),
        .testTarget(name: "InboxAPITests", dependencies: ["InboxAPI"], resources: [.process("Fixtures")]),
        // Pairing, the device's P-256 key and sessions.
        .target(name: "InboxAuth"),
        .testTarget(name: "InboxAuthTests", dependencies: ["InboxAuth"]),
        // A command-line run of pairing and the protocol against a real Inbox service (a test profile).
        .executableTarget(name: "LiveCheck", dependencies: ["InboxAPI", "InboxAuth"]),
        // SwiftUI screens over a view-facing protocol, with demo data.
        .target(name: "InboxUI"),
        .testTarget(name: "InboxUITests", dependencies: ["InboxUI"]),
        // The real service behind the screens: InboxAPI and InboxAuth adapted to InboxUI's MailService.
        .target(name: "InboxLive", dependencies: ["InboxAPI", "InboxAuth", "InboxUI", "InboxPush"]),
        .testTarget(name: "InboxLiveTests", dependencies: ["InboxLive"]),
        // Notifications: the preferences a device leaves on the Mac, the rules the Mac's notifier
        // applies, and the payload keys both read. Foundation only, shared with box-mail/notifier.
        .target(name: "InboxPush"),
        .testTarget(name: "InboxPushTests", dependencies: ["InboxPush"]),
    ]
)
