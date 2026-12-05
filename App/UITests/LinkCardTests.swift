import XCTest

/// Link cards in the thread (demo mail; the card's title and picture come from the linked site).
final class LinkCardTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testCardForALinkAndNoneForASignature() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "links"]
        app.launch()
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))

        // A link to a page, above a signature: one card, the signature left out of the bubble.
        open("The tablet for the team", in: app)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Link:")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "no card for the link in the message")
        // (The bubble's own element carries the identifier too: cards are the ones labelled "Link:".)
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Link:")).allElementsBoundByIndex
        XCTAssertEqual(cards.count, 1, "expected one card, got \(cards.map(\.label))")
        XCTAssertFalse(cards.contains { $0.label.contains("social.example") }, "the signature's link got a card too")
        XCTAssertTrue(card.label.contains("apple.com"), card.label)
        let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "This is the one I'd order")).firstMatch
        XCTAssertTrue(bubble.exists)
        XCTAssertFalse(bubble.label.contains("Business Analyst"), "the signature is in the bubble")
        XCTAssertFalse(bubble.label.contains("<tel:"))
        // The card fills in from the site: wait for a title other than the bare host.
        let titled = NSPredicate(format: "label CONTAINS[c] %@", "iPad")
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: titled, object: card)], timeout: 25)
        capture("links-1-card-for-the-link-signature-left-out", in: app)

        // Tapping the card leaves the app for the browser.
        card.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20), "the card didn't open the browser")
        capture("links-2-card-opened-the-browser", in: safari)
        app.activate()
        // Back once the app is in front again (a tap during the switch back can be lost).
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let back = app.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        let gone = NSPredicate(format: "exists == false")
        if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: back)], timeout: 3) != .completed, back.exists {
            back.tap()
        }
        XCTAssertTrue(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: back)], timeout: 5) == .completed,
                      "the conversation didn't close")

        // A message that is a signature alone: shown tidied, with no card for its profile link.
        open("hi", in: app)
        let sig = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Business Analyst")).firstMatch
        XCTAssertTrue(sig.waitForExistence(timeout: 10))
        XCTAssertFalse(sig.label.contains("<tel:"), sig.label)
        XCTAssertFalse(sig.label.contains("<mailto:"), sig.label)
        XCTAssertFalse(sig.label.contains("<http"), sig.label)
        sleep(3)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Link:")).count, 0, "a signature's link got a card")
        capture("links-3-signature-alone-tidied-no-card", in: app)
    }

    @MainActor
    private func open(_ subject: String, in app: XCUIApplication) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Riley Stone, \(subject)")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no row for \(subject)")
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
