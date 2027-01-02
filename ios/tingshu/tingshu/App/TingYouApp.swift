import SwiftUI
import SwiftData

@main
struct TingYouApp: App {
    let container: AppContainer

    init() {
        // v2.2.6：启动时读取一次授权码快照，决定唔语蜻蜓FM 是否显示（重启才生效）
        SourceRegistry.snapshotAuthAtLaunch()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil && NSClassFromString("XCTest") == nil && !NMTSCloud.isOfflineUITest {
            let version = UpdateInfo.currentVersion
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            Task { await IPAFileTransfer.shared.cleanupInstalled(version: version, build: build) }
            RemoteSources.shared.load()
            Task { await RemoteSources.shared.refresh() }
        }
        // v2.5.8：冷启动换一组 B站热门大IP混排，避免每次打开内容相同
        BiliHotIPs.rotate()
        container = AppContainer()
        // build 45 · 反馈 4：全局「点搜索框以外任何地方」收起键盘——window 级
        // UIKit recognizer（cancelsTouchesInView=false 不吞事件，List 行导航
        // 照常激活），替代 b43/b44 的五处局部手势挂载。
        GlobalKeyboardDismiss.installOnce()
        // v2.0.10：刷新主屏/锁屏快捷入口
        HomeShortcuts.refresh(lastAlbumTitle: nil)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(container)
                // Bug 3 修复：外观模式此前只存不用（全工程无 .preferredColorScheme）。
                // 读取 @Observable ThemeStore.themeMode → 切换即时生效（无需重启）。
                .preferredColorScheme(
                    ThemeStore.colorScheme(for: container.themeStore.themeMode)
                )
                .alert("书架数据已保留", isPresented: Binding(
                    get: { container.storageWarning != nil },
                    set: { if !$0 { container.storageWarning = nil } }
                )) {
                    Button("知道了") { container.storageWarning = nil }
                } message: {
                    Text(container.storageWarning ?? "")
                }
        }
        .modelContainer(container.modelContainer)
    }
}

extension Notification.Name {
    static let homeShortcutAction = Notification.Name("homeShortcutAction")
}
