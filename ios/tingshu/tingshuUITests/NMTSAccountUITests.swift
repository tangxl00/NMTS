import XCTest

/// Run only on a GitHub hosted simulator. Exercises the real Mine screen and account route offline.
final class NMTSAccountUITests: XCTestCase {
    func testAccountEntryAndOfflineRetryDoNotReplaceCloudAuthorization() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NMTS_UI_TEST_OFFLINE"] = "1"
        app.launchAfterSplash()
        app.tabBars.buttons["我的"].tap()
        let entry = app.buttons["mine_account"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["mine_cloud_authorization"].exists)
        entry.tap()
        XCTAssertTrue(app.navigationBars["账户"].waitForExistence(timeout: 5))
        let retry = app.buttons["account_refresh"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        let message = app.staticTexts["account_message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["account_user"].exists, "Offline state must not claim a validated login")
        XCTAssertTrue(retry.isEnabled)
        retry.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["account_name"].exists)
        XCTAssertTrue(app.secureTextFields["account_password"].exists)
    }
}
