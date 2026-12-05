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

    /// While selecting, the box sits under the selection's actions (New message stays hidden), and
    /// Settings can hide it.
    @MainActor
    func testUnderTheSelectionAndHiddenFromSettings() {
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

        // Selecting: the actions, and the box under them; no New message, no icon-only Ask.
        startSelecting("Marcus Bell, Lunch?", in: app)
        let archive = app.buttons["archive-selection"]
        XCTAssertTrue(askField(in: app).exists, "no Ask field while selecting")
        XCTAssertFalse(app.buttons["New message"].exists, "New message shows while selecting")
        XCTAssertFalse(app.buttons["ask-selection"].exists, "the icon-only Ask button is still there")
        XCTAssertGreaterThan(askField(in: app).frame.minY, archive.frame.maxY, "the field isn't under the actions")
        capture("ask-6-field-under-the-selection", in: app)
        app.buttons["cancel-selection"].tap()
        XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["New message"].waitForExistence(timeout: 5), "New message didn't come back after selecting")

        // Settings › Show the Ask bar off: no box, New message floats again; on: back.
        setAskBar(on: false, in: app)
        XCTAssertTrue(waitUntilGone(askField(in: app), timeout: 5), "the switch didn't hide the box")
        XCTAssertTrue(app.buttons["New message"].exists)
        capture("ask-7-hidden-from-settings", in: app)
        setAskBar(on: true, in: app)
        XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5))
    }

    /// The answer card opens the Ask window: the exchange as a conversation, another request sent
    /// from it (with the list under it as its screen), both kept, and the history opener after.
    @MainActor
    func testTheAskWindow() {
        let app = launchAsk()
        let field = askField(in: app)
        XCTAssertFalse(app.buttons["ask-history"].exists, "a history opener with no history")
        field.tap()
        field.typeText(request)
        app.buttons["ask-send"].tap()
        XCTAssertTrue(app.staticTexts["ask-answer"].waitForExistence(timeout: 25), "no answer")
        XCTAssertTrue(app.buttons["ask-open"].exists, "the card doesn't say it opens")

        // Tapping the card (not its controls) opens the window.
        app.staticTexts["ask-answer"].tap()
        let window = app.descendants(matching: .any)["ask-thread"]
        XCTAssertTrue(window.waitForExistence(timeout: 5), "the card didn't open the window")
        XCTAssertTrue(app.staticTexts["Ask"].exists)
        XCTAssertEqual(bubbles("ask-bubble-request", in: app).count, 1)
        XCTAssertEqual(bubbles("ask-bubble-answer", in: app).count, 1)
        XCTAssertTrue(bubbles("ask-bubble-answer", in: app).firstMatch.label.contains(answer))
        capture("window-1-one-exchange", in: app)

        // Another request from inside the window: about the list under it.
        let inner = app.textFields["ask-thread-field"].exists ? app.textFields["ask-thread-field"] : app.textViews["ask-thread-field"]
        XCTAssertTrue(inner.exists, "no Ask field in the window")
        inner.tap()
        inner.typeText("Move the emails on this screen to Technology")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(inner.frame.maxY, keyboard.frame.minY + 1, "the keyboard covers the window's field")
        capture("window-4-with-keyboard", in: app)
        app.buttons["ask-thread-send"].tap()
        let pending = app.descendants(matching: .any)["ask-bubble-pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 5), "no pending reply for the new request")
        if app.keyboards.firstMatch.exists { window.swipeDown(velocity: .slow) }
        wait(for: pending, label: "Working", timeout: 10)
        XCTAssertEqual(bubbles("ask-bubble-request", in: app).count, 2)
        capture("window-3-working", in: app)
        let second = bubbles("ask-bubble-answer", in: app).element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 20), "the second answer never came")
        XCTAssertTrue(second.label.contains("on this screen to Technology"), second.label)
        XCTAssertFalse(pending.exists, "the pending reply stayed beside the answer")
        capture("window-2-two-exchanges", in: app)

        // Closed: the card shows the latest; put away, the history opener brings both back.
        app.buttons["ask-thread-done"].tap()
        XCTAssertTrue(waitUntilGone(window, timeout: 5))
        XCTAssertTrue(app.staticTexts["ask-answer"].label.contains("on this screen"), "the card isn't the latest")
        app.buttons["ask-dismiss"].tap()
        let opener = app.buttons["ask-history"]
        XCTAssertTrue(opener.waitForExistence(timeout: 5), "no history opener once the card is away")
        capture("window-5-history-opener", in: app)
        opener.tap()
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertEqual(bubbles("ask-bubble-request", in: app).count, 2)
        XCTAssertEqual(bubbles("ask-bubble-answer", in: app).count, 2)
        capture("window-6-reopened-from-history", in: app)

        // A tap on the conversation puts the window's keyboard away; the words stay.
        let again = app.textFields["ask-thread-field"].exists ? app.textFields["ask-thread-field"] : app.textViews["ask-thread-field"]
        again.tap()
        again.typeText("And the Figma ones")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        bubbles("ask-bubble-request", in: app).firstMatch.tap()
        XCTAssertTrue(waitUntilGone(app.keyboards.firstMatch, timeout: 5), "tapping the conversation left the keyboard up")
        XCTAssertEqual(again.value as? String, "And the Figma ones")
    }

    /// With the keyboard up, a tap or a drag above the field only puts it away: the row under the
    /// finger doesn't open, and the words stay in the field.
    @MainActor
    func testTappingOutsidePutsTheKeyboardAway() {
        let app = launchAsk()
        let field = askField(in: app)
        let keyboard = app.keyboards.firstMatch
        // A row that stays in view above the keyboard (the test mustn't scroll to reach it).
        let lunch = row("Sasha Ellis, Sunday afternoon", in: app)

        field.tap()
        field.typeText("Draft words")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        capture("keyboard-1-up", in: app)
        lunch.tap()
        XCTAssertTrue(waitUntilGone(keyboard, timeout: 5), "a tap on a row left the keyboard up")
        XCTAssertFalse(app.buttons["Back"].exists, "the first tap opened the row as well")
        XCTAssertEqual(askField(in: app).value as? String, "Draft words", "the words went")
        capture("keyboard-2-tap-on-a-row-only-dismissed", in: app)
        // The next tap opens it as usual.
        lunch.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "the row didn't open after the keyboard went")
        app.buttons["Back"].tap()

        // The header too.
        askField(in: app).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.staticTexts["All inboxes"].tap()
        XCTAssertTrue(waitUntilGone(keyboard, timeout: 5), "a tap on the header left the keyboard up")

        // And dragging the list.
        askField(in: app).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        lunch.swipeDown(velocity: .slow)
        XCTAssertTrue(waitUntilGone(keyboard, timeout: 5), "dragging the list left the keyboard up")
        XCTAssertEqual(askField(in: app).value as? String, "Draft words")
    }

    /// "On this screen" means the rows on screen: the demo's Mac files the Work ones on screen.
    @MainActor
    func testMoveTheEmailsOnThisScreen() {
        let app = launchAsk()
        let work = row("Marcus Bell, Lunch?", in: app)
        let family = row("Sasha Ellis, Sunday afternoon", in: app)
        XCTAssertTrue(work.waitForExistence(timeout: 5) && family.exists)
        capture("context-1-before", in: app)
        let field = askField(in: app)
        field.tap()
        field.typeText("Move the emails on this screen to Technology")
        app.buttons["ask-send"].tap()
        let said = app.staticTexts["ask-answer"]
        XCTAssertTrue(said.waitForExistence(timeout: 25))
        XCTAssertTrue(said.label.hasPrefix("Moved ") && said.label.contains("on this screen to Technology"), said.label)
        XCTAssertTrue(waitUntilGone(work, timeout: 10), "a Work row on screen wasn't moved")
        XCTAssertTrue(waitUntilGone(linearRow(in: app), timeout: 5))
        XCTAssertTrue(family.exists, "a Family row (no Technology folder) moved")
        capture("context-2-after", in: app)
    }

    /// Minimized to the pill: working, the answer signalled, the list scrolled under it, back.
    @MainActor
    func testMinimizedPill() {
        let app = launchAsk()
        let field = askField(in: app)
        field.tap()
        field.typeText(request)
        app.buttons["ask-send"].tap()
        let minimize = app.buttons["ask-minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        minimize.tap()
        let small = app.buttons["ask-minimized"]
        XCTAssertTrue(small.waitForExistence(timeout: 5), "nothing minimized")
        XCTAssertFalse(app.otherElements["ask-card"].exists)
        XCTAssertTrue(small.label.contains("Waiting") || small.label.contains("Working"), small.label)
        sleep(4)
        capture("min-pill-working", in: app)
        let arrived = NSPredicate(format: "label BEGINSWITH %@", "Answer from your Mac")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: arrived, object: small)], timeout: 20), .completed,
                       "the minimized form never said the answer came: \(small.label)")
        XCTAssertTrue(small.label.contains(answer))
        capture("min-pill-answered", in: app)
        app.swipeUp(velocity: .slow)
        sleep(1)
        XCTAssertTrue(small.exists, "the minimized form went when the list scrolled")
        capture("min-pill-scrolled", in: app)
        small.tap()
        XCTAssertTrue(app.staticTexts["ask-answer"].waitForExistence(timeout: 5), "tapping it didn't bring the card back")
    }

    /// A request from the field under the selection goes with the selected rows; a tap above
    /// the keyboard only puts it away (the selection stays); once the Mac has the request,
    /// selecting ends and the card shows.
    @MainActor
    func testAskAboutTheSelection() {
        let app = launchAsk()
        startSelecting("Marcus Bell, Lunch?", in: app)
        row("Priya Raman, Q1 planning", in: app).tap()
        XCTAssertEqual(app.staticTexts["selection-count"].label, "2 selected")
        let field = askField(in: app)
        field.tap()
        field.typeText("Move these to Technology")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY + 1, "the keyboard covers the field")
        capture("ask-8-typing-under-the-selection", in: app)
        // A tap on a row only dismisses the keyboard: the selection doesn't change.
        row("Sasha Ellis, Sunday afternoon", in: app).tap()
        XCTAssertTrue(waitUntilGone(app.keyboards.firstMatch, timeout: 5))
        XCTAssertEqual(app.staticTexts["selection-count"].label, "2 selected", "the tap changed the selection")
        XCTAssertEqual(askField(in: app).value as? String, "Move these to Technology")
        app.buttons["ask-send"].tap()
        XCTAssertTrue(waitUntilGone(app.staticTexts["selection-count"], timeout: 5), "selecting didn't end once the Mac had it")
        XCTAssertTrue(app.otherElements["ask-card"].waitForExistence(timeout: 5), "no card for the request")
        let said = app.staticTexts["ask-answer"]
        XCTAssertTrue(said.waitForExistence(timeout: 25))
        XCTAssertTrue(said.label.contains("Moved 2 conversations"), said.label)
        capture("ask-9-answer-about-the-selection", in: app)
    }

    @MainActor
    private func startSelecting(_ label: String, in app: XCUIApplication) {
        let r = row(label, in: app)
        XCTAssertTrue(r.waitForExistence(timeout: 5))
        r.press(forDuration: 1.2)
        let select = app.buttons["select-conversation"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        XCTAssertTrue(app.buttons["archive-selection"].waitForExistence(timeout: 5))
    }

    // MARK: Helpers

    @MainActor
    private func launchAsk(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "ask", "-BoxMail.askBar", "YES"] + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func bubbles(_ id: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: id)
    }

    @MainActor
    private func row(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }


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