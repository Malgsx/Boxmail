import XCTest

/// The simulator against a real Inbox service (a test profile): pair with a link, read the real
/// list, open a conversation, Mark done, Undo. scripts/sim-live-check.sh gives the pairing link
/// (TEST_RUNNER_BOXMAIL_PAIRING_LINK) and watches the service itself while this runs.
final class LiveFlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func row(_ app: XCUIApplication, _ a: String, _ b: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", a, b)).firstMatch
    }

    @MainActor
    func testPairReadMarkDoneUndo() throws {
        guard let link = ProcessInfo.processInfo.environment["BOXMAIL_PAIRING_LINK"], !link.isEmpty else {
            throw XCTSkip("no pairing link: run scripts/sim-live-check.sh")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailEphemeral", "-BoxMailPairingLink", link]
        app.launch()

        // Paired: the real mail, not the Connect screen.
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 30), "pairing did not reach All inboxes")
        let first = app.cells.buttons.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), "no rows from the service")
        let before = first.label
        let read = before.replacingOccurrences(of: ", unread", with: "")
        print("LIVE row: \(before)")
        shot(app, "live-1-all-inboxes")

        // Open it (bodies come from the service), then back.
        first.tap()
        let back = app.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "conversation did not open")
        sleep(2)
        shot(app, "live-2-conversation")
        back.tap()
        let target = row(app, before, read)
        XCTAssertTrue(target.waitForExistence(timeout: 10), "back did not return to the list")

        // Mark done: the row leaves; hold a moment so the script's watcher sees the service change.
        print("LIVE mark-done at \(Date().timeIntervalSince1970)")
        target.swipeLeft()
        let done = app.buttons["Done"]
        if done.waitForExistence(timeout: 1) { done.tap() }
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo notice after Mark done")
        XCTAssertFalse(row(app, before, read).exists, "row did not leave the list")
        shot(app, "live-3-marked-done")
        sleep(2)

        // Undo: the row comes back.
        print("LIVE undo at \(Date().timeIntervalSince1970)")
        undo.tap()
        let again = row(app, before, read)
        XCTAssertTrue(again.waitForExistence(timeout: 10), "row did not come back after Undo")
        sleep(1)

        // Leave the mailbox as found: opening read it, so mark it unread again if it was.
        if before != read {
            again.swipeRight()
            let unread = app.buttons["Mark as unread"]
            if unread.waitForExistence(timeout: 1) { unread.tap() }
            XCTAssertTrue(app.buttons[before].waitForExistence(timeout: 10), "could not restore unread")
        }
        sleep(1)
        shot(app, "live-4-after-undo")
    }
}
