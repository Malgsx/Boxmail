import XCTest

/// Selection and mail mutations use the in-memory demo, including two writable accounts.
final class MultiSelectTests: XCTestCase {
    private let first = "Sasha Ellis, Sunday afternoon"
    private let second = "Marcus Bell, Lunch?"
    private let readOnly = "Harbor Coffee Co., Order 75707"

    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testSelectTwoToggleAndCancel() {
        let app = launch()
        startSelection(in: app, captureMenu: true)
        assertCount(1, in: app)
        row(second, in: app).tap()
        assertCount(2, in: app)
        XCTAssertEqual(app.buttons["cancel-selection"].label, "Cancel")
        XCTAssertEqual(app.buttons["archive-selection"].label, "Archive")
        XCTAssertEqual(app.buttons["delete-selection"].label, "Delete")
        capture("02-two-selected", in: app)

        row(first, in: app).tap()
        assertCount(1, in: app)
        app.buttons["cancel-selection"].tap()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["selection-count"].exists)
        XCTAssertFalse(app.buttons["archive-selection"].exists)
        XCTAssertFalse(app.buttons["delete-selection"].exists)
        XCTAssertTrue(row(first, in: app).exists)
        XCTAssertTrue(row(second, in: app).exists)
        capture("03-selection-canceled", in: app)
    }

    @MainActor
    func testArchiveTwoAndUndoTogether() {
        let app = launch()
        selectTwo(in: app)
        app.buttons["archive-selection"].tap()
        assertTwoRemoved(in: app)
        capture("04-two-archived-one-undo", in: app)
        app.buttons["Undo"].tap()
        assertTwoPresent(in: app)
        capture("05-archive-undo-restored-both", in: app)
    }

    @MainActor
    func testDeleteTwoUndoTogetherAndVerifyTrash() {
        let app = launch()
        selectTwo(in: app)
        app.buttons["delete-selection"].tap()
        assertTwoRemoved(in: app)
        capture("06-two-deleted-one-undo", in: app)
        app.buttons["Undo"].tap()
        assertTwoPresent(in: app)
        capture("07-delete-undo-restored-both", in: app)

        // A second Delete lets us check the destination after proving the immediate Undo.
        selectTwo(in: app)
        app.buttons["delete-selection"].tap()
        assertTwoRemoved(in: app)
        openFolder("Trash", in: app)
        assertTwoPresent(in: app)
        capture("08-two-deleted-conversations-in-trash", in: app)
    }

    @MainActor
    func testReadOnlyMailAndDraftsCannotEnterSelection() {
        let app = launch()
        let readOnlyRow = row(readOnly, in: app)
        XCTAssertTrue(readOnlyRow.waitForExistence(timeout: 5))
        readOnlyRow.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Open"].waitForExistence(timeout: 5))
        XCTAssertFalse(selectAction(in: app).exists)
        capture("09-read-only-preview-without-select", in: app)

        // Relaunch the demo to close the menu, then try the same row in selection mode.
        app.terminate()
        app.launch()
        startSelection(in: app)
        readOnlyRow.tap()
        assertCount(1, in: app)
        app.buttons["cancel-selection"].tap()

        openFolder("Drafts", in: app)
        let draft = row("Re: Saturday?", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.press(forDuration: 1.2)
        XCTAssertTrue(draft.exists)
        XCTAssertFalse(selectAction(in: app).exists)
        XCTAssertFalse(app.staticTexts["selection-count"].exists)
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func row(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    private func selectAction(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "select-conversation", "Select")).firstMatch
    }

    @MainActor
    private func startSelection(in app: XCUIApplication, captureMenu: Bool = false) {
        let initialRow = row(first, in: app)
        XCTAssertTrue(initialRow.waitForExistence(timeout: 5))
        initialRow.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Open"].waitForExistence(timeout: 5), "the conversation preview did not open")
        let select = selectAction(in: app)
        XCTAssertTrue(select.waitForExistence(timeout: 5), "the preview has no Select action")
        if captureMenu { capture("01-conversation-preview-select", in: app) }
        select.tap()
    }

    @MainActor
    private func selectTwo(in app: XCUIApplication) {
        startSelection(in: app)
        assertCount(1, in: app)
        row(second, in: app).tap()
        assertCount(2, in: app)
    }

    @MainActor
    private func assertCount(_ count: Int, in app: XCUIApplication) {
        let header = app.staticTexts["selection-count"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(header.label, "\(count) selected")
    }

    @MainActor
    private func assertTwoRemoved(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Undo").count, 1)
        XCTAssertTrue(row(first, in: app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(row(second, in: app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(row(readOnly, in: app).exists, "a conversation outside the selection was removed")
        XCTAssertFalse(app.staticTexts["selection-count"].exists)
    }

    @MainActor
    private func assertTwoPresent(in app: XCUIApplication) {
        XCTAssertTrue(row(first, in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(row(second, in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func openFolder(_ name: String, in app: XCUIApplication) {
        app.buttons["Folders"].tap()
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
