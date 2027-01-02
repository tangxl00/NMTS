import XCTest
@testable import tingshu

/// v2.8.3 守卫：发现页分类宫格 + 分类页二级 chip 单选（双端同构）。
/// 同一时刻只有一个二级分类处于选中态：「全部」对应当前无子筛选，子分类按 value 精确匹配。
final class Build257FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testIosSubChipsAreMutuallyExclusive() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("let subValue = parts.count > 1 ? parts[1] : \"\""),
                      "iOS 须从 categoryId 解析当前二级分类")
        XCTAssertTrue(ios.contains("Label(\"全部\", systemImage: \"checkmark\")"),
                      "「全部」chip 仅在无二级筛选时选中")
        XCTAssertTrue(ios.contains("accessibilityValue(categoryID == item.id ? subName : \"全部\")"),
                      "子分类 chip 按 value 精确匹配选中")
        XCTAssertTrue(ios.contains("openCategory(item.id, sub: sub.value)"),
                      "点选子分类须带 sub 重新加载")
        XCTAssertFalse(ios.contains("manualLabels"),
                       "旧胶囊标签字典已随发现页改版移除")
    }

    func testAndroidSubChipsAreMutuallyExclusive() throws {
        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("final currentSub = parts.length > 1 ? parts[1] : '';"),
                      "Android 须从 _category 解析当前二级分类")
        XCTAssertTrue(and.contains("entry.value.id == id && currentSub.isEmpty"),
                      "「全部」chip 仅在无二级筛选时选中")
        XCTAssertTrue(and.contains("entry.value.id == id && currentSub == sub.value"))
        XCTAssertTrue(and.contains("PopupMenuButton<String>"),
                      "子分类 chip 按 value 精确匹配选中")
        XCTAssertTrue(and.contains("_openCategory(entry.value.id, sub: value)"),
                      "点选子分类须带 sub 重新加载")
        XCTAssertFalse(and.contains("_manualLabels"),
                       "旧胶囊标签字典已随发现页改版移除")
    }
}
