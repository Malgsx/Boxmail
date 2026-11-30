import XCTest

/// The list's gesture work: swipe left for a red Delete with Undo, a read-only account that
/// keeps its mail and says why, a full swipe, and the long press's preview with its menu.
/// Demo mail only (-BoxMailDemo), so there is no Mac and no network.
final class SwipeAndPreviewTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 10), "did not land in All inboxes")
        return app
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    private func row(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    func testSwipeLeftDeletesWithUndo() {
        let app = launch()
        let lunch = row(app, containing: "Marcus Bell, Lunch?")
        XCTAssertTrue(lunch.waitForExistence(timeout: 5), "Marcus Bell row missing")

        // Swipe left: a red trash can beside the row, with Done after it.
        lunch.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "swipe left did not offer Delete")
        XCTAssertTrue(app.buttons["Done"].exists, "swipe left did not offer Done")
        shot(app, "1-swipe-left-delete")

        // Tapping it takes the row and the notice offers Undo.
        delete.tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo after Delete")
        XCTAssertTrue(waitGone(lunch, 5), "row did not leave after Delete")
        shot(app, "2-deleted-with-undo")

        undo.tap()
        XCTAssertTrue(lunch.waitForExistence(timeout: 5), "row did not come back after Undo")
        shot(app, "3-after-undo")
    }

    @MainActor
    func testAFullSwipeDeletes() {
        let app = launch()
        let sasha = row(app, containing: "Sasha Ellis, Sunday afternoon")
        XCTAssertTrue(sasha.waitForExistence(timeout: 5), "Sasha row missing")
        shot(app, "4-before-full-swipe")

        // All the way across: no tap, the row goes and Undo is offered.
        let start = sasha.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        let end = sasha.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "a full swipe did not delete")
        XCTAssertTrue(waitGone(sasha, 5), "row did not leave after a full swipe")
        shot(app, "5-full-swipe-deleted")
    }

    @MainActor
    func testReadOnlyRowKeepsItsMailAndSaysWhy() {
        let app = launch()
        // Personal is the demo's read-only IMAP account.
        let harbor = row(app, containing: "Harbor Coffee Co., Order 75707")
        XCTAssertTrue(harbor.waitForExistence(timeout: 5), "read-only row missing")

        harbor.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "read-only row offered no swipe actions")
        shot(app, "6-readonly-swipe-left")

        delete.tap()
        let sentence = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "can read this account's mail but not change it"))
            .firstMatch
        XCTAssertTrue(sentence.waitForExistence(timeout: 5), "no read-only notice")
        XCTAssertTrue(harbor.exists, "a read-only row left the list")
        XCTAssertFalse(app.buttons["Undo"].exists, "a read-only refusal offered Undo")
        shot(app, "7-readonly-notice")
    }

    @MainActor
    func testLongPressPreviewsAndOpens() {
        let app = launch()
        let pip = row(app, containing: "Pip's party on Saturday")
        XCTAssertTrue(pip.waitForExistence(timeout: 5), "Pip's party row missing")

        pip.press(forDuration: 1.2)
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), "long press showed no menu with Open")
        XCTAssertTrue(app.buttons["Delete"].exists, "the menu has no Delete")
        // The preview reads the newest message through the Mac; it never marks it read.
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Come round the side gate")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5), "the preview did not show the newest message")
        shot(app, "8-long-press-preview")

        open.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "Open did not open the conversation")
        XCTAssertTrue(app.staticTexts["Pip's party on Saturday"].waitForExistence(timeout: 5), "the conversation's subject is missing")
        shot(app, "9-opened-from-preview")
    }

    private func waitGone(_ e: XCUIElement, _ t: TimeInterval) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: t) == .completed
    }
}
