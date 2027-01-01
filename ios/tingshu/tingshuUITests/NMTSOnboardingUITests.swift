import XCTest

/// GitHub 模拟器卸载旧包后执行。真实磁盘库、真实导航；不加载远端音频。
final class NMTSOnboardingUITests: XCTestCase {
    func testCleanShelfAndReachableCloudAuthorizationSurviveRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NMTS_UI_TEST_OFFLINE"] = "1"
        app.launchAfterSplash()
        assertEmptyShelf(app)
        attach(app, name: "01-clean-install-empty-shelf")
        app.tabBars.buttons["我的"].tap()
        let entry = app.buttons["mine_cloud_authorization"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        attach(app, name: "02-mine-cloud-authorization-entry")
        entry.tap()
        XCTAssertTrue(app.navigationBars["云端授权"].waitForExistence(timeout: 5))
        let field = app.secureTextFields["cloud_access_code"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let save = app.buttons["cloud_access_save"]
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        attach(app, name: "03-cloud-authorization-form")
        field.tap()
        field.typeText("short")
        XCTAssertFalse(save.isEnabled, "不完整的授权码不能提交")
        app.terminate()
        app.launchAfterSplash()
        app.tabBars.buttons["书架"].tap()
        assertEmptyShelf(app)
        app.tabBars.buttons["我的"].tap()
        app.buttons["mine_cloud_authorization"].tap()
        XCTAssertTrue(app.secureTextFields["cloud_access_code"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["cloud_access_save"].isEnabled, "未提交的草稿不应在重启后保存")
    }

    private func assertEmptyShelf(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["还没有收藏"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "shelf_book_")).count, 0)
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
