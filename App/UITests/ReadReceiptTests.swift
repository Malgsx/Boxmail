import XCTest

/// Read receipts under the person's own sent messages, and the Settings switch (demo mail: the
/// demo's Mac says "Saturday?" was opened twice and "Pip's party on Saturday" not yet).
/// Written without a simulator to hand: not yet run.
final class ReadReceiptTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testOpenedAndNotOpenedAndTheListOfOpens() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))

        open("Ana, me", in: app)
        let opened = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Read receipt: Opened 2 times")).firstMatch
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "no receipt under the sent message")
        capture("receipts-1-opened", in: app)
        opened.tap()
        let opens = app.descendants(matching: .any)["receipt-opens"]
        XCTAssertTrue(opens.waitForExistence(timeout: 5), "tapping the receipt didn't list the opens")
        XCTAssertTrue(opens.label.contains("through Gmail"), opens.label)
        capture("receipts-2-list-of-opens", in: app)
        app.tap()
        app.buttons["Back"].tap()

        open("Sasha, me", in: app)
        let notYet = app.buttons.matching(NSPredicate(format: "label == %@", "Read receipt: Not opened yet")).firstMatch
        XCTAssertTrue(notYet.waitForExistence(timeout: 10), "no 'Not opened yet'")
        capture("receipts-3-not-opened", in: app)
        app.buttons["Back"].tap()

        // A conversation with nothing tracked shows no receipt.
        open("Marcus Bell, Lunch?", in: app)
        sleep(2)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Read receipt")).firstMatch.exists)
    }

    @MainActor
    func testTheSettingsSwitch() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        app.buttons["Folders"].tap()
        app.buttons["Settings"].tap()
        let toggle = app.switches["receipts-setting"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Read receipts switch")
        XCTAssertEqual(toggle.value as? String, "1", "the demo's Mac starts with receipts on")
        XCTAssertTrue(app.staticTexts["receipts-footnote"].label.contains("good hint, not proof"))
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        capture("receipts-4-settings", in: app)
    }

    @MainActor
    private func open(_ label: String, in app: XCUIApplication) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no row for \(label)")
        row.tap()
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}