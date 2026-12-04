import XCTest

/// The conversation as a message thread, and a reply written in it (demo mail only).
final class ThreadReplyTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testReplyFromTheThread() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Marcus Bell, Lunch?")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()

        let field = app.textFields["thread-reply-text"].exists ? app.textFields["thread-reply-text"] : app.textViews["thread-reply-text"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the thread has no reply line")
        let send = app.buttons["thread-reply-send"]
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled, "Send is offered with nothing written")
        capture("thread-1-conversation-as-bubbles", in: app)

        field.tap()
        let words = "Thai works for me. Noon?"
        field.typeText(words)
        XCTAssertTrue(send.isEnabled)
        capture("thread-2-reply-typed-in-the-thread", in: app)
        send.tap()

        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10), "no Sending notice with Undo")
        XCTAssertFalse(app.staticTexts["Reply"].exists, "the composer sheet opened")
        capture("thread-3-sending-with-undo", in: app)

        // After the hold the reply is in the thread as the person's own bubble.
        let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 30), "the reply never showed in the thread")
        XCTAssertTrue(bubble.label.hasPrefix("Me"), "the reply isn't shown as the person's own: \(bubble.label)")
        capture("thread-4-reply-in-the-thread", in: app)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
