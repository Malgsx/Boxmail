import XCTest

/// Settings › Notifications in the demo: the section is there, and says notifications aren't
/// available (no prompt, no registration).
final class NotificationSettingsTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheNotificationsSectionRendersInTheDemo() {
        let app = XCUIApplication()
        app.launchArguments = ["-BoxMailDemo"]
        app.launch()
        let folders = app.buttons["Folders"]
        XCTAssertTrue(folders.waitForExistence(timeout: 10), "no Folders button")
        folders.tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "no Settings in the drawer")
        settings.tap()
        XCTAssertTrue(app.staticTexts["Notifications"].waitForExistence(timeout: 5), "no Notifications section")
        XCTAssertTrue(app.staticTexts["Not available in the demo."].exists, "the demo should say notifications aren't available")
        XCTAssertFalse(app.switches["Allow Notifications"].exists, "no switch in the demo")
        XCTAssertFalse(app.alerts.firstMatch.exists, "no permission prompt in the demo")
    }
}
