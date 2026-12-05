import XCTest

/// Read receipts under the person's own sent messages, and the Settings switch (demo mail: the
/// demo's Mac says "Saturday?" was opened twice, "Pip's party on Saturday" not yet, and the
/// notebook thread only by Apple Mail's own fetching).
final class ReadReceiptTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testOpenedAndNotOpenedAndTheListOfOpens() {
        let app = launch()

        open("Ana, me", in: app)
        let opened = receipt(beginningWith: "Opened 2 times", in: app)
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "no receipt under the sent message")
        capture("receipts-1-opened", in: app)
        opened.tap()
        let opens = app.descendants(matching: .any)["receipt-opens"]
        XCTAssertTrue(opens.waitForExistence(timeout: 5), "tapping the receipt didn't list the opens")
        XCTAssertTrue(opens.label.contains("through Gmail"), opens.label)
        capture("receipts-2-list-of-opens", in: app)
        // A tap outside closes the list (and only that): wait for it to go before going back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(waitUntilGone(opens, timeout: 5), "the list of opens didn't close")
        goBack(app)

        open("Sasha, me", in: app)
        let notYet = receipt(beginningWith: "Not opened yet", in: app)
        XCTAssertTrue(notYet.waitForExistence(timeout: 10), "no 'Not opened yet'")
        capture("receipts-3-not-opened", in: app)
        notYet.tap()
        XCTAssertFalse(app.descendants(matching: .any)["receipt-opens"].waitForExistence(timeout: 1), "an empty list of opens opened")
        goBack(app)

        // Apple Mail's own fetching alone: said carefully.
        open("Hana, me", in: app)
        let automatic = receipt(beginningWith: "Opened (may be automatic)", in: app)
        XCTAssertTrue(automatic.waitForExistence(timeout: 10), "no 'may be automatic' for an Apple-only open")
        capture("receipts-4-apple-may-be-automatic", in: app)
        goBack(app)

        // A conversation with nothing tracked shows no receipt.
        open("Marcus Bell, Lunch?", in: app)
        sleep(2)
        XCTAssertFalse(receipt(beginningWith: "", in: app).exists, "a receipt on an untracked conversation")
    }

    /// The classic view (not a thread) shows it too.
    @MainActor
    func testTheClassicViewShowsItToo() {
        let app = launch(extra: ["-BoxMail.threadStyle", "NO"])
        open("Sasha, me", in: app)
        XCTAssertTrue(receipt(beginningWith: "Not opened yet", in: app).waitForExistence(timeout: 10), "no receipt in the classic view")
        capture("receipts-6-classic-view", in: app)
        goBack(app)
        open("Ana, me", in: app)
        XCTAssertTrue(receipt(beginningWith: "Opened 2 times", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    func testTheSettingsSwitch() {
        let app = launch()
        app.buttons["Folders"].tap()
        app.buttons["Settings"].tap()
        let toggle = app.switches["receipts-setting"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Read receipts switch")
        let footnote = app.staticTexts["receipts-footnote"]
        XCTAssertTrue(footnote.exists)
        // Scrolled until the row and its footnote are wholly on screen.
        let window = app.windows.firstMatch.frame
        for _ in 0..<6 where !(window.contains(toggle.frame) && window.contains(footnote.frame) && footnote.frame.maxY < window.maxY - 40) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(window.contains(toggle.frame) && window.contains(footnote.frame), "the row isn't wholly on screen")
        XCTAssertEqual(toggle.value as? String, "1", "the demo's Mac starts with receipts on")
        XCTAssertTrue(footnote.label.contains("good hint, not proof"), footnote.label)
        capture("receipts-5-settings", in: app)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
    }

    // MARK: Helpers

    @MainActor
    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"] + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    private func receipt(beginningWith words: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Read receipt: " + words)).firstMatch
    }

    @MainActor
    private func open(_ label: String, in app: XCUIApplication) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no row for \(label)")
        XCTAssertTrue(row.isHittable, "the row for \(label) is covered")
        row.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "\(label) didn't open")
    }

    /// Back to the list, and wait until it's there (a tap during a transition can be lost).
    @MainActor
    private func goBack(_ app: XCUIApplication) {
        let back = app.buttons["Back"]
        back.tap()
        if !waitUntilGone(back, timeout: 3) { back.tap() }
        XCTAssertTrue(waitUntilGone(back, timeout: 5), "didn't go back to the list")
    }

    @MainActor
    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)],
                         timeout: timeout) == .completed
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}