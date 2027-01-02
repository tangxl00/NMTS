import XCTest

/// GitHub 模拟器卸载旧包后执行。真实磁盘库、真实导航；不加载远端音频。
final class NMTSOnboardingUITests: XCTestCase {
    func testDiscoverTabsDropdownAndBookGrid() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NMTS_UI_TEST_OFFLINE"] = "1"
        app.launchEnvironment["NMTS_UI_TEST_DISCOVERY_FIXTURE"] = "1"
        app.launchAfterSplash()
        app.tabBars.buttons["发现"].tap()
        let categoryTabs = app.scrollViews["discover_category_tabs"]
        XCTAssertTrue(categoryTabs.waitForExistence(timeout: 8))
        let tabs = [3, 12, 6, 9, 15].map { app.buttons["ximalaya_category_\($0)"] }
        for tab in tabs { XCTAssertTrue(tab.waitForExistence(timeout: 8)) }
        for pair in zip(tabs, tabs.dropFirst()) {
            XCTAssertEqual(pair.0.frame.midY, pair.1.frame.midY, accuracy: 2)
            XCTAssertLessThan(pair.0.frame.midX, pair.1.frame.midX)
        }
        XCTAssertTrue(app.buttons["discover_album_row_2"].waitForExistence(timeout: 8))
        let first = app.buttons["discover_album_row_0"]
        let second = app.buttons["discover_album_row_1"]
        XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 2)
        XCTAssertLessThan(first.frame.minX, second.frame.minX)
        attach(app, name: "04-discover-five-tabs-book-grid-fixture")
        XCTAssertFalse(app.buttons["discover_subcategory_menu"].exists, "子分类直接归属上方各父分类")
        tapCategory(tabs[0], in: categoryTabs)
        XCTAssertTrue(app.buttons["全部"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["文学"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["正史"].exists, "有声书菜单不能混入其他父分类的选项")
        attach(app, name: "05-audiobook-parent-dropdown")
        app.buttons["文学"].tap()
        XCTAssertTrue(app.staticTexts["文学 · 1"].waitForExistence(timeout: 8))
        XCTAssertEqual(tabs[0].value as? String, "文学")
        XCTAssertEqual(tabs[0].label, "文学", "选择后胶囊只显示子分类名")
        tapCategory(tabs[0], in: categoryTabs)
        XCTAssertTrue(app.buttons["全部"].waitForExistence(timeout: 5))
        attach(app, name: "06-literature-selection-checkmark")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.85)).tap()
        XCTAssertTrue(app.staticTexts["文学 · 1"].waitForExistence(timeout: 5), "取消菜单不能更改现有目录")
        tapCategory(tabs[3], in: categoryTabs)
        XCTAssertTrue(app.buttons["正史"].waitForExistence(timeout: 5))
        let misplacedLiterature = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "文学", "ximalaya_category_3"))
        XCTAssertEqual(misplacedLiterature.count, 0, "历史菜单只提供自己的子分类")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.85)).tap()
        XCTAssertTrue(app.staticTexts["文学 · 1"].waitForExistence(timeout: 5), "打开另一个父菜单再取消不能切换分类")
        XCTAssertEqual(tabs[0].value as? String, "文学")
        XCTAssertEqual(tabs[3].label, "历史")
        tapCategory(tabs[3], in: categoryTabs)
        XCTAssertTrue(app.buttons["全部"].waitForExistence(timeout: 5))
        app.buttons["全部"].tap()
        XCTAssertTrue(app.staticTexts["历史 · 1"].waitForExistence(timeout: 8))
        XCTAssertEqual(tabs[3].value as? String, "全部")
        XCTAssertEqual(tabs[0].label, "有声书", "切换父分类后其余胶囊恢复默认名")
        tapCategory(tabs[3], in: categoryTabs)
        app.buttons["正史"].tap()
        XCTAssertTrue(app.staticTexts["正史 · 1"].waitForExistence(timeout: 8))
        XCTAssertEqual(tabs[3].value as? String, "正史")
        XCTAssertEqual(tabs[3].label, "正史")
        tapCategory(tabs[4], in: categoryTabs)
        XCTAssertTrue(app.buttons["架空"].waitForExistence(timeout: 5))
        app.buttons["全部"].tap()
        XCTAssertTrue(app.staticTexts["广播剧 · 1"].waitForExistence(timeout: 8))
        XCTAssertEqual(tabs[4].value as? String, "全部")
        XCTAssertEqual(tabs[3].label, "历史")
        app.tabBars.buttons["书架"].tap()
        assertEmptyShelf(app)
    }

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
        XCTAssertTrue(save.isEnabled, "非空输入应允许点击并显示格式提示")
        save.tap()
        let status = app.staticTexts["cloud_access_status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(status.label.contains("授权码格式不完整"))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        field.typeText(String(repeating: "a", count: 32))
        save.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        let networkError = NSPredicate(format: "label CONTAINS %@", "App 无法联网")
        expectation(for: networkError, evaluatedWith: status)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.alerts["云端授权已验证并保存"].exists, "离线验证失败不能弹出保存成功提示")
        XCTAssertTrue(save.isEnabled, "验证失败后应能修改或重试")
        XCTAssertTrue(field.isEnabled)
        XCTAssertEqual((field.value as? String)?.count, 32, "验证失败应保留全部输入，不能误触清空")
        XCTAssertTrue(app.buttons["cloud_access_clear"].isEnabled)
        XCTAssertEqual(app.keyboards.count, 0, "点击验证后应收起键盘，露出结果提示")
        app.terminate()
        app.launchAfterSplash()
        app.tabBars.buttons["书架"].tap()
        assertEmptyShelf(app)
        app.tabBars.buttons["我的"].tap()
        app.buttons["mine_cloud_authorization"].tap()
        XCTAssertTrue(app.secureTextFields["cloud_access_code"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["cloud_access_save"].isEnabled, "未提交的草稿不应在重启后保存")
    }

    private func tapCategory(_ category: XCUIElement, in tabs: XCUIElement) {
        // 选中的子分类文字会扩大父菜单；只滚动分类栏，不移动下方书籍网格。
        for _ in 0..<4 {
            if !category.frame.isEmpty && tabs.frame.contains(category.frame) { break }
            if category.frame.minX < tabs.frame.minX {
                tabs.swipeRight()
            } else {
                tabs.swipeLeft()
            }
        }
        // 屏幕外元素查询 isHittable 会直接触发 XCTest 的 activation-point 错误。
        let frame = category.frame
        guard !frame.isEmpty && tabs.frame.contains(frame) else {
            XCTFail("父分类菜单必须完整滚动到分类栏可见范围")
            return
        }
        XCTAssertTrue(category.isHittable, "可见父分类菜单必须可以点击")
        category.tap()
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
