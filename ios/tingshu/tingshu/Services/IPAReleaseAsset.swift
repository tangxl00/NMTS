import Foundation
import CoreFoundation

/// 下载镜像只提供文件字节。大小和摘要必须来自同一份可信发布记录。
struct IPAReleaseAsset: Equatable, Sendable {
    let size: Int
    let sha256: String

    private static let api = "https://api.github.com/repos/tangxl00/tingshu/releases/tags/"
    private static let records = "https://raw.githubusercontent.com/tangxl00/tingshu/refs/heads/ipa-checksums/"
    private static let timeout: TimeInterval = 3

    private static func validDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// 普通更新仍按 IPA 版本比较，查询时只使用安装包 URL 里的发布标签。
    static func tagRequest(for direct: URL) -> URLRequest? {
        guard IPADownloadRoutes.isRelease(direct.absoluteString) else { return nil }
        let tag = direct.deletingLastPathComponent().lastPathComponent
        guard let url = URL(string: api + tag) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TingYou/\(UpdateInfo.currentVersion)", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func parse(_ release: [String: Any], direct: URL,
                      source: String, response: HTTPURLResponse) -> Self? {
        guard let endpoint = tagRequest(for: direct)?.url?.absoluteString,
              let tag = release["tag_name"] as? String, endpoint == api + tag,
              source == AppUpdate.policyURL || source == AppUpdate.githubLatest || source == endpoint ||
                  source == records + tag + ".json",
              response.statusCode == 200, response.url?.absoluteString == source,
              release["html_url"] as? String == "https://github.com/tangxl00/tingshu/releases/tag/\(tag)",
              let assets = release["assets"] as? [[String: Any]] else { return nil }

        // JSON 布尔值和数字都会桥接为 NSNumber，不能把 0 当成 false 或把 true 当作大小。
        for key in ["draft", "prerelease"] {
            guard let flag = release[key] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                  !flag.boolValue else { return nil }
        }
        let matches = assets.filter { $0["browser_download_url"] as? String == direct.absoluteString }
        guard matches.count == 1, let asset = matches.first,
              asset["name"] as? String == direct.lastPathComponent,
              asset["state"] as? String == "uploaded",
              let number = asset["size"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let size = number as? Int, size > 0,
              let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        let hash = String(digest.dropFirst("sha256:".count)).lowercased()
        guard validDigest(hash) else { return nil }
        return Self(size: size, sha256: hash)
    }

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// 镜像可发现新版本，但不能给安装包背书。只对已选定的 IPA 补查，绝不改变版本或更新策略。
    static func resolve(direct: URL, known: IPAReleaseAsset?,
                        fetch: @escaping Fetch = { try await session.data(for: $0) }) async -> IPAReleaseAsset? {
        guard !Task.isCancelled, let tag = tagRequest(for: direct) else { return nil }
        if let known, known.size > 0, validDigest(known.sha256) { return known }

        // 独立读取本仓库按标签存放的发布记录，避开 GitHub API 的匿名请求限额。
        // 仍使用禁止重定向的会话；自有接口的 latest 必须与原标签、文件及直链完全一致。
        let version = direct.deletingLastPathComponent().lastPathComponent
        let sources = [tag.url, URL(string: records + version + ".json"), URL(string: AppUpdate.policyURL)]
        return await withTaskGroup(of: Self?.self) { group in
            defer { group.cancelAll() }
            for url in sources.compactMap({ $0 }) {
                group.addTask {
                    var request = tag
                    request.url = url
                    if url != tag.url {
                        request.timeoutInterval = 8
                        request.setValue("*/*", forHTTPHeaderField: "Accept")
                    }
                    return await lookup(request, direct: direct, fetch: fetch)
                }
            }
            for await asset in group {
                if Task.isCancelled { return nil }
                if let asset { return asset }
            }
            return nil
        }
    }

    private static func lookup(_ request: URLRequest, direct: URL, fetch: Fetch) async -> Self? {
        guard !Task.isCancelled, let source = request.url?.absoluteString else { return nil }
        do {
            let (data, response) = try await fetch(request)
            guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                  let release = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return parse(release, direct: direct, source: source, response: http)
        } catch {
            return nil
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
