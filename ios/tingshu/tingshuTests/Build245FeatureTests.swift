import XCTest

/// v2.4.7 守卫：
/// 1. iOS「GitHub 备用直链」须打开 IPA asset 直链（ipaUrl），不再跳 release 网页；
/// 2. 播放器「设置」按钮文案改为「片头」（双端），面板功能不变；
/// 3. 双端每次启动从四版开屏中随机选一，保留预热和超时逻辑。
/// 4. 版本 2.4.7 / 116 / 2.4.7+65。
final class Build245FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    // MARK: - 1. 备用直链跳真实 IPA

    func testGithubAlternativeLinkOpensIPAAsset() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("Text(\"GitHub 备用直链\")"), "按钮文案保留")
        XCTAssertTrue(mine.contains("let link = info.ipaUrl ?? info.htmlUrl"),
                      "须优先打开 IPA asset 直链，仅资产缺失时回退 release 页")
        XCTAssertTrue(mine.contains("UIApplication.shared.open(u)"))
    }

    func testPlayerSettingsMovedToPlayerBar() throws {
        let ios = try Self.source("tingshu/UI/Player/PlayerScreen.swift")
        XCTAssertTrue(ios.contains("case .settings"))
        XCTAssertTrue(ios.contains("player_settings"))
        XCTAssertTrue(ios.contains("PlayerSettingsSheet("))
        XCTAssertTrue(ios.contains("onIntroChange: { sec in pm.setIntroSkip(sec) }"))
        XCTAssertTrue(ios.contains("onOutroChange: { sec in pm.setOutroSkip(sec) }"))
        let and = try Self.source("../../android_app/lib/ios_style/player_screen.dart")
        XCTAssertTrue(and.contains("showPlayerSettings(context)"))
        let settings = try Self.source("../../android_app/lib/ios_style/player_settings.dart")
        XCTAssertTrue(settings.contains("片头跳过"))
        XCTAssertTrue(settings.contains("片尾跳过"))
        for mine in [try Self.source("tingshu/UI/Mine/MineScreen.swift"), try Self.source("../../android_app/lib/ios_style/mine_screen.dart")] {
            XCTAssertFalse(mine.contains("播放器设置"))
            XCTAssertTrue(mine.contains("听书历史"))
            XCTAssertFalse(mine.contains("备份与同步"))
        }
        for player in [ios, and] {
            XCTAssertTrue(player.contains("换源"))
            XCTAssertTrue(player.contains("播放器设置"))
            XCTAssertTrue(player.contains("player_next_chapter"))
            for removed in ["书签", "睡前", "队列", "还需", "_showSettings("] {
                XCTAssertFalse(player.contains(removed), removed)
            }
        }
    }

    // MARK: - 3. 四种开屏随机展示

    func testFourLaunchScenesOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Launch/SplashView.swift")
        let android = try Self.source("../../android_app/lib/ios_style/splash_screen.dart")
        let art = try Self.source("../../android_app/lib/ios_style/zhaoxi_art.dart")
        XCTAssertTrue(ios.contains("@State private var variant = LaunchScene.allCases.randomElement()"))
        XCTAssertTrue(ios.contains("accessibilityIdentifier(\"splash_logo\")"))
        XCTAssertTrue(ios.contains("accessibilityReduceMotion"))
        XCTAssertTrue(ios.contains("player.isMuted = true"))
        XCTAssertTrue(android.contains("late final LaunchScene _variant"))
        XCTAssertTrue(android.contains("random.nextInt(LaunchScene.values.length)"))
        XCTAssertTrue(android.contains("MediaQuery.disableAnimationsOf"))
        XCTAssertTrue(art.contains("enum LaunchScene { dawn, night, ink, friend }"))
        for name in ["dawn", "night", "ink", "friend"] {
            XCTAssertTrue(ios.contains("case \(name) = \"launch_\(name)\""))
            XCTAssertTrue(art.contains("case LaunchScene.\(name):"))
            for suffix in [".mp4", ".jpg", "_first.jpg"] {
                let url = URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("tingshu/Resources/launch_\(name)\(suffix)")
                XCTAssertGreaterThan(try Data(contentsOf: url).count, 1024)
            }
        }
        for old in ["呼吸 Logo", "音波律动", "涟漪扩散", "旋转唱片", "音符浮动", "流光渐变"] {
            XCTAssertFalse(ios.contains(old) || android.contains(old))
        }
    }

    // MARK: - 4. 版本号

    func testVersionLanding245() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.8.1"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 144"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.8.1</string>"))
        XCTAssertTrue(plist.contains("<string>144</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.8.1+93"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.8.1'"))
    }
}
