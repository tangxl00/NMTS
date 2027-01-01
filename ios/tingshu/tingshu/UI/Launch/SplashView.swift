import SwiftUI

/// NMTS 独立启动画面。原生绘制且静默，不影响收听音频会话。
struct SplashView: View {
    let onDone: () -> Void
    @Binding var isReady: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var variant = Int.random(in: 0..<4)
    @State private var appeared = false
    private static let totalTicks = 60
    private static let minTicks = 16

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.10, blue: 0.16),
                                    Color(red: 0.02, green: 0.24, blue: 0.28)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 24) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 76, weight: .medium))
                    .foregroundStyle(Color(red: 0.33, green: 0.89, blue: 0.77))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "headphones")
                            .font(.system(size: 42, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 24, y: 13)
                    }
                    .rotationEffect(.degrees(reduceMotion ? 0 : appeared ? 3 : -3))
                    .scaleEffect(reduceMotion ? 1 : appeared ? 1.04 : 0.94)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.2).repeatForever(autoreverses: true), value: appeared)
                Text("NMTS")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .tracking(6)
                    .foregroundStyle(.white)
                Text("牛马听书")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white)
                Text(["忙完了，听一会儿", "让故事陪你慢下来", "听见每一页", "今天的故事，接着听"][variant])
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("牛马听书 NMTS")
            .accessibilityIdentifier("splash_logo")
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("splash_step")
        .onAppear { appeared = true }
        .task {
            let clock = ContinuousClock()
            let start = clock.now
            for tick in 1...Self.totalTicks {
                do {
                    try await clock.sleep(until: start.advanced(by: .nanoseconds(tick * 50_000_000)))
                } catch { return }
                if Task.isCancelled { return }
                if tick >= Self.minTicks, isReady { break }
            }
            await MainActor.run { onDone() }
        }
    }
}
