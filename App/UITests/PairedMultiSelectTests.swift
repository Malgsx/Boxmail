import XCTest

/// Opt in with TEST_RUNNER_BOXMAIL_MULTISELECT_PAIRING_LINK when running xcodebuild.
/// The paired backend must contain disposable synthetic mail: this leaves two conversations in Trash.
final class PairedMultiSelectTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testArchiveUndoThenDeleteToTrash() throws {
        guard let link = ProcessInfo.processInfo.environment["BOXMAIL_MULTISELECT_PAIRING_LINK"],
              !link.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_BOXMAIL_MULTISELECT_PAIRING_LINK to pair with the local synthetic fixture.")
        }

        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailEphemeral", "-BoxMailPairingLink", link]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10), "pairing did not reach All inboxes")

        let writable = app.cells.buttons.matching(NSPredicate(format: "NOT (label ENDSWITH %@)", ", Read-only"))
        let second = writable.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 10), "the inbox needs two writable fixture conversations")
        let labels = [writable.firstMatch.label, second.label]
        XCTAssertNotEqual(labels[0], labels[1], "the two fixture conversations need distinct labels")
        let rows = labels.map { app.cells.buttons.matching(NSPredicate(format: "label == %@", $0)).firstMatch }

        select(rows[0], and: rows[1], in: app)
        app.buttons["archive-selection"].tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10), "bulk Archive did not offer Undo")
        for row in rows {
            XCTAssertTrue(row.waitForNonExistence(timeout: 10), "an archived conversation is still in the inbox")
        }
        capture("paired-backend-archive-two-with-undo", in: app)
        undo.tap()
        for row in rows {
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Undo did not return a conversation to the inbox")
        }

        select(rows[0], and: rows[1], in: app)
        app.buttons["delete-selection"].tap()
        for row in rows {
            XCTAssertTrue(row.waitForNonExistence(timeout: 10), "a deleted conversation is still in the inbox")
        }
        app.buttons["Folders"].tap()
        let trash = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Trash")).firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 10))
        trash.tap()
        XCTAssertTrue(app.staticTexts["Trash"].waitForExistence(timeout: 10))
        for row in rows {
            XCTAssertTrue(row.waitForExistence(timeout: 10), "a deleted conversation did not appear in Trash")
        }
        capture("paired-backend-two-conversations-in-trash", in: app)
    }

    @MainActor
    private func select(_ first: XCUIElement, and second: XCUIElement, in app: XCUIApplication) {
        first.press(forDuration: 1.2)
        let select = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "select-conversation", "Select")).firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 10))
        select.tap()
        let header = app.staticTexts["selection-count"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.label, "1 selected")
        second.tap()
        XCTAssertEqual(header.label, "2 selected")
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
