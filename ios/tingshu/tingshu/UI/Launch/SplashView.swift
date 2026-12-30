import AVFoundation
import SwiftUI
import UIKit

/// 与 Android 保持相同的四个场景。每次冷启动只选一次，预热更新不会切换场景。
enum LaunchScene: String, CaseIterable {
    case dawn = "launch_dawn"       // 朝晖入卷
    case night = "launch_night"     // 星海听潮
    case ink = "launch_ink"         // 水墨行舟
    case friend = "launch_friend"   // 小书戴耳机

    func url(_ ext: String) -> URL? {
        Bundle.main.url(forResource: rawValue, withExtension: ext)
    }
}

struct SplashView: View {
    let onDone: () -> Void
    @Binding var isReady: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var variant = LaunchScene.allCases.randomElement() ?? .dawn

    private static let minTicks = 16
    private static let totalTicks = 60

    var body: some View {
        ZStack {
            SilentLaunchArt(scene: variant, reduced: reduceMotion)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("朝夕听书")
                .accessibilityIdentifier("splash_logo")
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("splash_step")
        .task {
            // 不等待首帧或视频结束。预热就绪即可提前进入，最迟 3 秒。
            let clock = ContinuousClock()
            let start = clock.now
            for tick in 1...Self.totalTicks {
                do {
                    try await clock.sleep(until: start.advanced(by: .nanoseconds(tick * 50_000_000)))
                } catch {
                    return
                }
                if Task.isCancelled { return }
                if tick >= Self.minTicks, isReady { break }
            }
            await MainActor.run { onDone() }
        }
    }
}

/// 本地短片仅有画面轨道，不配置或切换听书的音频会话。
private struct SilentLaunchArt: UIViewRepresentable {
    let scene: LaunchScene
    let reduced: Bool

    func makeUIView(context: Context) -> LaunchArtworkView {
        LaunchArtworkView(frame: .zero)
    }

    func updateUIView(_ view: LaunchArtworkView, context: Context) {
        view.show(scene, reduced: reduced)
    }

    static func dismantleUIView(_ view: LaunchArtworkView, coordinator: ()) {
        view.stop()
    }
}

private final class LaunchArtworkView: UIView {
    private let poster = UIImageView()
    private let movie = AVPlayerLayer()
    private var current: LaunchScene?
    private var isStatic = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        addSubview(poster)
        movie.videoGravity = .resizeAspectFill
        poster.layer.addSublayer(movie)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 横屏时限制裁切，保留竖排书名、插画和耳机。
        let width = min(bounds.width, bounds.height * 0.84)
        poster.frame = CGRect(x: (bounds.width - width) / 2, y: 0,
                              width: width, height: bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        movie.frame = poster.bounds
        CATransaction.commit()
    }

    func show(_ scene: LaunchScene, reduced: Bool) {
        guard scene != current || reduced != isStatic else { return }
        stop()
        current = scene
        isStatic = reduced
        backgroundColor = scene == .night ? UIColor(red: 0.03, green: 0.09, blue: 0.20, alpha: 1)
            : UIColor(red: 0.97, green: 0.94, blue: 0.87, alpha: 1)
        let still = scene.url("jpg").flatMap { UIImage(contentsOfFile: $0.path) }
        guard !reduced, let url = scene.url("mp4") else {
            poster.image = still
            return
        }
        poster.image = Bundle.main.url(forResource: scene.rawValue + "_first", withExtension: "jpg")
            .flatMap { UIImage(contentsOfFile: $0.path) } ?? still
        let player = AVPlayer(url: url)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = false
        movie.player = player
        player.playImmediately(atRate: 1)
    }

    func stop() {
        movie.player?.pause()
        movie.player = nil
    }
}
