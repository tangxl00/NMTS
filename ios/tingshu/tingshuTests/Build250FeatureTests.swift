import XCTest
@testable import tingshu

/// 发现页书籍网格与父分类菜单保持双端一致，子分类直接从所属父菜单选择。
final class Build250FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testCategoryGridNavigationBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("BookGrid {"))
        XCTAssertTrue(ios.contains("ForEach(XimalayaCatalog.discoveryCategories)"))
        XCTAssertTrue(ios.contains("openCategory(item.id)"))
        XCTAssertTrue(ios.contains("openCategory(item.id, sub: sub.value)"))
        XCTAssertTrue(ios.contains("Menu {"))
        XCTAssertFalse(ios.contains("capsuleColors"),
                       "旧四色胶囊导航已随发现页改版移除")

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("BookGrid("))
        XCTAssertTrue(and.contains("_libraryList()"))
        XCTAssertTrue(and.contains("XimalayaCatalog.discoveryCategories"))
        XCTAssertTrue(and.contains("PopupMenuButton<String>"))
        XCTAssertTrue(and.contains("_openCategory(item.id, sub: value)"),
                      "父菜单须把全部或子分类选择交给所属父分类加载")
        XCTAssertFalse(and.contains("_capsuleColors"),
                       "旧四色胶囊导航已随发现页改版移除")
    }

    func testVersionLanding250() throws {
        let yml = try Self.source("../../ios/tingshu/project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 1.0.3"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 4"))
        let plist = try Self.source("../../ios/tingshu/tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>1.0.3</string>"))
        XCTAssertTrue(plist.contains("<string>4</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 1.0.3+4"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '1.0.3'"))
    }
}
