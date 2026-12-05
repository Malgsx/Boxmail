import XCTest

/// Newest on top, and a clean reply (demo mail, -BoxMailDemo): a conversation opens with its
/// newest message first at the top; Reply starts in an empty message, keyboard up, with the
/// quoted original under it; a saved reply draft reopens with the person's words above the quote.
final class ReplyLayoutTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"] + extraArguments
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
    private func openPip(_ app: XCUIApplication) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Pip's party on Saturday")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Pip's party row missing")
        row.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "conversation did not open")
    }

    @MainActor
    private func waitFocus(_ e: XCUIElement, _ seconds: TimeInterval) -> Bool {
        let p = NSPredicate(format: "hasKeyboardFocus == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: seconds) == .completed
    }

    /// The default style, the conversation as a thread: oldest first, the newest last and on
    /// screen, the reply line under it.
    @MainActor
    func testTheDefaultThreadEndsWithTheNewestAboveTheReplyLine() {
        let app = launch()
        openPip(app)
        let newest = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Perfect. The party starts at 4")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 5), "the newest message isn't shown")
        let mine = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Me,")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 5), "the person's own reply isn't a bubble")
        XCTAssertLessThan(mine.frame.minY, newest.frame.minY, "the thread isn't oldest first")
        XCTAssertTrue(newest.isHittable, "the thread didn't open at its newest message")
        let field = app.textFields["thread-reply-text"].exists ? app.textFields["thread-reply-text"] : app.textViews["thread-reply-text"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no reply line")
        XCTAssertLessThan(newest.frame.minY, field.frame.minY, "the reply line isn't under the newest message")
        sleep(1)
        shot(app, "reply-0-default-thread")
    }

    /// The classic style (Settings › Conversations as threads off): newest on top.
    @MainActor
    func testNewestMessageIsFirstAndTheViewStartsAtTheTop() {
        let app = launch(extraArguments: ["-BoxMail.threadStyle", "NO"])
        openPip(app)
        let newest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Perfect. The party starts at 4")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 5), "the newest message isn't open")
        // The earlier ones fold below it: "me" (the reply) and Sasha's first.
        let mine = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "me,")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 5), "the earlier message isn't folded below")
        XCTAssertLessThan(newest.frame.minY, mine.frame.minY, "the newest message isn't first")
        // At the top: the subject shows under the band, not scrolled away.
        let subject = app.staticTexts["Pip's party on Saturday"]
        XCTAssertTrue(subject.exists && subject.isHittable, "the view didn't start at the top")
        XCTAssertLessThan(subject.frame.minY, newest.frame.minY)
        sleep(1)
        shot(app, "reply-1-newest-on-top")
    }

    /// The composer's reply (the classic style's Reply button; the thread style replies in place).
    @MainActor
    func testReplyStartsEmptyAndFocusedAboveTheQuote() {
        let app = launch(extraArguments: ["-BoxMail.threadStyle", "NO"])
        openPip(app)
        let reply = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reply to")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        let message = app.textViews["compose-body"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), "the composer's message field is missing")
        XCTAssertTrue(waitFocus(message, 5), "the message field doesn't have the keyboard")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        XCTAssertEqual((message.value as? String) ?? "", "", "the message field isn't empty")
        let quote = app.textViews["compose-quote"]
        XCTAssertTrue(quote.exists, "the quoted original isn't shown")
        let quoted = (quote.value as? String) ?? ""
        XCTAssertTrue(quoted.hasPrefix("On ") && quoted.contains(" wrote:\n> Perfect. The party starts at 4"), "the quote isn't the original: \(quoted)")
        XCTAssertLessThan(message.frame.minY, quote.frame.minY, "the message isn't above the quote")
        sleep(1)
        shot(app, "reply-2-composer-clean")
        message.typeText("We'll be there at 3:30.")
        XCTAssertEqual(message.value as? String, "We'll be there at 3:30.")
        XCTAssertEqual(quote.value as? String, quoted, "typing went into the quote")
        shot(app, "reply-3-composer-typed")
        app.buttons["Cancel"].tap()
        let discard = app.buttons["Discard draft"]
        if discard.waitForExistence(timeout: 3) { discard.tap() }
    }

    @MainActor
    func testASavedReplyDraftReopensWithItsWordsAboveTheQuote() {
        let app = launch()
        app.buttons["Folders"].tap()
        let drafts = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Drafts")).firstMatch
        XCTAssertTrue(drafts.waitForExistence(timeout: 5), "no Drafts in the drawer")
        drafts.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Re: Saturday?")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved reply isn't in Drafts")
        row.tap()
        let message = app.textViews["compose-body"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFocus(message, 5), "the message field doesn't have the keyboard")
        XCTAssertEqual(message.value as? String, "10:30 is fine. I'll", "the person's words aren't the message")
        let quote = app.textViews["compose-quote"]
        XCTAssertTrue(quote.exists)
        let quoted = (quote.value as? String) ?? ""
        XCTAssertTrue(quoted.hasPrefix("On ") && quoted.contains("Ana Duarte <") && quoted.contains("\n> Actually the forecast"),
                      "the quote isn't apart: \(quoted)")
        XCTAssertLessThan(message.frame.minY, quote.frame.minY)
        // Typing goes on at the end of their words, not the quote's.
        message.typeText(" bring coffee")
        XCTAssertEqual(message.value as? String, "10:30 is fine. I'll bring coffee")
        XCTAssertEqual(quote.value as? String, quoted)
        sleep(1)
        shot(app, "reply-4-saved-draft-reopened")
    }
}
