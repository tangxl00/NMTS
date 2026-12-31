import XCTest
@testable import tingshu

final class Build93FeatureTests: XCTestCase {

    // MARK: - 音源注册与隐藏旧入口

    func testVisibleSourcesUseTellerSplitAndLegacyWuyuSourcesHidden() {
        XCTAssertEqual(SourceRegistry.WUYU_QINGTING, "wuyu_qingting")
        XCTAssertEqual(SourceRegistry.displayName(src: "wuyu_qingting"), "蜻蜓")
        XCTAssertTrue(SourceRegistry.isKnown(src: "wuyu_qingting"))

        let search = SourceEnabledStore.searchSources
        XCTAssertEqual(search, [SourceRegistry.XIMALAYA_FM],
                       "v2.8.3（牛马听书）：搜索清单仅喜马拉雅FM")
        XCTAssertFalse(search.contains(SourceRegistry.WUYU_QINGTING))
        XCTAssertFalse(search.contains(SourceRegistry.QINGTING),
                       "旧蜻蜓源已移出搜索清单（常量/适配器保留）")
        XCTAssertEqual(SourceRegistry.discoverSources,
                       [SourceRegistry.XIMALAYA_FM],
                       "发现页下拉仅喜马拉雅FM")
        XCTAssertFalse(search.contains(SourceRegistry.TINGYOU_WEB),
                       "听友网站已从搜索聚合移除；常量/适配器/路由保留供儿童源与存量书架")
        let visibleOptions = DiscoverCatalog.sourceOptions.map(\.id)
        XCTAssertFalse(visibleOptions.contains(SourceRegistry.QINGTING))
        XCTAssertFalse(visibleOptions.contains(SourceRegistry.WUYU_QINGTING))
    }

    func testTellerSplitSourcesWiredOnBothPlatforms() throws {
        let iosAdapter = try Self.source("tingshu/Services/TingyouTellerAdapter.swift")
        XCTAssertTrue(iosAdapter.contains("static let keyword = \"蜻蜓\""))
        XCTAssertTrue(iosAdapter.contains("static let tellerToken = \"蜻蜓\""))
        let iosWeb = try Self.source("tingshu/Services/TingyouWebAdapter.swift")
        XCTAssertTrue(iosWeb.contains("tellerFilter"))
        XCTAssertTrue(iosWeb.contains("sourceOverride"))
        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("case SourceRegistry.TINGYOU_QINGTING:"))
        XCTAssertTrue(iosRouter.contains(
            "SourceRegistry.TINGYOU_WEB, SourceRegistry.TINGYOU_QINGTING"))
        let iosPlayback = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(iosPlayback.contains(
            "SourceRegistry.TINGYOU_WEB, SourceRegistry.TINGYOU_QINGTING"))

        let androidReg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(androidReg.contains("static const String tingyouQingting = 'tingyou_qingting'"))
        XCTAssertTrue(androidReg.contains(
            "static const List<String> searchSources = [ximalayaFm];"),
            "v2.8.3 单源收敛：Android 搜索清单仅喜马拉雅FM")
        XCTAssertFalse(androidReg.contains(
            "tingyou, bili, ytysxs, children, qingting"),
            "旧多源搜索清单已移除")
        let androidAdapter = try Self.source("../../android_app/lib/ios_style/tingyou_teller_api.dart")
        XCTAssertTrue(androidAdapter.contains("tellerFilter: tellerToken, sourceOverride: source"))
        let androidRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(androidRouter.contains("case SourceRegistry.tingyouQingting:"))
    }

    func testBothPlatformsWireNewSourcesIntoRoutes() throws {
        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        let iosPlayback = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(iosRouter.contains("case SourceRegistry.WUYU_QINGTING:"))
        XCTAssertTrue(iosPlayback.contains("SourceRegistry.WUYU_QINGTING"))

        let androidRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(androidRouter.contains("case SourceRegistry.wuyuQingting:"))
    }

    func testSourceManagementUsesTellerSplitSources() throws {
        let ios = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.WUYU_QINGTING"),
                       "唔语解析蜻蜓已从音源管理移除，代码保留在仓库")
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.QINGTING"),
                       "v2.8.3 单源收敛：旧蜻蜓入口移出音源管理")
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.XIMALAYA_FM, name: \"喜马拉雅FM\""),
                      "音源管理仅保留喜马拉雅FM")
        let android = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertFalse(android.contains("(id: SourceRegistry.wuyuQingting"),
                       "唔语解析蜻蜓已从音源管理移除，代码保留在仓库")
        XCTAssertFalse(android.contains("(id: SourceRegistry.qingting,"),
                       "v2.8.3 单源收敛：旧蜻蜓入口移出音源管理")
        XCTAssertTrue(android.contains("(id: SourceRegistry.ximalayaFm, name: '喜马拉雅FM'"),
                      "音源管理仅保留喜马拉雅FM")
    }

    func testAllowlistAdmitsXimalayaHosts() {
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("www.ximalaya.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("jt.ximalaya.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("imagev2.xmcdn.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("podcast.xmcdn.com"))
        XCTAssertFalse(PinnedDomainAllowlist.isAllowed("www.ximalaya.com.evil.com"))
    }

    // MARK: - 版本

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>145</string>"),
                      "Info.plist CFBundleVersion 必须为 145")
        XCTAssertTrue(plist.contains("<string>2.8.2</string>"),
                      "CFBundleShortVersionString 必须为 2.8.2")
    }

    // MARK: - 工具

    private static func source(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard FileManager.default.fileExists(atPath: path) else {
            XCTFail("\(rel) 不存在：\(path)")
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }
}
