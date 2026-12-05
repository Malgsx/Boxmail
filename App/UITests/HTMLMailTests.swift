import XCTest

/// Formatted mail in the reader (demo mail, -BoxMailDemo, no Mac and no network): the HTML is
/// shown in a web view, "Show plain text" gives readable words, a designed newsletter offers
/// "Show images", and a tapped link asks first and goes nowhere until the person says.
final class HTMLMailTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // The formatted reader: the classic style (in the default thread style a short HTML
        // message is a bubble of its text, with the formatted one a tap away).
        app.launchArguments = ["-BoxMailDemo", "-BoxMail.threadStyle", "NO"]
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
    private func open(_ app: XCUIApplication, rowContaining text: String) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "row \(text) missing")
        row.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "conversation did not open")
    }

    @MainActor
    private func webText(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// The HTML-only shipping notice: rendered, then as plain text, then formatted again.
    @MainActor
    func testHTMLMessageRendersAndShowsPlainText() {
        let app = launch()
        open(app, rowContaining: "Shipped: your Pinecone Books order")
        let web = app.webViews["message-html"]
        XCTAssertTrue(web.waitForExistence(timeout: 10), "no web view for the HTML message")
        XCTAssertTrue(webText(app, "Your Pinecone Books order has shipped").waitForExistence(timeout: 10), "the HTML didn't render")
        // A tracking pixel only, so nothing to show: no images line.
        XCTAssertFalse(app.buttons["Show images"].exists)
        sleep(1)
        shot(app, "html-1-rendered-email")

        app.buttons["Message actions"].tap()
        let plain = app.buttons["Show plain text"]
        XCTAssertTrue(plain.waitForExistence(timeout: 3), "no Show plain text in the message's menu")
        plain.tap()
        XCTAssertTrue(waitGone(web, 5), "the web view stayed after Show plain text")
        let words = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "It should arrive Friday, 5 December.")).firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 5), "the plain text isn't readable words")
        let markup = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@", "<", "&nbsp;", "{"))
        XCTAssertEqual(markup.count, 0, "markup in the plain text")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "on its way")).firstMatch.exists, "the hidden preheader showed")
        shot(app, "html-2-plain-text")

        app.buttons["Message actions"].tap()
        let formatted = app.buttons["Show formatted message"]
        XCTAssertTrue(formatted.waitForExistence(timeout: 3), "no way back to the formatted message")
        formatted.tap()
        XCTAssertTrue(app.webViews["message-html"].waitForExistence(timeout: 10), "the formatted message didn't come back")
    }

    /// The designed newsletter: its remote picture waits for "Show images".
    @MainActor
    func testNewsletterOffersShowImages() {
        let app = launch()
        let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Other")).firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 5), "no Other tab")
        other.tap()
        open(app, rowContaining: "This week in Northwind")
        XCTAssertTrue(app.webViews["message-html"].waitForExistence(timeout: 10), "no web view for the newsletter")
        XCTAssertTrue(webText(app, "Hello from a rainy week").waitForExistence(timeout: 10), "the newsletter didn't render")
        let show = app.buttons["Show images"]
        XCTAssertTrue(show.waitForExistence(timeout: 5), "Show images isn't offered")
        XCTAssertTrue(app.staticTexts["1 image hidden"].exists, "the images line doesn't say what's hidden")
        sleep(1)
        shot(app, "html-3-newsletter-images-hidden")
        show.tap()
        XCTAssertTrue(waitGone(show, 5), "Show images stayed after showing them")
        XCTAssertTrue(app.webViews["message-html"].waitForExistence(timeout: 10))
    }

    /// A link asks first, says where it really goes, and nothing opens on Cancel.
    @MainActor
    func testTappingALinkAsksFirstAndGoesNowhere() {
        let app = launch()
        open(app, rowContaining: "Shipped: your Pinecone Books order")
        XCTAssertTrue(app.webViews["message-html"].waitForExistence(timeout: 10))
        let link = app.webViews.links["Track your parcel"]
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the link isn't in the rendered message")
        link.tap()
        let alert = app.alerts["Open this link?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "no confirmation before opening a link")
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "It goes to parcelpath.example.")).firstMatch.exists,
                      "the confirmation doesn't show the real destination")
        shot(app, "html-4-link-confirmation")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(waitGone(alert, 5))
        // Still here: nothing navigated, inside the view or out to Safari.
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertNotEqual(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").state, .runningForeground)
        XCTAssertTrue(app.webViews["message-html"].exists)
        XCTAssertTrue(webText(app, "Your Pinecone Books order has shipped").exists, "the message navigated away")
    }

    @MainActor
    private func waitGone(_ e: XCUIElement, _ t: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)
        return XCTWaiter.wait(for: [gone], timeout: t) == .completed
    }
}
