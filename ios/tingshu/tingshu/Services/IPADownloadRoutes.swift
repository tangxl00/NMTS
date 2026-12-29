import Foundation

protocol IPADownloadSource {
    var ipaUrl: String? { get }
    var ipaAsset: IPAReleaseAsset? { get }
    var ipaCandidates: [String] { get }
    var htmlUrl: String { get }
}

extension UpdateInfo: IPADownloadSource {}

extension ForcedUpdate: IPADownloadSource {
    var ipaUrl: String? { directURL.absoluteString }
    var ipaCandidates: [String] { DownloadMirrors.candidates(for: ipaUrl) }
    var htmlUrl: String { "https://github.com/tangxl00/tingshu/releases/tag/v\(version)" }
}

/// 每次点击只比较同一个 IPA 的开头，胜出线路交给下载器。
enum IPADownloadRoutes {
    static let sampleSize = 16 * 1024
    static let timeout: TimeInterval = 3
    static let automatic = -1

    /// 普通检查也会使用第三方 API。下载只接受本仓库的正式 IPA 路径。
    static func isRelease(_ raw: String) -> Bool {
        raw.range(of: #"^https://github\.com/tangxl00/tingshu/releases/download/v[0-9]+(?:\.[0-9]+){1,2}/TingYou-unsigned-[0-9]+(?:\.[0-9]+){1,2}(?:-[0-9]+)?\.ipa\z"#,
                  options: .regularExpression) != nil
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("bytes=0-\(sampleSize - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    static func accepts(_ response: HTTPURLResponse) -> Bool {
        let prefix = "bytes 0-\(sampleSize - 1)/"
        guard response.statusCode == 206, response.url?.scheme == "https",
              let range = response.value(forHTTPHeaderField: "Content-Range")?.lowercased(),
              range.hasPrefix(prefix), let total = Int(range.dropFirst(prefix.count)), total > sampleSize,
              response.expectedContentLength == -1 || response.expectedContentLength == Int64(sampleSize),
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { return false }
        return true
    }

    /// 每路使用独立、无缓存的会话。即使服务端忽略 Range，也不把整包读入内存。
    static func probe(_ url: URL) async -> Bool {
        guard !Task.isCancelled else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                let (bytes, response) = try await session.bytes(for: request(url))
                guard let http = response as? HTTPURLResponse, accepts(http) else { return false }
                var sample = Data()
                sample.reserveCapacity(sampleSize)
                for try await byte in bytes {
                    guard !Task.isCancelled else { return false }
                    sample.append(byte)
                    if sample.count == sampleSize { return validSample(sample) }
                }
            } catch { return false }
            return false
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    static func validSample(_ sample: Data) -> Bool {
        // IPA 是 ZIP。排除镜像错误页和截断响应，不在此声称完整包已通过校验。
        sample.count == sampleSize && sample.starts(with: [0x50, 0x4b, 0x03, 0x04])
    }

    /// 等量数据最先到达的有效线路优先。手动指定跳过测速，全部失败保留原顺序。
    static func ordered(_ urls: [URL], preferred: URL?, deadline: Duration = .seconds(3),
                        measure: @escaping @Sendable (URL) async -> Bool = { await IPADownloadRoutes.probe($0) }) async -> [URL] {
        guard !Task.isCancelled else { return [] }
        guard urls.count > 1 else { return urls }
        if let preferred, urls.contains(preferred) {
            return [preferred] + urls.filter { $0 != preferred }
        }
        let primary = urls.filter { !$0.absoluteString.hasPrefix(DownloadMirrors.backupPrefix) }
        let ordered = primary + urls.filter { $0.absoluteString.hasPrefix(DownloadMirrors.backupPrefix) }
        guard primary.count > 1 else { return ordered }
        let first = await withTaskGroup(of: (URL?, Bool).self, returning: URL?.self) { group in
            defer { group.cancelAll() }
            // 覆盖 DNS、重定向和慢速传输的总时限，不能按候选数累加。
            group.addTask {
                try? await Task.sleep(for: deadline)
                return (nil, true)
            }
            for url in primary {
                group.addTask { (await measure(url) ? url : nil, false) }
            }
            var remaining = primary.count
            for await (result, timedOut) in group {
                remaining -= 1
                if timedOut || result != nil || remaining == 0 { return result }
            }
            return nil
        }
        guard !Task.isCancelled else { return [] }
        guard let first else { return ordered }
        return [first] + ordered.filter { $0 != first }
    }

    /// 只在系统明确拒绝打开时换线。打开成功后，外部浏览器的下载结果 App 无法获知。
    @MainActor
    static func openFirst(_ urls: [URL], open: @MainActor (URL) async -> Bool) async -> URL? {
        for url in urls {
            guard !Task.isCancelled else { return nil }
            if await open(url) { return url }
        }
        return nil
    }
}
