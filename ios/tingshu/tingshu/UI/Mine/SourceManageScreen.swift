import SwiftUI

/// 音源管理（P1-3）：开关状态经 SourceEnabledStore 持久化到 UserDefaults（source_enabled_ 前缀）。
/// build 22 · 对齐安卓 v1.3.3：开关真正控制「哪些音源参与搜索聚合」
/// （搜索页/发现页搜索均读 SourceEnabledStore 启用集）；
/// 至少保留一个启用源（关闭最后一个搜索源时拒绝并提示，对齐安卓 toggleSource）；
/// 「导入」不参与搜索聚合，开关行保留并如实标注。
///
/// v1.4.2 · 音源连通性检测：对每个参与搜索的音源发起一次轻量真实请求，
/// 可用显示绿色延迟毫秒数、不可用标红「不可用」。
/// 各源并发、10 秒超时、失败不重试；瞬时状态不持久化，
/// 重新点「检测」重测；「导入」为本地源不参与检测，如实标注。
///
/// build 45 · 反馈 3：悦听有声书（ytysxs）全链摘除（用户点名删除）——
/// 安全验证区块（入口/状态/verify sheet/KeychainTokenStore 依赖）与
/// 音源行整体删除；存量书架 ytysxs 来源的书保留可读、播放时按
/// describePlaybackError 字符串兼容提示「源已下架」。
struct SourceManageScreen: View {
    @State private var model = SourceManageModel()
    @Environment(\.appContainer) private var appContainer
    /// v1.4.2：进入页面自动检测一次（手动「检测」可随时重测）
    @State private var didAutoProbe = false

    @AppStorage(RemoteSources.revisionKey) private var revision = 0
    @State private var refreshing = false
    @State private var message = ""
    @State private var accessCode = ""
    @State private var hasSavedAccessCode = false
    @State private var accessCodeMessage = ""
    @State private var savingAccessCode = false
    @State private var accessCodeIsError = false
    @State private var showingAccessCodeSaved = false
    @FocusState private var accessCodeFocused: Bool

    var body: some View {
        List {
            Section {
                SecureField(hasSavedAccessCode ? "已保存，输入新授权码可替换" : "输入个人云端授权码", text: $accessCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($accessCodeFocused)
                    .onSubmit { saveAccessCode() }
                    .disabled(savingAccessCode)
                    .privacySensitive()
                    .accessibilityIdentifier("cloud_access_code")
                HStack {
                    Button { saveAccessCode() } label: {
                        HStack(spacing: 6) {
                            if savingAccessCode { ProgressView().controlSize(.small) }
                            Text(savingAccessCode ? "正在验证…" : "验证并保存")
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("cloud_access_save")
                    .disabled(savingAccessCode || accessCode.isEmpty)
                    Spacer()
                    Button("清空", role: .destructive) { clearAccessCode() }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cloud_access_clear")
                        .disabled(savingAccessCode || (!hasSavedAccessCode && accessCode.isEmpty))
                }
                .buttonStyle(.borderless)
                Text(accessCodeMessage.isEmpty ? (hasSavedAccessCode ? "已保存个人云端授权" : "尚未保存云端授权") : accessCodeMessage)
                    .accessibilityIdentifier("cloud_access_status")
                    .font(.footnote)
                    .foregroundStyle(accessCodeIsError ? Color.red : Color.secondary)
            } header: {
                Text("个人云端授权")
            } footer: {
                Text("填写 Cloud Shell 输出的「手机授权码」，不要填 64 位云端摘要或 Cookie。验证成功后保存在本机钥匙串。")
            }
            Section {
                Button {
                    refreshing = true
                    Task {
                        let success = await RemoteSources.shared.refresh()
                        message = success ? "已同步最新清单" : "刷新失败，继续使用当前清单"
                        refreshing = false
                        if success, let container = appContainer { await model.probeAll(router: container.sourceRouter) }
                    }
                } label: {
                    HStack {
                        Text(revision == 0 ? "内置音源清单" : "音源清单 v\(revision)")
                        Spacer()
                        Text(refreshing ? "刷新中…" : "刷新")
                    }
                }.disabled(refreshing)
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                ForEach(SourceRegistry.visible(model.rows.map(\.id)).compactMap { id in
                    model.rows.first(where: { $0.id == id })
                }) { row in
                    Toggle(isOn: Binding(
                        get: { model.isEnabled(row.id) },
                        set: { model.setEnabled(row.id, $0) }
                    )) {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.name)
                                if row.id != SourceRegistry.IMPORT {
                                    if let ms = SearchLatency.shared.milliseconds[row.id] {
                                        Text(ms < 0 ? "上次搜索不可用" : "上次搜索 \(ms) ms")
                                            .font(.caption2)
                                            .foregroundStyle(ms < 0 ? Color.red : ms >= 2000 ? Color.orange : Color.secondary)
                                    } else {
                                        Text("尚未搜索").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if let note = row.note {
                                Text("（\(note)）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            probeBadge(row.id)
                        }
                    }
                }
            } header: {
                Text("选择搜索时使用的音源")
            } footer: {
                if model.lastToggleRejected {
                    Text("至少保留一个音源")
                } else {
                    Text("检测仅确认目录连接，不能代表章节可播放；重新点右上角「检测」可重测")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("云端授权")
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("检测") {
                    startProbing()
                }
            }
        }
        .task {
            hasSavedAccessCode = NMTSAccessCodeStore.token != nil
            guard !didAutoProbe, hasSavedAccessCode, !NMTSCloud.isOfflineUITest else { return }
            didAutoProbe = true
            startProbing()
        }
        .alert("云端授权已验证并保存", isPresented: $showingAccessCodeSaved) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("个人接入权限和目录连接已验证。章节播放仍需内容平台提供可用地址。")
        }
    }

    private func saveAccessCode() {
        guard !savingAccessCode else { return }
        accessCodeFocused = false
        let candidate: String
        do {
            candidate = try NMTSAccessCodeStore.validatedInput(accessCode)
        } catch {
            accessCodeMessage = error.localizedDescription
            accessCodeIsError = true
            return
        }
        savingAccessCode = true
        accessCodeIsError = false
        accessCodeMessage = "正在验证个人授权和云端目录，请稍候…"
        Task { @MainActor in
            defer { savingAccessCode = false }
            do {
                try await XimalayaAdapter.validateAccessCode(candidate)
                try NMTSAccessCodeStore.save(candidate)
                accessCode = ""
                hasSavedAccessCode = true
                accessCodeMessage = "云端授权已验证并保存；具体章节仍由内容平台校验访问权限"
                accessCodeIsError = false
                showingAccessCodeSaved = true
                startProbing()
            } catch let error as NMTSCloud.ServiceError {
                accessCodeIsError = true
                accessCodeMessage = error.status == 401
                    ? "授权码不匹配，请填写与云端摘要对应的手机授权码原文" : error.localizedDescription
            } catch let error as NMTSAccessCodeStore.KeychainError {
                accessCodeIsError = true
                accessCodeMessage = error.localizedDescription
            } catch is DecodingError {
                accessCodeIsError = true
                accessCodeMessage = "云端已响应，但目录数据格式异常，请稍后重试"
            } catch let error as URLError {
                accessCodeIsError = true
                accessCodeMessage = NMTSCloud.networkFailureMessage(error)
            } catch {
                accessCodeIsError = true
                accessCodeMessage = "云端授权暂时无法验证，原有授权保持不变"
            }
        }
    }

    private func clearAccessCode() {
        do {
            try NMTSAccessCodeStore.clear()
            accessCode = ""
            hasSavedAccessCode = false
            accessCodeMessage = "云端授权已清空"
            accessCodeIsError = false
        } catch {
            accessCodeMessage = "授权码清空失败，请重试"
            accessCodeIsError = true
        }
    }

    private func startProbing() {
        guard !NMTSCloud.isOfflineUITest, let container = appContainer else { return }
        Task {
            await model.probeAll(router: container.sourceRouter)
            // v2.3.2：瞬时抖动不再直接标红——
            // 对首轮「不可用」的源静默重试一次，两次都失败才维持不可用。
            await model.retryUnavailable(router: container.sourceRouter)
        }
    }

    /// v1.4.2：行内检测状态徽标——绿延迟 / 红「不可用」/ 检测中小菊花
    /// build 45 · 反馈 3：悦听摘除后不再有反爬验证源，「需验证」态一并删除。
    @ViewBuilder
    private func probeBadge(_ id: String) -> some View {
        switch model.probe(for: id) {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text("检测中")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .ok(let ms):
            Text(ms >= 2000 ? "目录较慢 · \(ms) ms" : "目录正常 · \(ms) ms")
                .font(.caption)
                .foregroundStyle(ms >= 2000 ? Color.orange : Color.green)
        case .unavailable:
            Text("不可用")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

@Observable
final class SourceManageModel {
    struct Row: Identifiable {
        let id: String
        let name: String
        /// build 22：不参与搜索聚合的源（导入）——UI 如实标注
        /// v1.4.2：本地导入源同样不参与连通性检测
        let note: String?
    }

    let store = SourceEnabledStore()
    var rows: [Row] {
        guard let config = RemoteSources.shared.current else { return defaults }
        return (config.ordered(discover: true) + [SourceRegistry.IMPORT]).map { id in
            Row(id: id, name: SourceRegistry.displayName(src: id), note: defaults.first { $0.id == id }?.note)
        }
    }
    // v2.8.3（NMTS）：仅保留喜马拉雅FM；导入为本地功能入口。
    private let defaults: [Row] = [
        Row(id: SourceRegistry.XIMALAYA_FM, name: "喜马拉雅FM", note: "个人云端授权"),
        Row(id: SourceRegistry.IMPORT, name: "导入", note: "不参与搜索与检测"),
    ]

    /// build 22：最后一次切换被「至少保留一个」保护拒绝（UI 短暂提示，对齐安卓 lastToggleRejected）
    private(set) var lastToggleRejected = false

    // MARK: - v1.4.2 连通性检测（瞬时状态，不持久化）

    /// 各源检测结果（未检测的源不在表内，probe(for:) 兜底 .idle）
    private(set) var probes: [String: SourceProbe] = [:]

    func probe(for id: String) -> SourceProbe {
        probes[id] ?? .idle
    }

    /// 并发检测全部参与搜索的音源（导入除外）——单源 10s 超时、失败不重试、不轰炸。
    /// @MainActor：probes 写入全部落主线程，行内状态随结果逐个刷新。
    @MainActor
    func probeAll(router: SourceRouter) async {
        let targets = rows.map(\.id).filter { $0 != SourceRegistry.IMPORT }
        for id in targets {
            probes[id] = .checking
        }
        await withTaskGroup(of: (String, SourceProbe).self) { group in
            for id in targets {
                group.addTask {
                    await (id, Self.probeOne(router: router, id: id))
                }
            }
            for await (id, result) in group {
                probes[id] = result
            }
        }
    }

    /// v2.3.2：首轮探测后对「不可用」的源静默重试一次，
    /// 仅两次都失败才维持不可用，消除瞬时抖动导致的误报「不可用」。
    @MainActor
    func retryUnavailable(router: SourceRouter) async {
        let failed = rows.map(\.id).filter { $0 != SourceRegistry.TINGYOU && probes[$0] == .unavailable }
        guard !failed.isEmpty else { return }
        await withTaskGroup(of: (String, SourceProbe).self) { group in
            for id in failed {
                group.addTask {
                    await (id, Self.probeOne(router: router, id: id))
                }
            }
            for await (id, result) in group {
                if result != .unavailable {
                    probes[id] = result
                }
            }
        }
    }

    private enum ProbeOutcome {
        case ok
        case failed
    }

    /// 单源探测：各源最轻真实接口各发一次请求，与 10s 超时竞速（先到者胜，输者取消）。
    /// 接口选择原则：一次、轻量、能证明「可用」（成功解析出真实数据）而非只 ping 通——
    /// 听友需要榜单和真实目录均有效，预留 25 秒覆盖云端冷启动。B站使用首个分类页。
    /// build 45 · 反馈 3：悦听探测分支与 AntibotException 捕获删除。
    private static func probeOne(router: SourceRouter, id: String) async -> SourceProbe {
        let clock = ContinuousClock()
        let start = clock.now
        let outcome: ProbeOutcome = await withTaskGroup(of: ProbeOutcome.self) { group in
            group.addTask {
                do {
                    switch id {
                    case let key where key == SourceRegistry.XM_RSS || key == SourceRegistry.LIZHI_RSS || key.hasPrefix("gw_"):
                        _ = try await router.discoverCategory(src: id, categoryId: "probe", page: 1)
                    case SourceRegistry.TINGYOU:
                        try await router.probeTingyou()
                    case SourceRegistry.CHILDREN:
                        _ = try await router.discoverCategory(src: id, categoryId: "recommend", page: 1)
                    case SourceRegistry.BILI:
                        _ = try await router.discoverCategory(src: id, categoryId: "hot", page: 1)
                    case SourceRegistry.YTYSXS:
                        // v2.0.2：本地索引分类，零网络——恒可用（只要索引随包）
                        _ = try await router.discoverCategory(src: id, categoryId: "yanqing", page: 1)
                    case SourceRegistry.QINGTING, SourceRegistry.WUYU_QINGTING:
                        // v2.0.13：站点分类 JSON 探测（小说 521）；v2.2.4 新入口同链路。
                        _ = try await router.discoverCategory(src: id, categoryId: "521", page: 1)
                    case SourceRegistry.TINGYOU_QINGTING:
                        // v2.3.9：teller 分离源必须显式列出——此前落 default 直接 .failed，
                        // 导致音源检测恒显示「不可用」（Android 同链路走 discoverCategory）。
                        _ = try await router.discoverCategory(src: id, categoryId: "recommend", page: 1)
                    case SourceRegistry.XIMALAYA_FM:
                        _ = try await router.discoverCategory(src: id, categoryId: "3", page: 1)
                    default:
                        return .failed
                    }
                    return .ok
                } catch {
                    return .failed
                }
            }
            group.addTask {
                // 超时会取消仍在跑的请求；听友需要两次串行请求，使用独立预算。
                try? await Task.sleep(for: id == SourceRegistry.TINGYOU ? APIClient.tingyouProbeTimeout : .seconds(10))
                return .failed
            }
            let first = await group.next() ?? .failed
            group.cancelAll()
            return first
        }
        let elapsed = clock.now - start
        let ms = elapsedMs(elapsed)
        switch outcome {
        case .ok:
            return .ok(ms: ms)
        case .failed:
            return .unavailable
        }
    }

    private static func elapsedMs(_ d: Duration) -> Int {
        let comps = d.components
        // build 41 · P2：分母 10^12（attosecond→微秒）误标毫秒，延迟显示放大 1000 倍
        //（截图 375,625ms 实为 375.625ms）——修正为 10^15（attosecond→毫秒）。
        return Int(comps.seconds) * 1000 + Int(comps.attoseconds / 1_000_000_000_000_000)
    }

    private var enabledMap: [String: Bool] = [:]
    /// 拒绝提示自动消退的 Task（新一轮切换前取消旧的）
    private var clearRejectedTask: Task<Void, Never>?

    init() {
        for row in rows {
            enabledMap[row.id] = store.isEnabled(row.id)
        }
    }

    func isEnabled(_ id: String) -> Bool {
        enabledMap[id] ?? store.isEnabled(id)
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        // build 22 · 对齐安卓 toggleSource：关闭最后一个启用的搜索源时拒绝（定向守卫）
        guard store.setEnabledGuarded(id, enabled) else {
            lastToggleRejected = true
            enabledMap[id] = store.isEnabled(id) // 同步回真实状态（Toggle 不停留 in-between）
            clearRejectedTask?.cancel()
            clearRejectedTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { lastToggleRejected = false }
            }
            return
        }
        lastToggleRejected = false
        enabledMap[id] = store.isEnabled(id)
    }
}

/// v1.4.2 · 音源连通性检测结果（瞬时状态，不持久化）
/// build 45 · 反馈 3：needsVerify 态随悦听源一并删除（不再有反爬验证源）。
enum SourceProbe: Equatable {
    /// 未检测
    case idle
    /// 检测中
    case checking
    /// 可用（延迟毫秒数：请求发起到成功响应）
    case ok(ms: Int)
    /// 不可用（请求失败或 10s 超时）
    case unavailable
}
