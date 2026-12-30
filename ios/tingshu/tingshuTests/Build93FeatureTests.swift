import XCTest
@testable import tingshu

final class Build93FeatureTests: XCTestCase {

    // MARK: - 音源注册与隐藏旧入口

    func testVisibleSourcesUseTellerSplitAndLegacyWuyuSourcesHidden() {
        XCTAssertEqual(SourceRegistry.WUYU_QINGTING, "wuyu_qingting")
        XCTAssertEqual(SourceRegistry.displayName(src: "wuyu_qingting"), "蜻蜓")
        XCTAssertTrue(SourceRegistry.isKnown(src: "wuyu_qingting"))

        let search = SourceEnabledStore.searchSources
        XCTAssertEqual(search, [SourceRegistry.TINGYOU, SourceRegistry.BILI,
                                SourceRegistry.YTYSXS,
                                SourceRegistry.CHILDREN,
                                SourceRegistry.QINGTING, SourceRegistry.XM_RSS, SourceRegistry.LIZHI_RSS])
        XCTAssertFalse(search.contains(SourceRegistry.WUYU_QINGTING))
        XCTAssertTrue(search.contains(SourceRegistry.QINGTING),
                      "v2.4.1 旧蜻蜓音源恢复，参与搜索聚合")
        XCTAssertEqual(SourceRegistry.discoverSources,
                       [SourceRegistry.BILI, SourceRegistry.TINGYOU, SourceRegistry.YTYSXS,
                        SourceRegistry.CHILDREN, SourceRegistry.QINGTING, SourceRegistry.XM_RSS, SourceRegistry.LIZHI_RSS],
                       "发现页下拉不含听友网站与唔语解析源；两清单故意不同")
        XCTAssertFalse(search.contains(SourceRegistry.TINGYOU_WEB),
                       "听友网站已从搜索聚合移除；常量/适配器/路由保留供儿童源与存量书架")
        let visibleOptions = DiscoverCatalog.sourceOptions.map(\.id)
        XCTAssertTrue(visibleOptions.contains(SourceRegistry.QINGTING))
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
        XCTAssertFalse(androidReg.contains(
            "tingyou, bili, ytysxs, tingyouWeb, children, qingting"),
            "听友网站已从 Android 搜索聚合移除")
        XCTAssertTrue(androidReg.contains(
            "tingyou, bili, ytysxs, children, qingting"))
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
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.QINGTING"),
                      "旧 qingting 已恢复为唯一蜻蜓入口")
        let android = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertFalse(android.contains("(id: SourceRegistry.wuyuQingting"),
                       "唔语解析蜻蜓已从音源管理移除，代码保留在仓库")
        XCTAssertTrue(android.contains("(id: SourceRegistry.qingting,"),
                      "旧 qingting 已恢复为唯一蜻蜓入口")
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
        XCTAssertTrue(plist.contains("<string>144</string>"),
                      "Info.plist CFBundleVersion 必须为 144")
        XCTAssertTrue(plist.contains("<string>2.8.1</string>"),
                      "CFBundleShortVersionString 必须为 2.8.1")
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
