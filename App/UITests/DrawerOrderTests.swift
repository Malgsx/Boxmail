import XCTest

/// The drawer's rows, reordered with a long press and a drag (demo mail: Work's folders are
/// Clients, Receipts, Travel).
final class DrawerOrderTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testDragAFolderAboveAnotherItStaysAndATapStillOpens() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "-BoxMailResetDrawerOrder"]
        app.launch()
        openDrawer(app)
        let clients = folder("work/clients", in: app)
        let travel = folder("work/travel", in: app)
        XCTAssertTrue(clients.waitForExistence(timeout: 5) && travel.exists, "no Work folders in the drawer")
        XCTAssertLessThan(clients.frame.minY, travel.frame.minY)
        capture("drawer-1-before", in: app)

        // Long press Travel, drag it onto Clients, hold a moment, let go.
        XCTContext.runActivity(named: String(format: "DRAG-START %.3f", Date().timeIntervalSince1970)) { _ in }
        travel.press(forDuration: 1.5, thenDragTo: clients, withVelocity: .slow, thenHoldForDuration: 0.8)
        sleep(1)
        XCTAssertLessThan(travel.frame.minY, clients.frame.minY, "Travel didn't move above Clients")
        XCTAssertLessThan(clients.frame.minY, folder("work/receipts", in: app).frame.minY, "the others didn't keep their order")
        // The system rows and accounts are untouched.
        XCTAssertLessThan(row("allInboxes", in: app).frame.minY, row("starred", in: app).frame.minY)
        capture("drawer-3-after", in: app)

        // A plain tap still opens a folder.
        folder("work/receipts", in: app).tap()
        XCTAssertTrue(app.staticTexts["Receipts"].waitForExistence(timeout: 5), "a tap didn't open the folder")

        // A relaunch keeps the order.
        app.terminate()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        openDrawer(app)
        XCTAssertTrue(folder("work/travel", in: app).waitForExistence(timeout: 5))
        XCTAssertLessThan(folder("work/travel", in: app).frame.minY, folder("work/clients", in: app).frame.minY,
                          "the order didn't last past a relaunch")
        capture("drawer-4-after-relaunch", in: app)
    }

    /// A row can't leave its group: a folder dragged onto a system row stays among the folders.
    @MainActor
    func testAFolderCannotLeaveItsGroup() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "-BoxMailResetDrawerOrder"]
        app.launch()
        openDrawer(app)
        let travel = folder("work/travel", in: app)
        XCTAssertTrue(travel.waitForExistence(timeout: 5))
        let starred = row("starred", in: app)
        travel.press(forDuration: 1.5, thenDragTo: starred, withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(1)
        XCTAssertGreaterThan(travel.frame.minY, row("trash", in: app).frame.minY, "a folder went among the system rows")
        XCTAssertLessThan(row("allInboxes", in: app).frame.minY, starred.frame.minY)
    }

    /// "Show at top" (the long press menu before) is the pin at the folder's trailing edge.
    @MainActor
    func testThePinStillPutsAFolderAtTheTop() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo", "-BoxMailResetDrawerOrder"]
        app.launch()
        openDrawer(app)
        let pin = app.buttons["drawer-pin-work/clients"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5), "no pin on the folder")
        // From an unpinned start, whatever an earlier run left.
        if pin.label.hasPrefix("Remove") {
            pin.tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "Show"), object: pin)], timeout: 5)
        }
        XCTAssertEqual(pin.label, "Show at top: Clients")
        pin.tap()
        // (The demo's tabs are fixed, so the tab itself isn't checked here: the live service reads
        // PinnedLabels, as it did from the menu.)
        let pinned = NSPredicate(format: "label == %@", "Remove from top: Clients")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: pinned, object: pin)], timeout: 5), .completed,
                       "the pin didn't change: \(pin.label)")
        capture("drawer-5-clients-pinned", in: app)
        app.terminate()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        openDrawer(app)
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertEqual(pin.label, "Remove from top: Clients", "the pin didn't last")
        pin.tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Show at top: Clients"), object: pin)], timeout: 5), .completed)
    }

    @MainActor
    private func openDrawer(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["All inboxes"].waitForExistence(timeout: 15))
        // The drawer's rows exist off screen while it's closed: wait until they're on it.
        let settings = app.buttons["Settings"]
        let onScreen = NSPredicate(format: "isHittable == true")
        for _ in 0..<2 where !settings.isHittable {
            app.buttons["Folders"].tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: onScreen, object: settings)], timeout: 4)
        }
        XCTAssertTrue(settings.isHittable, "the drawer didn't open")
    }

    @MainActor
    private func folder(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "drawer-row-\(id)").firstMatch
    }

    @MainActor
    private func row(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "drawer-row-\(id)").firstMatch
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}