import Foundation
import Testing
import InboxAPI
import InboxUI
@testable import InboxLive

// Settings renames an account, then reads the accounts again while the drawer, told of the change,
// reads them too. The read that comes back first still answers with the new name, not the page
// kept from before the rename.

@Test func aDirectoryReadOvertakenByAnotherStillAnswersWhatItRead() async throws {
    let mac = FakeMac { name, command, _ in standard(name, command) }
    let live = service(mac)
    let before = try await live.directory()
    #expect(before.accounts.first { $0.id.rawValue == "work" }?.name == "Work")

    // Renamed on the Mac: the next pages say "Office", at a newer revision.
    let renamed = [J.account("work", name: "Office"), J.account("home", name: "Home", kind: "google", writable: false)]
    mac.answer { name, command, _ in
        name == "Directory" ? .json(J.directory(revision: 11, accounts: renamed)) : standard(name, command)
    }
    // The first read after it answers quickly; one started just after it, slowly.
    mac.commandDelay = { name, index in
        guard name == "Directory" else { return .zero }
        return index == 1 ? .milliseconds(80) : index == 2 ? .milliseconds(400) : .zero
    }

    async let first = live.directory()
    #expect(await eventually { mac.commands("Directory").count == 2 })
    async let second = live.directory()

    let settings = try await first
    #expect(settings.accounts.first { $0.id.rawValue == "work" }?.name == "Office")
    let drawer = try await second
    #expect(drawer.accounts.first { $0.id.rawValue == "work" }?.name == "Office")
    await live.close()
}

@Test func aRenameIsSentToTheMacAndRefusalsComeBack() async throws {
    let mac = FakeMac { name, command, _ in
        name == "RenameAccount" ? .json(J.answer("Configured")) : standard(name, command)
    }
    let live = service(mac)
    try await live.renameAccount(UIAccountID("work"), to: "Office")
    let sent = try unwrap(mac.commands("RenameAccount").first, "RenameAccount")
    #expect(sent["account"] == .string("work"))
    #expect(sent["name"] == .string("Office"))

    mac.answer { name, command, _ in
        name == "RenameAccount" ? .json(J.fault("Invalid")) : standard(name, command)
    }
    do {
        try await live.renameAccount(UIAccountID("work"), to: "Home")
        Issue.record("expected a refusal")
    } catch InboxError.fault(.invalid) {
    } catch {
        Issue.record("expected Invalid, got \(error)")
    }
    await live.close()
}
