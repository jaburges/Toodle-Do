import XCTest

final class DaybreakUITests: XCTestCase {
    @MainActor
    func testHeaderPagesAndRowsNeverPage() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolatedUITest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let add = app.buttons["Add a task"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        app.typeText("Plan trip")
        save.tap()
        let check = app.buttons["Complete Plan trip"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))

        let header = app.staticTexts["My Day"]
        let start = header.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 190, dy: 0))
        end.press(forDuration: 0.05, thenDragTo: start)
        XCTAssertTrue(check.waitForNonExistence(timeout: 4))
        app.buttons["Previous list"].tap()
        XCTAssertTrue(check.waitForExistence(timeout: 4))

        let row = app.cells.containing(.button, identifier: "Complete Plan trip").firstMatch
        let left = row.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5))
        let right = row.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        left.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 4))
        XCTAssertFalse(check.exists)
        app.buttons["Undo"].tap()
        XCTAssertTrue(check.waitForExistence(timeout: 4))
        right.press(forDuration: 0.05, thenDragTo: left)
        XCTAssertTrue(app.staticTexts["Task deleted"].waitForExistence(timeout: 4))
        app.buttons["Undo"].tap()
        XCTAssertTrue(check.waitForExistence(timeout: 4))
        app.buttons["Configure navbar slot 3"].tap()
        XCTAssertTrue(app.navigationBars["Navigation bar"].waitForExistence(timeout: 4))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(check.waitForExistence(timeout: 4))
        #else
        throw XCTSkip("Requires the isolated Debug simulator workspace.")
        #endif
    }
}
