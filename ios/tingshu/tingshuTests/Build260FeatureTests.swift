import XCTest
@testable import tingshu

/// v2.5.8 守卫：① B站在发现页与音源管理置顶；② 热门推荐多IP混排且每次换组。
/// 不锁版本号、不锁 README。
final class Build260FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testXimalayaFmIsFirstInDiscoverAndSourceManage() throws {
        XCTAssertEqual(SourceRegistry.discoverSources.first, SourceRegistry.XIMALAYA_FM,
                       "v2.8.3（NMTS）：发现页音源下拉仅喜马拉雅FM")
        XCTAssertEqual(DiscoverCatalog.sourceOptions.first?.id, SourceRegistry.XIMALAYA_FM,
                       "发现页胶囊清单仅喜马拉雅FM")

        let iosManage = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(iosManage.contains(
            "let defaults: [Row] = [\n        Row(id: SourceRegistry.XIMALAYA_FM"),
            "iOS 音源管理须喜马拉雅FM第一")

        let andReg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(andReg.contains("static const List<String> discoverSources = [ximalayaFm];"),
                      "Android 发现页音源清单仅喜马拉雅FM")
        let andManage = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(andManage.contains("static const _rows = <({String id, String name, String? note})>[\n    (id: SourceRegistry.ximalayaFm"),
                      "Android 音源管理须喜马拉雅FM第一")
    }

    func testBiliHotMixRotatesAndStaysDistinct() {
        let first = BiliHotIPs.currentMix()
        XCTAssertEqual(first.count, BiliHotIPs.mixSize)
        XCTAssertEqual(Set(first).count, BiliHotIPs.mixSize, "同一组不得重复 IP")

        let firstToken = BiliHotIPs.cacheToken
        BiliHotIPs.rotate()
        let second = BiliHotIPs.currentMix()
        XCTAssertEqual(second.count, BiliHotIPs.mixSize)
        XCTAssertNotEqual(first, second, "每次换组后内容须不同")
        XCTAssertNotEqual(firstToken, BiliHotIPs.cacheToken, "换组后缓存键须变化")
    }
}
