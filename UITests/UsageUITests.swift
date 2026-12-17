import XCTest

final class UsageUITests: XCTestCase {
    func testManualEntryAndProviderManagement() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["manual-openai"].waitForExistence(timeout: 10))
        app.buttons["manual-openai"].tap()
        let field = app.textFields["remaining-percent"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("72")
        app.buttons["save-reading"].tap()
        XCTAssertTrue(app.staticTexts["latest-observation"].waitForExistence(timeout: 5))
        app.buttons["manage-targets"].tap()
        app.buttons["add-target"].tap()
        let name = app.textFields["target-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("UI Test Provider")
        app.buttons["save-target"].tap()
        XCTAssertTrue(app.staticTexts["UI Test Provider"].waitForExistence(timeout: 5))
    }
}
