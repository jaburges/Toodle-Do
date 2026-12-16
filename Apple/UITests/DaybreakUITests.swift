import XCTest

final class DaybreakUITests: XCTestCase {
    // Opt-in integration check against a disposable local backend, never a user server.
    @MainActor
    func testFirstLaunchConnectsToLocalBackend() throws {
        #if DEBUG && targetEnvironment(simulator)
        guard let token = ProcessInfo.processInfo.environment["TOODLE_UI_TEST_TOKEN"] else {
            throw XCTSkip("Set TEST_RUNNER_TOODLE_UI_TEST_TOKEN for a disposable backend on port 18765.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolatedUITest", "-firstLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let address = app.textFields["sync.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("http://127.0.0.1:18765")
        let credential = app.secureTextFields["sync.token"]
        credential.tap()
        credential.typeText(token + "\n")
        app.buttons["Connect and sync"].tap()
        let profile = app.buttons["Profile and settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Skip"].waitForNonExistence(timeout: 8))
        profile.tap()
        XCTAssertTrue(app.buttons["Sync server"].waitForExistence(timeout: 5))
        app.buttons["Sync server"].tap()
        XCTAssertTrue(app.buttons["Sync now"].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        profile.tap()
        app.buttons["Privacy & encryption"].tap()
        let authenticate = app.buttons["Authenticate to continue"]
        XCTAssertTrue(authenticate.waitForExistence(timeout: 5))
        authenticate.tap()
        // Enroll the test simulator first, then use Features → Face ID →
        // Matching Face. Test the real OS transition, not a mock vault.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.containing(NSPredicate(format: "label CONTAINS 'Face ID'")).firstMatch
        if permission.waitForExistence(timeout: 3) {
            let allow = permission.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK"])).firstMatch
            if allow.exists { allow.tap() }
        }
        print("Ready for simulated Face ID")
        let lock = app.navigationBars.buttons["Lock"]
        XCTAssertTrue(lock.wait(for: \.isHittable, toEqual: true, timeout: 45))
        lock.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        profile.tap()
        app.buttons["Sync server"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Requires the isolated Debug simulator workspace.")
        #endif
    }

    @MainActor
    func testServerSetupAllowsRetryAndOfflineUse() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolatedUITest", "-firstLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let address = app.textFields["sync.address"]
        let token = app.secureTextFields["sync.token"]
        let connect = app.buttons["Connect and sync"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        XCTAssertFalse(connect.isEnabled)
        address.tap()
        address.typeText("example")
        token.tap()
        token.typeText("invalid\n")
        connect.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'HTTPS server URL'"))
            .firstMatch.waitForExistence(timeout: 5))
        app.buttons["Continue offline"].tap()
        XCTAssertTrue(app.buttons["Add a task"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-firstLaunch" }
        app.launch()
        let profile = app.buttons["Profile and settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        app.buttons["Sync server"].tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(connect.isEnabled)
        #else
        throw XCTSkip("Requires the isolated Debug simulator workspace.")
        #endif
    }

    @MainActor
    func testHeaderPagesAndRowsNeverPage() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolatedUITest", "-firstLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let offline = app.buttons["Continue offline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 10))
        offline.tap()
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
