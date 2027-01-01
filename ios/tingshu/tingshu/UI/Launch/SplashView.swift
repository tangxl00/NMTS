import SwiftUI

/// NMTS 独立启动画面。使用暂定角色标识并保持静默。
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
            LinearGradient(colors: [Color(red: 1.0, green: 0.98, blue: 0.92),
                                    Color(red: 0.96, green: 0.89, blue: 0.71)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 24) {
                Image("NMTSMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 164, height: 164)
                    .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                    .shadow(color: .brown.opacity(0.12), radius: 20, y: 10)
                    .rotationEffect(.degrees(reduceMotion ? 0 : appeared ? 3 : -3))
                    .scaleEffect(reduceMotion ? 1 : appeared ? 1.04 : 0.94)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.2).repeatForever(autoreverses: true), value: appeared)
                Text("NMTS")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .tracking(6)
                    .foregroundStyle(Color(red: 0.29, green: 0.22, blue: 0.18))
                Text("牛马听书")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Color(red: 0.29, green: 0.22, blue: 0.18))
                Text(["忙完了，听一会儿", "让故事陪你慢下来", "听见每一页", "今天的故事，接着听"][variant])
                    .font(.subheadline)
                    .foregroundStyle(Color(red: 0.45, green: 0.40, blue: 0.33))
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
