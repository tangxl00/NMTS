import XCTest
@testable import tingshu

/// v2.5.0 守卫：发现页四色胶囊导航（音源蓝 / 分段青紫橙，整组居中，
/// 字号同搜索提示，间距 10pt，文字与箭头 6pt），双端同步。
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
        XCTAssertTrue(ios.contains("Menu {"))
        XCTAssertFalse(ios.contains("capsuleColors"),
                       "旧四色胶囊导航已随发现页改版移除")

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("BookGrid("))
        XCTAssertTrue(and.contains("_libraryList()"))
        XCTAssertTrue(and.contains("XimalayaCatalog.discoveryCategories"))
        XCTAssertTrue(and.contains("_openCategory(item.id)"))
        XCTAssertFalse(and.contains("_capsuleColors"),
                       "旧四色胶囊导航已随发现页改版移除")
    }

    func testVersionLanding250() throws {
        let yml = try Self.source("../../ios/tingshu/project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 1.0.2"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 3"))
        let plist = try Self.source("../../ios/tingshu/tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>1.0.2</string>"))
        XCTAssertTrue(plist.contains("<string>3</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 1.0.2+3"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '1.0.2'"))
    }
}
