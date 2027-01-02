import XCTest
@testable import tingshu

/// 两端主按钮在应用内下载，用户仍可选择浏览器和复制链接。
final class Build247FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    // MARK: - 1. iOS 主按钮使用可续传下载器

    func testIOSMainButtonDownloadsVerifiedIPAWithExplicitBrowserFallback() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("openDownload(for: info)"), "主按钮仍调用 openDownload")
        XCTAssertTrue(mine.contains("UIApplication.shared.open(u)"), "须跳浏览器打开直链")
        XCTAssertTrue(mine.contains("let link = candidates.indices.contains(mirrorIndex)"),
                      "须按选中镜像取直链")
        XCTAssertTrue(mine.contains("IPAReleaseAsset.resolve("))
        XCTAssertTrue(mine.contains("ipaDownloader.download("))
        XCTAssertTrue(mine.contains("showIPAShare"))
        XCTAssertTrue(mine.contains("IPAUpdateActions(info: info)"))
        XCTAssertTrue(try Self.source("tingshu/UI/ForcedUpdateScreen.swift").contains("IPAUpdateActions(info: update)"))
        XCTAssertTrue(mine.contains("在浏览器中下载"))
        XCTAssertTrue(mine.contains("复制下载链接"), "保留复制直链兜底")
        XCTAssertTrue(mine.contains("UIApplication.shared.open"), "备用直链仍在")
        // 代码保留供存量
        XCTAssertTrue(try Self.source("tingshu/Services/IPADownloadManager.swift")
            .contains("final class IPADownloadManager"))
        XCTAssertTrue(try Self.source("tingshu/UI/Components/IPAShareSheet.swift")
            .contains("UIActivityViewController"))
    }

    // MARK: - 2. Android 下载验包和显式备用入口

    func testAndroidMainButtonInstallsInApp() throws {
        for path in ["mine_screen.dart", "required_update_screen.dart"] {
            XCTAssertTrue(try Self.source("../../android_app/lib/ios_style/" + path).contains("ApkUpdateActions("))
        }
        let mine = try Self.source("../../android_app/lib/ios_style/apk_update_actions.dart")
        XCTAssertTrue(mine.contains("ApkInstaller.download("), "主按钮须应用内下载")
        XCTAssertTrue(mine.contains("ApkInstaller.install("), "主按钮须拉起系统安装器")
        XCTAssertTrue(mine.contains("ApkInstaller.canInstallUnknownApps()"), "须检查未知来源权限")
        XCTAssertTrue(mine.contains("ApkInstaller.openInstallSettings()"), "须引导未知来源授权")
        XCTAssertTrue(mine.contains("_installing"), "须有安装中态")
        XCTAssertTrue(mine.contains("selected == null ? candidates : [selected]"), "手选线路只传一条")
        XCTAssertTrue(mine.contains("choice == _Alternate.browser"), "允许用户主动选择浏览器")
        XCTAssertTrue(mine.contains("Clipboard.setData(ClipboardData(text: link))"), "保留复制直链兜底")
        // Channel 代码保留供存量
        XCTAssertTrue(try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/MainActivity.kt")
            .contains("\"tingyou/apk_installer\""), "原生 Channel 保留供存量")
    }

    // MARK: - 3. 双端提示文案

    func testHintTextUpdatedBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertFalse(ios.contains("v2.4.7 起"), "更新提示不得含过时版本号")
        let and = try Self.source("../../android_app/lib/ios_style/apk_update_actions.dart")
        XCTAssertTrue(and.contains("自动测速"), "Android 更新页应显示自动测速选项")
    }

    // MARK: - 4. 版本号

    func testVersionLanding247() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 1.0.4"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 5"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>1.0.4</string>"))
        XCTAssertTrue(plist.contains("<string>5</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 1.0.4+5"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '1.0.4'"))
    }

    // MARK: - 5. 发现页三段式（所有音源）

    func testThreeGroupsAllSourcesBothPlatforms() {
        // 所有可选音源都有分段，且展平后与 categories 一致。
        for src in DiscoverCatalog.sourceOptions.map(\.id) {
            let groups = DiscoverCatalog.groups(for: src)
            XCTAssertFalse(groups.isEmpty, "音源 \(src) 缺少分段")
            XCTAssertEqual(groups.flatMap { $0.categories }.map(\.id),
                           DiscoverCatalog.categories(for: src).map(\.id))
        }
        // 听友三段命名
        XCTAssertEqual(DiscoverCatalog.groups(for: SourceRegistry.TINGYOU).map(\.name),
                       ["榜单", "评书", "小说"])
    }

    func testTingyouCategoryCodeRoutingBothPlatforms() throws {
        XCTAssertEqual(DiscoverCatalog.parseTingyouCategory("c1")?.cat, 1)
        XCTAssertNil(DiscoverCatalog.parseTingyouCategory("c1")?.type)
        XCTAssertEqual(DiscoverCatalog.parseTingyouCategory("c1t12")?.type, 12)
        XCTAssertNil(DiscoverCatalog.parseTingyouCategory("recommend"))

        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("DiscoverCatalog.parseTingyouCategory(categoryId)"))
        XCTAssertTrue(iosRouter.contains("albumRepository.category(page: page"))
        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("DiscoverCatalog.parseTingyouCategory(categoryId)"))
        XCTAssertTrue(andRouter.contains("_tingyou.category("))
        let andApi = try Self.source("../../android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(andApi.contains("Future<({List<AppAlbum> items, bool hasMore})> category("))
    }

    func testThreeGroupUIBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("ForEach(XimalayaCatalog.discoveryCategories)"))
        XCTAssertTrue(ios.contains("openCategory(item.id)"))
        XCTAssertTrue(ios.contains("accessibilityIdentifier(\"ximalaya_category_\\(item.id)\")"))
        XCTAssertTrue(ios.contains("openCategory(item.id, sub: sub.value)"))
        XCTAssertFalse(ios.contains("Text(\"三级分类\")"))
        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("XimalayaCatalog.discoveryCategories"))
        XCTAssertTrue(and.contains("void _openCategory(int id, {String? sub})"))
        XCTAssertTrue(and.contains("ValueKey('ximalaya_category_${entry.value.id}')"))
        XCTAssertTrue(and.contains("PopupMenuButton<String>"))
        // 发现页音源选择入口已移除
        XCTAssertFalse(ios.contains("browseSource"))
        XCTAssertFalse(and.contains("_browseSources"))
    }
}
