import XCTest

/// The ask box under the list (demo mail, whose "Mac" files Linear mail under Technology): a
/// request typed in, the working state, the answer, and the moved mail gone from the list.
final class AskBoxTests: XCTestCase {
    private let request = "Move all my Linear emails to the Technology folder"
    private let answer = "Moved 14 emails from Linear to Technology."

    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testAskTheMacAndSeeTheAnswer() {
        let app = XCUIApplication()
        // The bar's switch forced on, whatever an earlier run left in Settings.
        app.launchArguments = ["-BoxMailDemo", "ask", "-BoxMail.askBar", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        let linear = linearRow(in: app)
        XCTAssertTrue(linear.waitForExistence(timeout: 10), "the demo has no Linear mail to move")

        // Idle: one quiet line beside New message, no send button and no card yet.
        let field = askField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no ask box under the list")
        XCTAssertEqual(field.placeholderValue, "Ask")
        XCTAssertTrue(app.buttons["New message"].exists, "New message went missing beside the ask box")
        XCTAssertFalse(app.buttons["ask-send"].exists, "send is offered with nothing written")
        XCTAssertFalse(app.otherElements["ask-card"].exists)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(field.frame.minY, window.height * 0.8, "the ask box isn't at the foot of the screen")
        XCTAssertLessThan(field.frame.maxX, app.buttons["New message"].frame.minX, "the ask box runs under New message")
        capture("ask-1-idle-bar", in: app)

        // Writing: the keyboard comes up and the box rides above it; send appears.
        field.tap()
        field.typeText(request)
        let send = app.buttons["ask-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no send button once there's text")
        XCTAssertTrue(send.isEnabled)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 1, "the keyboard covers the ask box")
        XCTAssertLessThanOrEqual(send.frame.maxX, window.maxX, "send is off screen")
        capture("ask-2-typed-above-the-keyboard", in: app)

        // Sent: the field clears and the card shows the request and the Mac waiting, then working.
        send.tap()
        let card = app.otherElements["ask-card"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "no card after sending")
        let status = app.descendants(matching: .any)["ask-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "no working line")
        XCTAssertTrue(status.label.contains("Waiting for your Mac"), "the Mac was never shown waiting: \(status.label)")
        capture("ask-3a-waiting", in: app)
        XCTAssertTrue(app.staticTexts["ask-request"].label.contains(request), app.staticTexts["ask-request"].label)
        XCTAssertEqual((askField(in: app).value as? String) ?? "", "Ask", "the field didn't clear")
        XCTAssertFalse(askField(in: app).isEnabled, "the box takes a second request while one runs")
        XCTAssertFalse(app.buttons["ask-send"].exists)
        wait(for: status, label: "Working", timeout: 10)
        XCTAssertTrue(linearRow(in: app).exists, "the mail moved before the Mac answered")
        capture("ask-3b-working", in: app)

        // Answered: the words, selectable; the list reloaded without the Linear mail.
        let said = app.staticTexts["ask-answer"]
        XCTAssertTrue(said.waitForExistence(timeout: 20), "no answer from the Mac")
        XCTAssertEqual(said.label, answer)
        XCTAssertFalse(status.exists)
        XCTAssertTrue(waitUntilGone(linearRow(in: app), timeout: 10), "the moved mail is still in the list")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Marcus Bell, Lunch?")).firstMatch.exists,
                      "other mail left with it")
        XCTAssertTrue(askField(in: app).isEnabled, "the box stays off after the answer")
        capture("ask-4-answer", in: app)

        // Dismissed: just the bar again.
        app.buttons["ask-dismiss"].tap()
        XCTAssertTrue(waitUntilGone(card, timeout: 5), "the card didn't go")
        capture("ask-5-dismissed", in: app)
    }

    /// The box steps aside for selecting several, and Settings can hide it.
    @MainActor
    func testOutOfTheWayOfSelectionAndHiddenFromSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "ask"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        let field = askField(in: app)
        if !field.waitForExistence(timeout: 5) {
            // An earlier run left the switch off: put it back first.
            setAskBar(on: true, in: app)
        }
        XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5))

        // Selecting: the selection's toolbar takes the foot, the box goes.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Marcus Bell, Lunch?")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1.2)
        let select = app.buttons["select-conversation"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        XCTAssertTrue(app.buttons["archive-selection"].waitForExistence(timeout: 5))
        XCTAssertFalse(askField(in: app).exists, "the ask box is over the selection toolbar")
        capture("ask-6-selection-hides-the-box", in: app)
        app.buttons["cancel-selection"].tap()
        XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5), "the box didn't come back after selecting")

        // Settings › Show the Ask bar off: no box, New message floats again; on: back.
        setAskBar(on: false, in: app)
        XCTAssertTrue(waitUntilGone(askField(in: app), timeout: 5), "the switch didn't hide the box")
        XCTAssertTrue(app.buttons["New message"].exists)
        capture("ask-7-hidden-from-settings", in: app)
        setAskBar(on: true, in: app)
        XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5))
    }

    // MARK: Helpers

    @MainActor
    private func askField(in app: XCUIApplication) -> XCUIElement {
        app.textFields["ask-field"].exists ? app.textFields["ask-field"] : app.textViews["ask-field"]
    }

    @MainActor
    private func linearRow(in app: XCUIApplication) -> XCUIElement {
        // "Linear, 6 messages, ENG-412 Sync stalls on large folders, …"
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Linear,", "ENG-412")).firstMatch
    }

    @MainActor
    private func setAskBar(on: Bool, in app: XCUIApplication) {
        app.buttons["Folders"].tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let toggle = app.switches["ask-bar-setting"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no ask box switch in Settings")
        XCTAssertEqual(toggle.label, "Show the Ask bar")
        if (toggle.value as? String == "1") != on {
            // The switch itself, not the row's label.
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        }
        XCTAssertEqual(toggle.value as? String, on ? "1" : "0")
        if !on { capture("ask-settings-switch-off", in: app) }
        app.buttons["Done"].tap()
        // The drawer closes on its own when Settings opens, or is closed here.
        if app.buttons["Settings"].isHittable { app.swipeLeft() }
    }

    @MainActor
    private func wait(for element: XCUIElement, label: String, timeout: TimeInterval) {
        let p = NSPredicate(format: "label CONTAINS %@", label)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: element)], timeout: timeout)
        XCTAssertEqual(result, .completed, "never showed \(label); showed \(element.label)")
    }

    @MainActor
    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: element)], timeout: timeout) == .completed
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}