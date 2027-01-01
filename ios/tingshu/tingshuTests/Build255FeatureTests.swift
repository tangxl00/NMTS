import XCTest
@testable import tingshu

/// v2.5.5 守卫：悦听发现页一级菜单改为「推荐 / 分类」两胶囊（连同音源共 3 项），
/// 分类下拉含三段及详细类，推荐按站点浏览量降序。双端同构，不锁版本号、不锁 README。
final class Build255FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testYtysxsCategoryGroupsCatalogBothPlatforms() throws {
        let catalog = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        XCTAssertEqual(DiscoverCatalog.groups(for: SourceRegistry.YTYSXS).count, 3,
                       "悦听仍为三段（言情仙侠 / 历史都市 / 武侠科幻）")
        XCTAssertEqual(DiscoverCatalog.categories(for: SourceRegistry.YTYSXS).count, 10,
                       "悦听详细分类仍为 10 个（不动 Build50 断言）")
        XCTAssertTrue(catalog.contains("SourceRegistry.YTYSXS"))
    }

    func testYtysxsHotRankIndexAndRoutingOnBothPlatforms() throws {
        let iosAdapter = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(iosAdapter.contains("categoryId == \"hot\""), "iOS 须有 hot 伪分类分支")
        XCTAssertTrue(iosAdapter.contains("ytysxs_hot_index"), "iOS 须读热度索引")
        XCTAssertTrue(iosAdapter.contains("let views: Int64"), "iOS IndexRow 须含 views")

        let andAdapter = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(andAdapter.contains("categoryId == 'hot'"), "Android 须有 hot 伪分类分支")
        XCTAssertTrue(andAdapter.contains("assets/ytysxs_hot_index.txt"), "Android 须读热度索引")
        XCTAssertTrue(andAdapter.contains("final int views"), "Android IndexRow 须含 views")
        let pub = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pub.contains("- assets/ytysxs_hot_index.txt"), "Android 须注册热度索引资源")

        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("playCount: row.views > 0 ? row.views : nil"),
                      "iOS 热度榜须透传 views 到 playCount")
        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("playCount: r.views > 0 ? r.views : null"),
                      "Android 热度榜须透传 views 到 playCount")
    }
}
