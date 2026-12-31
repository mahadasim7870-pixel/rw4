import XCTest

/// Walks the whole flow against the demo watch and keeps a picture of every screen.
final class FlowUITests: XCTestCase {
    func testWholeFlow() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Hi"].waitForExistence(timeout: 30))
        shot("1-hi")
        app.buttons["next"].tap()

        XCTAssertTrue(app.buttons["signIn"].waitForExistence(timeout: 10))
        shot("2-signin")
        app.buttons["signIn"].tap()

        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 10))
        shot("3-which-watch")
        app.buttons["connect"].tap()

        let done = app.buttons["continue"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        shot("4-syncing")
        let enabled = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: done)
        wait(for: [enabled], timeout: 30)
        done.tap()

        XCTAssertTrue(app.buttons["installAnApp"].waitForExistence(timeout: 10))
        shot("5-ready")
        app.buttons["installAnApp"].tap()

        let install = app.buttons["install"].firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 10))
        shot("6-install")
        install.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 60))
        shot("7-installed")
        app.alerts.buttons["OK"].tap()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
