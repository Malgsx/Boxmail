import XCTest

/// The first on-simulator check: demo mail, open a conversation, back, swipe to Mark done, Undo.
final class DemoFlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testOpenBackMarkDoneUndo() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()

        // Lands in All inboxes, not Connect to your Mac.
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10), "did not land in All inboxes")
        XCTAssertFalse(app.staticTexts["Connect to your Mac"].exists)
        shot(app, "1-all-inboxes")

        // Open a conversation, then go back.
        let lunch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Marcus Bell, Lunch?")).firstMatch
        XCTAssertTrue(lunch.waitForExistence(timeout: 5), "Marcus Bell row missing")
        lunch.tap()
        let back = app.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5), "conversation did not open")
        XCTAssertTrue(app.staticTexts["Lunch?"].waitForExistence(timeout: 5), "conversation subject missing")
        shot(app, "2-conversation")
        back.tap()
        XCTAssertTrue(lunch.waitForExistence(timeout: 5), "back did not return to the list")

        // Swipe to Mark done: the row leaves and the notice offers Undo.
        lunch.swipeLeft()
        let done = app.buttons["Done"]
        if done.waitForExistence(timeout: 2) { done.tap() }
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo notice after Mark done")
        XCTAssertTrue(waitGone(lunch, 5), "row did not leave the list")
        shot(app, "3-marked-done")

        // Undo brings the row back.
        undo.tap()
        XCTAssertTrue(lunch.waitForExistence(timeout: 5), "row did not come back after Undo")
        shot(app, "4-after-undo")
    }

    /// Two accounts that can send: New message asks which, and the draft is from the one chosen.
    @MainActor
    func testNewMessageAsksWhichAccountToSendFrom() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "twoSenders"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10), "did not land in All inboxes")

        app.buttons["New message"].tap()
        // The action sheet lists each choice twice in its tree: either will do.
        let family = app.buttons["Family · jordan@cloudbox.example"].firstMatch
        XCTAssertTrue(family.waitForExistence(timeout: 5), "no Send from choice")
        XCTAssertTrue(app.buttons["Work · jordan@northwind.example"].firstMatch.exists, "Work isn't offered")
        shot(app, "1-send-from")
        family.tap()

        // With two senders the From line is a menu of them.
        let from = app.buttons["compose-from"]
        XCTAssertTrue(from.waitForExistence(timeout: 5), "no From line")
        XCTAssertEqual(from.label, "From Family, jordan@cloudbox.example", "the draft isn't from Family")
        shot(app, "2-compose-from-family")

        // Change the sender inside the composer: what was typed stays.
        let subject = app.textFields["Subject"]
        subject.tap(); subject.typeText("Hello from the other account")
        from.tap()
        let work = app.buttons["from-work"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 5), "the From menu doesn't list Work")
        shot(app, "3-from-menu")
        work.tap()
        let changed = NSPredicate(format: "label == %@", "From Work, jordan@northwind.example")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: changed, object: from)], timeout: 8), .completed, "the sender didn't change to Work")
        XCTAssertEqual(app.textFields["Subject"].value as? String, "Hello from the other account", "the subject was lost")
        shot(app, "4-compose-from-work")
    }

    /// Pulling from the left edge goes back from a conversation; the long-press menu offers
    /// Reply all and Forward.
    @MainActor
    func testEdgePullGoesBackAndTheMenuForwards() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10))
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sasha, me")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "conversation did not open")
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: app.buttons["Back"])], timeout: 5), .completed, "the edge pull did not go back")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "not back on the list")
        shot(app, "edge-pull-back-to-list")

        // A pull that starts in the middle of the screen is not a way back.
        row.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)))
        XCTAssertTrue(app.buttons["Back"].exists, "a pull from mid-screen went back")

        // More: Reply, Reply all, Forward.
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Reply all"].waitForExistence(timeout: 5), "no Reply all in More")
        XCTAssertTrue(app.buttons["Forward"].firstMatch.exists, "no Forward in More")
        shot(app, "more-menu")
        app.buttons["Reply all"].tap()
        XCTAssertTrue(app.staticTexts["Reply"].waitForExistence(timeout: 5), "Reply all did not open the composer")
        shot(app, "reply-all-composer")
    }

    /// The demo alone: New message opens the composer from Work, nothing asked.
    @MainActor
    func testNewMessageInTheDemoDoesNotAsk() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10), "did not land in All inboxes")
        app.buttons["New message"].tap()
        XCTAssertTrue(app.staticTexts["From Work, jordan@northwind.example"].waitForExistence(timeout: 5), "composer not from Work")
        XCTAssertFalse(app.buttons["Family · jordan@cloudbox.example"].exists)
    }

    private func waitGone(_ e: XCUIElement, _ t: TimeInterval) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: t) == .completed
    }
}
