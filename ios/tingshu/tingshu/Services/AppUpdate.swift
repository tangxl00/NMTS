import Foundation

/// GitHub Release 检查更新结果
struct UpdateInfo {
    let latestVersion: String
    let changelog: String
    let htmlUrl: String
    let apkUrl: String?
    /// 用于定位本次发布的未签名 IPA 及其下载线路。
    let ipaUrl: String?

    /// 加速下载链接（国内镜像），主下载按钮使用；非 GitHub 直链原样返回。
    var ipaDownloadURL: String? { DownloadMirrors.primary(for: ipaUrl) }

    /// 供 UI 展示的下载候选，包含手动可选的备用线路。
    var ipaCandidates: [String] { DownloadMirrors.candidates(for: ipaUrl) }

    /// 从 IPA 资产名解析出的 iOS 版本（如 1.4.6）。iOS 检查更新必须以它为准，
    /// 不能拿 Release tag 比较——tag 跟随 Android 版本号（如 v1.2.7），与 iOS 版本不同步。
    let iosVersion: String?
    let publishedAt: String?
    var ipaAsset: IPAReleaseAsset? = nil

    /// 版本相同时优先完整的可信下载信息，不将一个版本的摘要拼到另一条地址上。
    func preferred(over other: UpdateInfo) -> Bool {
        let order = Self.compare(displayVersion, other.displayVersion)
        return order > 0 || (order == 0 && ipaAsset != nil && other.ipaAsset == nil)
    }

    /// 弹窗副标题：当前版本 → 最新版本 · 发布日期
    var versionLine: String {
        let current = Self.currentVersion
        let latest = displayVersion
        let date = publishedAt ?? ""
        return "v\(current) → v\(latest)\(date.isEmpty ? "" : " · \(date)")"
    }

    /// 用于展示的版本号：优先 IPA 里的 iOS 版本，回退到 tag。
    var displayVersion: String {
        if let iosVersion, !iosVersion.isEmpty { return iosVersion }
        return latestVersion
    }

    /// 是否有新版本：iOS 必须比 IPA 里的版本；没有 IPA 资产时不误报更新。
    var hasNewer: Bool {
        guard let iosVersion, !iosVersion.isEmpty else { return false }
        return Self.isNewer(current: Self.currentVersion, ipa: iosVersion)
    }

    /// 纯函数版本判断，便于单元测试（不依赖测试 bundle 的 CFBundleShortVersionString）。
    static func isNewer(current: String, ipa: String?) -> Bool {
        guard let ipa, !ipa.isEmpty else { return false }
        return compare(current, ipa) < 0
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    /// 语义化版本比较：相等 0，前者大 1，前者小 -1
    static func compare(_ a: String, _ b: String) -> Int {
        func numbers(_ s: String) -> [Int] {
            s.split(separator: ".").map { part in
                let digits = String(part.filter { $0.isNumber })
                return Int(digits) ?? 0
            }
        }
        let pa = numbers(a)
        let pb = numbers(b)
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }

    /// 从 IPA 资产名解析 iOS 版本与构建号。
    /// 支持 `NMTS-unsigned-1.4.6-61.ipa`（CI 打包命名）与 `NMTS-unsigned-1.4.6.ipa`。
    static func parseIPAVersion(_ name: String) -> (version: String, build: String?)? {
        guard name.hasPrefix("NMTS-unsigned-"), name.hasSuffix(".ipa") else { return nil }
        let core = String(name.dropFirst("NMTS-unsigned-".count).dropLast(".ipa".count))
        let parts = core.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, !first.isEmpty else { return nil }
        // 版本段必须形如 x.y.z
        let nums = first.split(separator: ".").map { $0.allSatisfy(\.isNumber) }
        guard nums.count >= 2, nums.allSatisfy({ $0 }) else { return nil }
        return (first, parts.count > 1 ? parts[1] : nil)
    }
}

/// 自动模式比较常用镜像和 GitHub 直链，全部失败后才尝试备用镜像。
enum DownloadMirrors {
    /// 依次尝试的镜像前缀；拼接方式为 `前缀 + 原 GitHub 直链`。
    static let prefixes: [String] = [
        "https://gh-proxy.com/",
        "https://ghproxy.net/",
    ]

    static let backupPrefix = "https://gh-proxy.org/"

    /// 把 GitHub 直链转成首选镜像链接；非 GitHub 链接原样返回。
    static func primary(for url: String?) -> String? {
        guard let url, !url.isEmpty else { return nil }
        guard isGitHubReleaseAsset(url), let first = prefixes.first else { return url }
        return first + url
    }

    /// 手选和自动选线使用相同的候选列表。
    static func candidates(for url: String?) -> [String] {
        guard let url, !url.isEmpty else { return [] }
        guard isGitHubReleaseAsset(url) else { return [url] }
        var result = prefixes.map { $0 + url }
        result.append(url)
        result.append(backupPrefix + url)
        return result
    }

    /// 只对 release 资产直链加速，api.github.com / Release 页面不动。
    static func isGitHubReleaseAsset(_ url: String) -> Bool {
        url.hasPrefix("https://github.com/") && url.contains("/releases/download/")
    }
}

private enum UpdateError: LocalizedError {
    case badStatus(Int)
    case badJSON

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): return "检查更新失败（HTTP \(code)）"
        case .badJSON: return "检查更新失败，返回数据异常"
        }
    }
}

/// 检查更新：读取 tangxl00/NMTS 的最新 Release
enum AppUpdate {
    static var policyURL: String { NMTSCloud.metadataURL("latest") }
    static let githubLatest = "https://api.github.com/repos/tangxl00/NMTS/releases/latest"
    /// 备用下载域名不参与版本查询，强制策略也不参与普通版本比较。
    static let apiURLs: [String] = [
        githubLatest,
        "https://gh-proxy.com/https://api.github.com/repos/tangxl00/NMTS/releases/latest",
    ]
    private static let fallbackURL = "https://github.com/tangxl00/NMTS/releases/latest"

    /// v2.5.1：更新源短码（只存分类，不存 URL）。
    private static func updateSourceCode(for url: String) -> String {
        if url.contains("gh-proxy.com") { return "proxy" }
        if url.contains("api.github.com") { return "github" }
        if url == policyURL { return "cloud" }
        return "other"
    }

    /// v2.5.1：失败原因短码（只存分类，不存错误原文）。
    private static func updateFailureCode(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "timeout"
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
                 .notConnectedToInternet, .dnsLookupFailed: return "network"
            default: return "other"
            }
        }
        if let updateError = error as? UpdateError {
            switch updateError {
            case .badStatus(let code):
                if code == 403 { return "http_403" }
                return code >= 500 ? "http_5xx" : "http_4xx"
            case .badJSON: return "parse"
            }
        }
        return "other"
    }

    /// 策略和配置独立刷新，自有服务慢或不可用时仍可获取普通更新。
    static func check() async throws -> UpdateInfo {
        Task { @MainActor in
            do {
                _ = try await UpdateGate.shared.load(sendStatistics: true)
            } catch {
                UsageTracker.shared.recordNetworkFailure(
                    source: Self.updateSourceCode(for: policyURL),
                    reason: Self.updateFailureCode(for: error)
                )
            }
        }
        var best: UpdateInfo?
        var lastError: Error = UpdateError.badJSON
        for api in apiURLs {
            do {
                let info = try await fetch(from: api).info
                if let current = best {
                    if info.preferred(over: current) { best = info }
                } else {
                    best = info
                }
            } catch {
                lastError = error
                // v2.4.6 / v2.5.1：匿名网络失败计数（源 + 原因短码，不含错误原文）。
                UsageTracker.shared.recordNetworkFailure(
                    source: Self.updateSourceCode(for: api),
                    reason: Self.updateFailureCode(for: error)
                )
            }
        }
        guard let best else { throw lastError }
        return best
    }

    static func updateRequest(for url: URL, identity: DeviceIdStore = .shared,
                              sendStatistics: Bool = true,
                              cloudBaseURL: URL? = NMTSCloud.baseURL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NMTS/\(UpdateInfo.currentVersion)", forHTTPHeaderField: "User-Agent")
        if sendStatistics, url.scheme?.lowercased() == "https",
           let cloudHost = cloudBaseURL?.host?.lowercased(),
           url.host?.lowercased() == cloudHost,
           url == cloudBaseURL?.appendingPathComponent("latest"), let id = identity.current {
            request.setValue(id, forHTTPHeaderField: "X-Private-Device-Id")
        }
        return request
    }

    static func fetch(from apiURL: String, sendStatistics: Bool = false) async throws -> UpdateGate.Result {
        if apiURL == policyURL, NMTSCloud.baseURL == nil { throw NMTSCloud.ServiceError(status: 0) }
        guard let url = URL(string: apiURL) else { throw UpdateError.badJSON }
        let request = updateRequest(for: url, sendStatistics: sendStatistics)
        // 自有接口和 GitHub 直连接口都禁止重定向。第三方镜像不提供可信摘要。
        let session = (apiURL == policyURL || apiURL == githubLatest) ? StatisticsTransport.session : URLSession.shared
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.badJSON }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateError.badStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdateError.badJSON
        }

        if apiURL == policyURL {
            if let sourceCfg = json["source_config"] as? [String: Any] {
                SourceConfigStore.apply(sourceCfg)
            }
        }

        let rawTag = json["tag_name"] as? String ?? ""
        let latest = rawTag.hasPrefix("v") ? String(rawTag.dropFirst()) : rawTag
        let assets = json["assets"] as? [[String: Any]] ?? []

        let apkAsset = assets.first { (($0["name"] as? String) ?? "").hasSuffix(".apk") }
        let apk = apkAsset?["browser_download_url"] as? String

        let ipaAsset = assets.first {
            let name = ($0["name"] as? String) ?? ""
            return name.hasSuffix(".ipa") && UpdateInfo.parseIPAVersion(name) != nil
        }
        let ipa = (ipaAsset?["browser_download_url"] as? String).flatMap {
            IPADownloadRoutes.isRelease($0) ? $0 : nil
        }
        let ipaName = (ipaAsset?["name"] as? String) ?? ""
        let iosVersion = UpdateInfo.parseIPAVersion(ipaName)?.version

        let published = json["published_at"] as? String

        let info = UpdateInfo(
            latestVersion: latest,
            changelog: (json["body"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            htmlUrl: json["html_url"] as? String ?? fallbackURL,
            apkUrl: apk,
            ipaUrl: ipa,
            iosVersion: iosVersion,
            publishedAt: published.map { String($0.prefix(10)) },
            ipaAsset: ipa.flatMap { URL(string: $0) }.flatMap {
                IPAReleaseAsset.parse(json, direct: $0, source: apiURL, response: http)
            }
        )
        let policy = ForcedUpdate.evaluate(json, response: http, source: apiURL,
                                           current: UpdateInfo.currentVersion)
        return (info, policy)
    }
}

// MARK: - v2.1.1：打开软件自动检测更新（静默）
extension AppUpdate {
    /// 自动检测节流窗口：6 小时（保留供 shouldRunAutoCheck 纯函数与历史守卫使用）。
    /// v2.1.9：冷启动不再受此约束——此前 6h 节流会把「新版本发布后首次冷启动」
    /// 直接跳过，正是用户反馈 2.1.7 打开没提示、手动检查才弹 2.1.8 的根因。
    static let autoCheckInterval: TimeInterval = 6 * 60 * 60

    /// v2.1.9：前台恢复检测的短节流窗口（30 分钟），避免频繁切后台反复请求。
    static let foregroundCheckInterval: TimeInterval = 30 * 60

    /// 「有更新」标记 key——与 MineScreen 的 @AppStorage 同源。
    static let availableVersionKey = "updateAvailableVersion"
    /// 上次自动检测时间戳 key。
    static let lastAutoCheckKey = "lastAutoUpdateCheckAt"

    /// 纯函数：是否应执行本次自动检测（lastCheckAt <= 0 表示从未检测过）。
    static func shouldRunAutoCheck(
        now: TimeInterval,
        lastCheckAt: TimeInterval,
        interval: TimeInterval
    ) -> Bool {
        guard lastCheckAt > 0 else { return true }
        return now - lastCheckAt >= interval
    }

    /// 启动自动检测（v2.1.9：冷启动无条件检测，v2.1.5 起返回更新结果供主动弹窗）。
    /// - 有新版本：写「有更新」标记 + 返回 UpdateInfo 触发主动提示；
    /// - 无新版本：清除标记（升级完成后自动消失），返回 nil；
    /// - 网络失败：不动标记、不写节流时间戳（下次冷启动可立即重试），静默降级。
    ///
    /// v2.1.4 坑：先写时间戳再请求，一次网络失败会静默 6 小时——正是用户
    /// 反馈「自动检测未实装」的主因。改为成功后才写时间戳。
    /// v2.1.9 坑：6h 节流让「新版本发布后首次冷启动」被跳过——用户反馈
    /// 2.1.7 打开没提示、手动检查才弹 2.1.8。冷启动无条件检测，节流仅用于前台恢复场景。
    @MainActor
    @discardableResult
    static func autoCheckOnLaunch(defaults: UserDefaults = .standard) async -> UpdateInfo? {
        return await performAutoCheck(defaults: defaults, enforceThrottle: false)
    }

    /// v2.1.9：从后台恢复前台时触发的检测（30 分钟短节流）。
    /// 冷启动走 autoCheckOnLaunch（无条件）；前台恢复走这里，避免频繁切后台反复请求。
    @MainActor
    @discardableResult
    static func autoCheckOnForeground(defaults: UserDefaults = .standard) async -> UpdateInfo? {
        return await performAutoCheck(defaults: defaults, enforceThrottle: true)
    }

    /// 自动检测统一实现。
    /// - enforceThrottle=false（冷启动）：跳过节流，直接请求；
    /// - enforceThrottle=true（前台恢复）：30 分钟窗口内跳过。
    @MainActor
    private static func performAutoCheck(
        defaults: UserDefaults,
        enforceThrottle: Bool
    ) async -> UpdateInfo? {
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: lastAutoCheckKey)
        if enforceThrottle {
            guard shouldRunAutoCheck(
                now: now, lastCheckAt: last, interval: foregroundCheckInterval
            ) else {
                // 普通更新继续节流。回前台时仍检查强制规则及其撤销状态。
                await UpdateGate.shared.refresh()
                return nil
            }
        }
        guard let info = try? await check() else { return nil }
        // 仅在请求成功后写时间戳：失败不惩罚下一次冷启动。
        defaults.set(now, forKey: lastAutoCheckKey)
        if info.hasNewer {
            defaults.set(info.displayVersion, forKey: availableVersionKey)
            return info
        }
        defaults.removeObject(forKey: availableVersionKey)
        return nil
    }
}
