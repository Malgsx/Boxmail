import XCTest

/// Feedback beside New message, sent to OpenCode on the Mac (demo, with -BoxMailFeedback), and an
/// Ask follow-up ("Yes.") understood from the exchange before it.
final class FeedbackFlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(feedback: Bool = true, askBar: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "ask", "-BoxMail.askBar", askBar ? "YES" : "NO"] + (feedback ? ["-BoxMailFeedback"] : []) + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        if askBar { XCTAssertTrue(askField(in: app).waitForExistence(timeout: 5)) }
        return app
    }

    @MainActor
    func testFeedbackFromTheButtonBesideNewMessage() {
        let app = launch()
        let button = app.buttons["feedback-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no Feedback button")
        let newMessage = app.buttons["New message"]
        XCTAssertTrue(newMessage.exists)
        XCTAssertLessThan(button.frame.maxX, newMessage.frame.minX + 1, "Feedback isn't beside New message")
        XCTAssertLessThan(askField(in: app).frame.maxX, button.frame.minX, "the Ask field runs under Feedback")
        XCTAssertLessThan(abs(button.frame.midY - newMessage.frame.midY), 12, "the two buttons aren't on one line")
        sleep(1)
        capture("feedback-1-dock", in: app)

        button.tap()
        let sheet = app.descendants(matching: .any)["feedback-sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "no Feedback sheet")
        XCTAssertTrue(app.staticTexts["Feedback"].exists)
        let text = feedbackText(in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the field doesn't have the keyboard")
        XCTAssertTrue(((text.value as? String) ?? "").isEmpty || (text.value as? String) == text.placeholderValue,
                      "the field didn't start empty: \(String(describing: text.value))")
        let include = app.switches["feedback-include"]
        XCTAssertTrue(include.exists)
        XCTAssertEqual(include.value as? String, "1", "the context switch isn't on by default")
        XCTAssertTrue(app.staticTexts["feedback-include-note"].label.contains("shares them with its AI model"))
        XCTAssertFalse(app.buttons["feedback-send"].isEnabled, "Send is offered with nothing written")
        sleep(1)
        capture("feedback-2-sheet-empty", in: app)

        text.typeText("The answer card covers the last row of the list. It should sit below it.")
        XCTAssertTrue(app.buttons["feedback-send"].isEnabled)
        capture("feedback-3-sheet-typed", in: app)

        app.buttons["feedback-send"].tap()
        XCTAssertTrue(waitUntilGone(sheet, timeout: 10), "the sheet stayed after sending")
        let notice = app.staticTexts["Feedback sent."]
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "no notice that it went")
        XCTAssertFalse(app.otherElements["ask-card"].exists, "feedback took over the Ask card")
        capture("feedback-4-sent-notice", in: app)

        // In the Ask window, as its own kind of exchange with the Mac's confirmation.
        let history = app.buttons["ask-history"]
        XCTAssertTrue(history.waitForExistence(timeout: 10), "no history button")
        history.tap()
        let sent = app.descendants(matching: .any)["ask-bubble-feedback-sent"]
        XCTAssertTrue(sent.waitForExistence(timeout: 10), "the window doesn't show the feedback as sent")
        XCTAssertTrue(sent.label.contains("Feedback sent.") && sent.label.contains("switch its agent to Build"), sent.label)
        XCTAssertTrue(app.descendants(matching: .any)["ask-bubble-feedback"].exists)
        sleep(1)
        capture("feedback-5-ask-window-confirmation", in: app)
    }

    @MainActor
    func testAFollowUpYesAndSendAsFeedback() {
        let app = launch()
        ask("What should I do with my Linear mail?", in: app)
        let said = app.staticTexts["ask-answer"]
        XCTAssertTrue(said.waitForExistence(timeout: 25), "no answer")
        XCTAssertTrue(said.label.contains("Want me to move them to Technology?"), said.label)
        let linear = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Linear")).firstMatch
        XCTAssertTrue(linear.exists, "the mail moved before the yes")

        // "Yes." alone: the Mac has the exchange before it and does what it proposed.
        ask("Yes.", in: app)
        let done = app.staticTexts.matching(NSPredicate(format: "identifier == 'ask-answer' AND label CONTAINS 'Moved'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 25), "the yes wasn't understood")
        XCTAssertTrue(done.label.hasPrefix("Moved 14 emails from Linear to Technology"), done.label)
        XCTAssertTrue(waitUntilGone(linear, timeout: 10), "the Linear mail stayed")

        app.buttons["ask-open"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["ask-thread"].waitForExistence(timeout: 5))
        let answers = app.descendants(matching: .any).matching(identifier: "ask-bubble-answer")
        XCTAssertGreaterThanOrEqual(answers.count, 2)
        sleep(1)
        capture("followup-1-yes-understood", in: app)

        // "Send as feedback" under the newest exchange: the sheet starts with it.
        let link = app.buttons["ask-send-as-feedback"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), "no Send as feedback")
        capture("feedback-6-send-as-feedback", in: app)
        link.tap()
        let text = feedbackText(in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5), "the sheet didn't open over the window")
        let start = (text.value as? String) ?? ""
        XCTAssertTrue(start.hasPrefix("About this ask:\nI asked: Yes.\nIt answered: Moved 14 emails"), start)
        XCTAssertTrue(app.buttons["ask-send-as-feedback-older"].exists, "older exchanges have no visible way to send them")
        sleep(1)
        capture("feedback-7-prefilled-from-the-window", in: app)
        app.buttons["feedback-cancel"].tap()
        XCTAssertTrue(waitUntilGone(text, timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ask-thread"].exists, "Cancel closed the Ask window too")
    }

    @MainActor
    func testAFailedSendSaysWhyKeepsTheWordsAndTryAgainSends() {
        let app = launch(extra: ["-BoxMailFeedbackFails"])
        app.buttons["feedback-button"].tap()
        let text = feedbackText(in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let words = "Search should find old mail too."
        text.typeText(words)
        app.buttons["feedback-send"].tap()
        let problem = app.staticTexts["feedback-problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 10), "no reason shown")
        XCTAssertTrue(problem.label.hasPrefix("Feedback not sent."), problem.label)
        XCTAssertTrue(problem.isHittable, "the reason isn't on screen")
        XCTAssertEqual(feedbackText(in: app).value as? String, words, "the words went")
        sleep(1)
        capture("feedback-8-failed-with-try-again", in: app)
        app.buttons["feedback-try-again"].tap()
        XCTAssertTrue(waitUntilGone(app.descendants(matching: .any)["feedback-sheet"], timeout: 10), "Try again didn't send")
        XCTAssertTrue(app.staticTexts["Feedback sent."].waitForExistence(timeout: 10))
    }

    @MainActor
    func testWhileSendingTheSheetStaysAndCancelIsOff() {
        let app = launch(extra: ["-BoxMailFeedbackSlow"])
        app.buttons["feedback-button"].tap()
        let text = feedbackText(in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText("Slow link test")
        app.buttons["feedback-send"].tap()
        let cancel = app.buttons["feedback-cancel"]
        XCTAssertTrue(cancel.exists)
        XCTAssertFalse(cancel.isEnabled, "Cancel works while it's being sent")
        capture("feedback-9-sending", in: app)
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.descendants(matching: .any)["feedback-sheet"].exists, "a swipe dismissed it while sending")
        XCTAssertTrue(waitUntilGone(app.descendants(matching: .any)["feedback-sheet"], timeout: 10))
        XCTAssertTrue(app.staticTexts["Feedback sent."].waitForExistence(timeout: 10))
    }

    @MainActor
    func testACancelledDraftComesBack() {
        let app = launch()
        app.buttons["feedback-button"].tap()
        let text = feedbackText(in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText("Half a thought")
        app.buttons["feedback-cancel"].tap()
        XCTAssertTrue(waitUntilGone(text, timeout: 5))
        app.buttons["feedback-button"].tap()
        XCTAssertTrue(feedbackText(in: app).waitForExistence(timeout: 5))
        XCTAssertEqual(feedbackText(in: app).value as? String, "Half a thought", "the draft was lost")
    }

    @MainActor
    func testFromSettingsWhenTheAskBarIsOff() {
        let app = launch(askBar: false)
        XCTAssertFalse(app.buttons["feedback-button"].exists, "the dock's button shows without the dock")
        app.buttons["Folders"].tap()
        app.buttons["Settings"].tap()
        let row = app.buttons["settings-feedback"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Send feedback in Settings")
        sleep(1)
        capture("feedback-10-settings-row", in: app)
        row.tap()
        XCTAssertTrue(feedbackText(in: app).waitForExistence(timeout: 8), "the sheet didn't open from Settings")
    }

    /// For the screenshots at a large accessibility text size (the dock and the sheet).
    @MainActor
    func testLargeText() {
        let app = launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let button = app.buttons["feedback-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        sleep(1)
        capture("feedback-large-1-dock", in: app)
        button.tap()
        XCTAssertTrue(feedbackText(in: app).waitForExistence(timeout: 5))
        sleep(1)
        capture("feedback-large-2-sheet", in: app)
    }

    @MainActor
    func testNoFeedbackInThePlainDemo() {
        let app = launch(feedback: false)
        XCTAssertTrue(app.buttons["New message"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["feedback-button"].exists, "feedback offered with no Mac to take it")
    }

    // MARK: Helpers

    @MainActor
    private func ask(_ words: String, in app: XCUIApplication) {
        let field = askField(in: app)
        XCTAssertTrue(waitUntilEnabled(field, timeout: 30), "the field stayed off")
        field.tap()
        field.typeText(words)
        let send = app.buttons["ask-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
    }

    @MainActor
    private func feedbackText(in app: XCUIApplication) -> XCUIElement {
        app.textViews["feedback-text"].exists ? app.textViews["feedback-text"] : app.textFields["feedback-text"]
    }

    @MainActor
    private func askField(in app: XCUIApplication) -> XCUIElement {
        app.textFields["ask-field"].exists ? app.textFields["ask-field"] : app.textViews["ask-field"]
    }

    @MainActor
    private func waitUntilGone(_ e: XCUIElement, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
    }

    @MainActor
    private func waitUntilEnabled(_ e: XCUIElement, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "exists == true AND enabled == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}