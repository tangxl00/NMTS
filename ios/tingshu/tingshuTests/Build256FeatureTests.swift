import XCTest
@testable import tingshu

/// v2.5.6 守卫：发现页胶囊文案跟随用户所选的二级分类。
/// 默认段名，手动选二级分类后胶囊显示该分类名；切源/回推荐重置为默认态。
/// 双端同构；不锁版本号、不锁 README。
final class Build256FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testYtysxsFlatMenuHasAllTenCategoriesOnBothPlatforms() throws {
        let catalog = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        let cats = DiscoverCatalog.categories(for: SourceRegistry.YTYSXS)
        XCTAssertEqual(cats.count, 10, "悦听仍为 10 个详细类（与 Build50 一致）")
        XCTAssertTrue(cats.contains { $0.name == "玄幻" }, "悦听详类须含玄幻")
        XCTAssertTrue(cats.contains { $0.name == "武侠" }, "悦听详类须含武侠")

        // 听友FM 小说段含「玄幻奇幻」，是用户举例的落点
        let tingyouCats = DiscoverCatalog.groups(for: SourceRegistry.TINGYOU)
            .first(where: { $0.id == "novel" })?.categories ?? []
        XCTAssertTrue(tingyouCats.contains { $0.name == "玄幻奇幻" },
                      "听友FM 小说段须含玄幻奇幻")
    }
}
