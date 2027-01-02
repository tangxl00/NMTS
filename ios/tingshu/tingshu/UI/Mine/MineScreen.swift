import SwiftUI
import SwiftData
import UIKit
import PhotosUI

struct MineScreen: View {
    @Environment(\.appContainer) private var container
    @State private var checkingUpdate = false
    /// v2.0.13：检查更新发现新版本后记住目标版本，在「检查更新」行常驻「有更新」提示。
    /// 值等于当前版本时提示自动消失（升级完成后无需手动清除）。
    @AppStorage("start_tab_v2") private var startup: Int = ContentView.startTab()
    private let tabNames = ["书架", "发现", "热榜", "我的"]
    @AppStorage("updateAvailableVersion") private var updateAvailableVersion = ""
    @State private var updateInfo: UpdateInfo?
    @State private var showUpdateDialog = false
    @Environment(\.colorScheme) private var updateScheme
    private var updateStyle: UpdatePromptStyle { UpdatePromptStyle(scheme: updateScheme) }
    /// 自动检测结果在「我的」页只自动展开一次，避免每次进页重复打云函数。
    @State private var didAutoPresentUpdate = false
    @State private var showingMessage = false
    @State private var updateMessage = ""
    // v2.4.2：「暂不更新」仅当次启动有效——重新进入 App 后失效，正常提示新版本。
    @State private var dismissedVersion = ""
    // v2.0.5：缓存清理模块
    @State private var cacheBytes: Int64 = 0
    @State private var showClearCacheConfirm = false
    @State private var cacheMessage = ""
    @State private var showCacheMessage = false
    // 优化·缓存清理量化：记录上次清理时间与释放量，清理后一并返回给用户。
    @AppStorage("cacheLastClearedAt") private var cacheLastClearedAt: Double = 0
    @AppStorage("cacheLastFreedBytes") private var cacheLastFreedBytes: Int = 0
    // v2.0.7：建议反馈（Telegram Bot 接收）
    @State private var showFeedbackComposer = false
    @State private var feedbackDraft = ""
    @State private var sendingFeedback = false
    @State private var feedbackMessage = ""
    @State private var showFeedbackMessage = false

    /// v2.0.13：记住的版本与当前版本不同即视为有更新（升级后自动消失）。
    private var hasNewerVersion: Bool {
        !updateAvailableVersion.isEmpty && updateAvailableVersion != UpdateInfo.currentVersion
    }

    /// 展示版本号：动态读 Bundle 的 CFBundleShortVersionString / CFBundleVersion，
    /// 与 project.yml 构建设置永远同源，杜绝静态字面量漂移。
    static var displayVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                // v2.4.8 · 听书数据三列卡（大数字 + 小标签，首屏即见）。
                Section("听书数据") {
                    // 优化·数据卡点击进详情：近 7 天趋势
                    NavigationLink {
                        ListeningTrendScreen()
                    } label: {
                        DataCardContent(store: container?.listeningTimeStore)
                    }
                }

                Section("常用") {
                    NmtsAccountEntry()
                    NavigationLink {
                        SourceManageScreen()
                    } label: {
                        Label("云端授权", systemImage: "key.horizontal")
                    }
                    .accessibilityIdentifier("mine_cloud_authorization")
                    NavigationLink("听书历史") {
                        HistoryScreen()
                    }.accessibilityIdentifier("mine_history")
                    Picker("启动页面", selection: $startup) {
                        ForEach(tabNames.indices, id: \.self) { n in Text(tabNames[n]).tag(n) }
                    }.accessibilityIdentifier("mine_startup")
                    NavigationLink("外观模式") {
                        ThemePickerScreen()
                    }
                    NavigationLink("应用图标") {
                        AppIconPickerScreen()
                    }
                    Button {
                        showClearCacheConfirm = true
                    } label: {
                        HStack {
                            Label("清理缓存", systemImage: "trash.circle")
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("当前 \(CacheCleaner.format(cacheBytes))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if cacheLastClearedAt > 0 {
                                    Text("上次清理 \(Self.formatClearDate(cacheLastClearedAt)) · 释放 \(CacheCleaner.format(Int64(cacheLastFreedBytes)))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        // v2.6.2：整行热区，Spacer 空白处也可点
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    Button {
                        showFeedbackComposer = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("建议反馈", systemImage: "envelope")
                            Text("想法与问题，欢迎反馈")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // contentShape(Rectangle()) 让整行成为可点热区。
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }

                Section("关于") {
                    Button {
                        // 手动检查始终可以重新打开本次已暂缓的版本。
                        dismissedVersion = ""
                        Task { await checkUpdate() }
                    } label: {
                        HStack {
                            Label(checkingUpdate ? "正在检查…" : "检查更新", systemImage: "arrow.triangle.2.circlepath")
                            if hasNewerVersion {
                                Text("有更新")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange)
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            if checkingUpdate {
                                ProgressView()
                            } else {
                                Text("当前 v\(Self.displayVersion)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        // v2.6.2：整行热区，Spacer 空白处也可点
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .disabled(checkingUpdate)

                    if showUpdateDialog, let info = updateInfo {
                        updateDialog(info)
                            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                    NavigationLink("免责声明") {
                        DisclaimerScreen()
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                cacheBytes = CacheCleaner.cacheSizeBytes()
                // 冷启动/开屏预加载已检测到新版本（红点），进入「我的」时展开卡片提示。
                // 用户点过「暂不更新」的同版本不再自动展开；每个页面实例只自动展开一次。
                if hasNewerVersion, !didAutoPresentUpdate,
                   dismissedVersion != updateAvailableVersion, updateInfo == nil {
                    didAutoPresentUpdate = true
                    Task { await checkUpdate() }
                }
            }
        }
        .alert("检查更新", isPresented: $showingMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(updateMessage)
        }
        // v2.0.7：建议反馈编辑面板 + 发送结果
        .sheet(isPresented: $showFeedbackComposer) {
            FeedbackComposerView(draft: $feedbackDraft,
                                 isSending: $sendingFeedback,
                                 onSend: { submitFeedback() },
                                 onSendWithImage: { data in submitFeedback(imageData: data) })
        }
        .alert("建议反馈", isPresented: $showFeedbackMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(feedbackMessage)
        }
        // v2.0.5：缓存清理确认 + 结果提示
        .alert("清理缓存", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) {
                let freed = CacheCleaner.clear()
                cacheBytes = CacheCleaner.cacheSizeBytes()
                cacheLastFreedBytes = Int(freed)
                cacheLastClearedAt = Date().timeIntervalSince1970
                cacheMessage = "已释放 \(CacheCleaner.format(freed)) 缓存\n上次清理：\(Self.formatClearDate(cacheLastClearedAt))"
                showCacheMessage = true
            }
        } message: {
            Text("将清理临时缓存（音频预取、封面图片、发现缓存），不影响已添加的离线下载与收听记录。")
        }
        .alert("清理缓存", isPresented: $showCacheMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(cacheMessage)
        }
    }

    @MainActor
    private func checkUpdate() async {
        guard !checkingUpdate else { return }
        checkingUpdate = true
        defer { checkingUpdate = false }
        do {
            let info = try await AppUpdate.check()
            updateInfo = info
            if info.hasNewer {
                // v2.2.1：记住目标版本，「检查更新」行常驻「有更新」提示
                updateAvailableVersion = info.displayVersion
                // v2.4.2：「暂不更新」仅当次有效——同版本本次启动内不再弹卡片，
                // 也不弹「已暂不更新」提醒窗（用户反馈重复打扰）。
                showUpdateDialog = dismissedVersion != info.displayVersion
            } else {
                showUpdateDialog = false
                updateAvailableVersion = ""
                updateMessage = "已是最新版本 v\(UpdateInfo.currentVersion) · 中转加速，GitHub 归档"
                showingMessage = true
            }
        } catch {
            updateMessage = error.localizedDescription
            showingMessage = true
        }
    }

    @MainActor
    private func submitFeedback(imageData: Data? = nil) {
        if let data = imageData {
            sendingFeedback = true
            Task {
                defer { sendingFeedback = false }
                do {
                    try await FeedbackService.sendPhoto(feedbackDraft, imageData: data)
                    feedbackDraft = ""
                    showFeedbackComposer = false
                    feedbackMessage = "反馈已发送，感谢你的建议"
                } catch {
                    feedbackMessage = "发送失败：\(error.localizedDescription)"
                }
                showFeedbackMessage = true
            }
            return
        }
        guard !sendingFeedback else { return }
        let text = feedbackDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            feedbackMessage = "请先输入反馈内容"
            showFeedbackMessage = true
            return
        }
        // v2.2.6：反馈框即授权码入口——粘贴 eyJ 三段式 JWT 提交时本地保存，
        // 不上传 Telegram（token 只留在用户设备）；下次启动生效，一次配置永久有效。
        // v2.3.0：保存前先做严格长度校验（332 字符 + 三段 36/251/43）。
        // v2.2.8 的 isWellFormed 放过了 331 错版，这里用 isExact 在验签前就拦截，
        // 并把实际字符数/三段长度回显给用户，直接指出差在哪里。
        if let jwt = GatewayTokenStore.extractJWT(from: text) {
            guard GatewayTokenStore.isExact(jwt) else {
                feedbackMessage = "授权码不完整：" + GatewayTokenStore.diagnostic(jwt)
                showFeedbackMessage = true
                return
            }
            feedbackDraft = ""
            showFeedbackComposer = false
            // v2.3.4：本地强校验通过即保存，验签不阻断。
            // v2.3.3 曾改为「只有网关验签通过才落库」，但验签依赖固定章节
            // section=29506622，该章节一旦失效返回 403 → verify 判 unknown →
            // 拒绝保存，连完全正确的授权码都存不进去，播放时报「尚未设置授权码」。
            // 现改为纯本地 isExact 强校验（332 字符/三段 36-251-43/HS256/32 字节签名/
            // uid 非空/exp 未过期）通过即保存，不依赖任何外网章节；
            // 单字符替换等漏网坏码由播放时的 401 TOKEN_INVALID 自动清除兜底。
            GatewayTokenStore.save(jwt)
            feedbackMessage = "授权码已保存，重启 App 后生效"
            showFeedbackMessage = true
            return
        }
        sendingFeedback = true
        Task {
            defer { sendingFeedback = false }
            do {
                try await FeedbackService.send(text)
                feedbackDraft = ""
                showFeedbackComposer = false
                feedbackMessage = "反馈已发送，感谢你的建议"
            } catch {
                feedbackMessage = "发送失败：\(error.localizedDescription)"
            }
            showFeedbackMessage = true
        }
    }

    /// 宽限期使用原来的页内卡片。长发布说明可在卡片内滚动，按钮始终紧随其后。
    private func updateDialog(_ info: UpdateInfo) -> some View {
        VStack(spacing: 0) {
            Text("发现新版本")
                .font(.title2.bold())
                .foregroundStyle(updateStyle.title)
                .accessibilityAddTraits(.isHeader)
            Text("v\(UpdateInfo.currentVersion)  →  v\(info.displayVersion)")
                .font(.body.monospacedDigit())
                .foregroundStyle(updateStyle.detail)
                .padding(.top, 14)
            VStack(alignment: .leading, spacing: 15) {
                Text("更新内容")
                    .font(.subheadline.bold())
                    .foregroundStyle(updateStyle.title)
                ScrollView {
                    Text(info.changelog.isEmpty ? "暂无更新说明" : info.changelog)
                        .font(.subheadline)
                        .foregroundStyle(updateStyle.detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: 42, idealHeight: 90, maxHeight: 180)
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.top, 28)

            VStack(spacing: 0) {
                IPAUpdateActions(info: info)
                    .id(info.ipaUrl)
                Button {
                    dismissedVersion = info.displayVersion
                    showUpdateDialog = false
                } label: {
                    Text("暂不更新")
                        .foregroundStyle(updateStyle.detail)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(Rectangle())
                }
            }
            .font(.callout)
            .buttonStyle(.plain)
            .padding(.horizontal, 7)
            .padding(.top, 36)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 18)
        .padding(.top, 26)
        .padding(.bottom, 12)
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    /// 优化·缓存量化：时间戳格式化
    static func formatClearDate(_ ts: Double) -> String {
        guard ts > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: ts)
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }


    func formatTime(_ ms: Int64) -> String {
        let sec = ms / 1000
        let h = sec / 3600
        let m = (sec % 3600) / 60
        if h > 0 { return "\(h)小时\(m)分" }
        return "\(m)分钟"
    }
}

/// 普通与强制更新共用。仅用户点下载或复制时才发起选线，检查更新本身不耗测速流量。
struct IPAUpdateActions: View {
    let info: any IPADownloadSource
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var mirrorIndex = IPADownloadRoutes.automatic
    @State private var pending: Task<Void, Never>?
    @State private var message = ""
    @StateObject private var ipaDownloader = IPADownloadManager()
    @State private var showIPAShare = false
    @State private var paused = false
    @State private var missingMetadata = false

    private var primaryTitle: String {
        if pending != nil {
            if case .downloading = ipaDownloader.phase { return "暂停下载" }
            return "正在选择线路…"
        }
        switch ipaDownloader.phase {
        case .ready: return "保存或分享 IPA"
        case .failed: return "重新下载"
        default: return paused ? "继续下载" : "立即更新"
        }
    }

    private func label(_ index: Int) -> String {
        let candidates = info.ipaCandidates
        guard candidates.indices.contains(index) else { return "自动选线" }
        if candidates[index] == info.ipaUrl { return "GitHub 直链" }
        if candidates[index].hasPrefix(DownloadMirrors.backupPrefix) { return "备用 gh-proxy.org" }
        return URL(string: candidates[index])?.host ?? "加速镜像 \(index + 1)"
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                if pending != nil { cancel() }
                else if case .ready = ipaDownloader.phase { showIPAShare = true }
                else { openDownload(for: info) }
            } label: {
                UpdatePrimaryLabel(title: primaryTitle)
            }
            .accessibilityIdentifier(info is ForcedUpdate ? "forcedUpdate.download" : "update.download")
            .accessibilityHint("下载并校验 IPA，保存后需自签安装。")
            .padding(.bottom, 8)
            if case .downloading(let index, let count) = ipaDownloader.phase {
                ProgressView(value: ipaDownloader.progress).tint(UpdatePromptStyle.blue)
                Text("线路 \(index)/\(count) · \(Int(ipaDownloader.progress * 100))%")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Menu {
                Picker("下载源", selection: $mirrorIndex) {
                    Text("自动选线").tag(IPADownloadRoutes.automatic)
                    ForEach(info.ipaCandidates.indices, id: \.self) { index in
                        Text(label(index)).tag(index)
                    }
                }
                Button {
                    openDownload(for: info, copy: true)
                } label: {
                    Label("复制下载链接", systemImage: "doc.on.doc")
                }
                Button {
                    let link = info.ipaUrl ?? info.htmlUrl
                    openDownload(for: info, direct: link)
                } label: {
                    Text("GitHub 备用直链")
                }
                Button("在浏览器中下载") {
                    openDownload(for: info, browser: true)
                }
                if info.htmlUrl.hasPrefix("https://github.com/tangxl00/NMTS/releases/"),
                   let page = URL(string: info.htmlUrl) {
                    Link("查看发布说明", destination: page)
                }
            } label: {
                HStack(spacing: 6) {
                    Text("备用下载")
                    Text("· \(label(mirrorIndex))")
                    Image(systemName: "chevron.down").font(.caption)
                }
                .foregroundStyle(UpdatePromptStyle(scheme: scheme).link)
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(Rectangle())
            }
            .disabled(pending != nil)
            .accessibilityHint("切换下载源或复制 IPA 下载链接，下载后需自签安装。")
            if missingMetadata {
                Text("未能取得此版本的校验信息，已停止下载。可重试，或用浏览器下载后自行核对文件。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("在浏览器中下载") { openDownload(for: info, browser: true) }
                    .frame(minHeight: 44)
            } else if case .failed(let reason) = ipaDownloader.phase, message.isEmpty {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            } else if !message.isEmpty {
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            } else if pending == nil {
                Text("下载后保存到「文件」或交给自签工具安装。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $showIPAShare) {
            if case .ready(let file) = ipaDownloader.phase { IPAShareSheet(fileURL: file) }
        }
        .onChange(of: mirrorIndex) { _, _ in message = "" }
        .onChange(of: phase) { _, next in if next == .background { cancel() } }
        .onDisappear { cancel() }
    }

    private func cancel() {
        guard let task = pending else { return }
        if case .downloading = ipaDownloader.phase {
            paused = true
            message = "已暂停，继续时会从保存的进度下载。"
            ipaDownloader.reset()
        }
        task.cancel()
        pending = nil
    }

    @MainActor
    private func openDownload(for info: any IPADownloadSource, copy: Bool = false,
                              direct: String? = nil, browser: Bool = false) {
        guard pending == nil, phase == .active else { return }
        missingMetadata = false
        let candidates = info.ipaCandidates
        guard let raw = info.ipaUrl, IPADownloadRoutes.isRelease(raw), let original = URL(string: raw),
              candidates == DownloadMirrors.candidates(for: raw) else {
            message = "未找到有效的 IPA 下载地址，请重新检查更新。"
            return
        }
        let link = candidates.indices.contains(mirrorIndex) ? candidates[mirrorIndex] : nil
        let preferred = (direct ?? link).flatMap { URL(string: $0) }
        let urls = candidates.compactMap { URL(string: $0) }
        let known = info.ipaAsset
        message = ""
        pending = Task { @MainActor in
            defer { if !Task.isCancelled { pending = nil } }
            if !copy && direct == nil && !browser {
                async let metadata = IPAReleaseAsset.resolve(direct: original, known: known)
                let routes = await IPADownloadRoutes.ordered(urls, preferred: preferred)
                let asset = await metadata
                guard !Task.isCancelled, phase == .active else { return }
                guard let asset else {
                    missingMetadata = true
                    return
                }
                paused = false
                await ipaDownloader.download(routes: preferred.map { [$0] } ?? routes, direct: original,
                                             expectedSize: asset.size, sha256: asset.sha256)
                guard !Task.isCancelled, phase == .active else { return }
                if case .ready = ipaDownloader.phase { showIPAShare = true }
                return
            }
            let ordered = await IPADownloadRoutes.ordered(urls, preferred: preferred)
            guard !Task.isCancelled, phase == .active, let first = ordered.first else { return }
            if copy {
                UIPasteboard.general.string = first.absoluteString
                message = "已复制 \(first.host ?? "") 下载链接"
                return
            }
            let opened = await IPADownloadRoutes.openFirst(ordered) { u in
                await UIApplication.shared.open(u)
            }
            if !Task.isCancelled, opened == nil {
                message = "无法打开浏览器，请从备用下载复制链接。"
            }
        }
    }
}

/// v2.5.9：应用图标选择（经典 + 9 款备选，截图式缩略图列表）
struct AppIconPickerScreen: View {
    @Environment(\.appContainer) private var container
    @State private var showError = false

    private var iconMode: Int {
        container?.appIconStore.iconMode ?? 0
    }

    var body: some View {
        List {
            ForEach(AppIconStore.options) { option in
                iconRow(option)
            }
        }
        .navigationTitle("应用图标")
        .alert("切换失败", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("系统未能更换图标，请稍后重试。")
        }
    }

    private func iconRow(_ option: AppIconOption) -> some View {
        let selected = iconMode == option.id
        return Button {
            container?.appIconStore.select(option.id) { _ in
                showError = true
            }
        } label: {
            HStack(spacing: 14) {
                Image(option.thumbName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
                    )
                Text(option.title)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .listRowBackground(
            Group { if selected { Color.accentColor.opacity(0.12) } }
        )
    }
}

struct ThemePickerScreen: View {
    @Environment(\.appContainer) private var container

    private var themeMode: Int {
        container?.themeStore.themeMode ?? ThemeStore.MODE_FOLLOW_SYSTEM
    }

    var body: some View {
        List {
            themeRow("浅色", mode: ThemeStore.MODE_LIGHT)
            themeRow("深色", mode: ThemeStore.MODE_DARK)
            themeRow("跟随系统", mode: ThemeStore.MODE_FOLLOW_SYSTEM)
        }
        .navigationTitle("外观模式")
    }

    /// 统一选择行：按压反馈（.pressable）+ 选中高亮底色，选中态与按压态可区分
    private func themeRow(_ title: String, mode: Int) -> some View {
        let selected = themeMode == mode
        return Button {
            container?.themeStore.setMode(mode)
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .listRowBackground(
            Group { if selected { Color.accentColor.opacity(0.12) } }
        )
    }
}

extension View {
    func checkmark(_ show: Bool) -> some View {
        HStack {
            self
            Spacer()
            if show { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }
    }
}


// v2.0.7：建议反馈编辑面板
struct FeedbackComposerView: View {
    @Binding var draft: String
    @Binding var isSending: Bool
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// 优化·建议反馈加图片
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var attachedImage: UIImage?
    @State private var imageData: Data?
    var onSendWithImage: ((Data) -> Void)? = nil

    /// v2.3.0：反馈框内即时严格诊断——粘贴过程中就显示字符数/三段长度是否达标。
    private var tokenDiagnostic: String? {
        guard let jwt = GatewayTokenStore.extractJWT(from: draft) else { return nil }
        return GatewayTokenStore.diagnostic(jwt)
    }

    private var tokenIsExact: Bool {
        guard let jwt = GatewayTokenStore.extractJWT(from: draft) else { return false }
        return GatewayTokenStore.isExact(jwt)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("写下你的建议或问题，我们会通过 Telegram 收到。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $draft)
                    .frame(minHeight: 160)
                    .padding(8)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                // 优化·建议反馈加图片
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(attachedImage == nil ? "添加图片（可选）" : "更换图片",
                          systemImage: "photo")
                        .font(.caption)
                }
                .onChange(of: selectedPhoto) { _, newItem in
                    Task {
                        guard let data = try? await newItem?.loadTransferable(type: Data.self) else { return }
                        imageData = data
                        attachedImage = UIImage(data: data)
                    }
                }
                if let img = attachedImage {
                    HStack(spacing: 8) {
                        Image(uiImage: img)
                            .resizable().scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("已附图片").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("移除") {
                            attachedImage = nil; imageData = nil; selectedPhoto = nil
                        }.font(.caption)
                    }
                }
                if let diagnostic = tokenDiagnostic {
                    Text(diagnostic)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tokenIsExact ? Color.green : Color.red)
                }
                Spacer()
            }
            .padding(16)
            .navigationTitle("建议反馈")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        if let data = imageData { onSendWithImage?(data) } else { onSend() }
                    }
                        .disabled(isSending)
                }
            }
            .overlay {
                if isSending { ProgressView().scaleEffect(1.2) }
            }
        }
    }
}



// 优化·数据卡详情：近 7 天收听趋势
struct ListeningTrendScreen: View {
    @Environment(\.appContainer) private var container

    private var days: [(day: String, ms: Int64)] {
        container?.listeningTimeStore.lastNDays(7) ?? []
    }

    var body: some View {
        List {
            Section("近 7 天") {
                ForEach(days, id: \.day) { item in
                    HStack {
                        Text(Self.shortDay(item.day))
                            .frame(width: 52, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.accentColor.opacity(0.12))
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.accentColor)
                                    .frame(width: Self.barWidth(ms: item.ms, maxWidth: geo.size.width,
                                                                 maxMs: days.map { $0.ms }.max() ?? 1))
                            }
                        }
                        .frame(height: 14)
                        Text(formatTime(item.ms))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 62, alignment: .trailing)
                    }
                }
            }
        }
        .navigationTitle("收听趋势")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func shortDay(_ day: String) -> String {
        let parts = day.split(separator: "-")
        guard parts.count == 3 else { return day }
        return "\(parts[1])/\(parts[2])"
    }

    static func barWidth(ms: Int64, maxWidth: CGFloat, maxMs: Int64) -> CGFloat {
        guard maxMs > 0 else { return 0 }
        return maxWidth * CGFloat(Double(ms) / Double(maxMs))
    }

    func formatTime(_ ms: Int64) -> String {
        let sec = ms / 1000
        let h = sec / 3600
        let m = (sec % 3600) / 60
        if h > 0 { return "\(h)h\(m)m" }
        return "\(m)m"
    }
}



/// 优化·数据卡内容：拆成独立视图，降低 SwiftUI 类型检查负担。
private struct DataCardContent: View {
    let store: ListeningTimeStore?

    var body: some View {
        HStack(spacing: 0) {
            cell(title: "总时长", value: formatTime(store?.totalMs ?? 0))
            cell(title: "今日时长", value: formatTime(store?.todayMs ?? 0))
            cell(title: "连续听书", value: "\(store?.streakDays ?? 0) 天")
        }
        .padding(.vertical, 4)
    }

    private func cell(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.headline)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func formatTime(_ ms: Int64) -> String {
        let sec = ms / 1000
        let h = sec / 3600
        let m = (sec % 3600) / 60
        if h > 0 { return "\(h)小时\(m)分" }
        return "\(m)分钟"
    }
}
