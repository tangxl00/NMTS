import Foundation
import CoreFoundation

/// 下载镜像只提供文件字节。大小和摘要必须来自同一份可信发布记录。
struct IPAReleaseAsset: Equatable, Sendable {
    let size: Int
    let sha256: String

    private static let api = "https://api.github.com/repos/tangxl00/tingshu/releases/tags/"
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
              source == AppUpdate.policyURL || source == AppUpdate.githubLatest || source == endpoint,
              response.statusCode == 200, response.url?.absoluteString == source,
              let tag = release["tag_name"] as? String, endpoint == api + tag,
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

    /// 旧更新接口可能没有摘要。按标签补查一次，不能用已滚动到下一版的 latest。
    static func resolve(direct: URL, known: IPAReleaseAsset?) async -> IPAReleaseAsset? {
        guard !Task.isCancelled, let request = tagRequest(for: direct),
              let source = request.url?.absoluteString else { return nil }
        if let known, known.size > 0, validDigest(known.sha256) { return known }
        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                  let release = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return parse(release, direct: direct, source: source, response: http)
        } catch {
            return nil
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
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
