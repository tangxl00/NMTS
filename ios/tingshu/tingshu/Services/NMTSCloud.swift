import Foundation

/// NMTS 独立云端服务。这里只读取公开 HTTPS 基址；音源凭据由云端运行时管理。
enum NMTSCloud {
    struct ServiceError: LocalizedError {
        let status: Int
        var errorDescription: String? {
            switch status {
            case 0: return "尚未配置 NMTS 云端服务"
            case 401: return "请到「我的 → 云端授权」填写有效的授权码"
            case 403: return "当前账号没有此内容的访问权限"
            case 404: return "云端暂未提供此内容"
            case 429: return "请求较多，请稍后重试"
            case 501, 503: return "云端服务尚未配置完成，请稍后重试"
            default: return "云端请求失败，请稍后重试"
            }
        }
    }

    static func parseBaseURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url
    }

    static func networkFailureMessage(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed:
            return "App 无法联网，请检查 Wi-Fi 或蜂窝数据权限"
        case .timedOut:
            return "连接云端超时，请稍后重试"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "无法连接云端地址，请检查网络或切换网络"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return "云端 HTTPS 连接失败，请检查手机时间和网络"
        default:
            return "网络请求失败（\(error.code.rawValue)），请重试"
        }
    }

    static var baseURL: URL? {
        parseBaseURL(Bundle.main.object(forInfoDictionaryKey: "NMTSCloudBaseURL") as? String)
    }

    /// 仅 Debug UI 测试禁用网络；仍使用真实磁盘书架，不注入收藏或授权。
    static var isOfflineUITest: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["NMTS_UI_TEST_OFFLINE"] == "1"
        #else
        false
        #endif
    }

    static func endpoint(_ path: String) -> URL? { baseURL?.appendingPathComponent(path) }

    /// 缺少配置时只用于离线元数据比较；网络入口仍须检查 baseURL。
    static func metadataURL(_ path: String) -> String {
        endpoint(path)?.absoluteString ?? "https://nmts.invalid/" + path
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func request(_ path: String, query: [String: String] = [:], body: Data? = nil,
                        baseURL: URL? = NMTSCloud.baseURL, token: String? = NMTSAccessCodeStore.token,
                        session: URLSession = NMTSCloud.session) async throws -> Data {
        guard let baseURL, parseBaseURL(baseURL.absoluteString) != nil,
              var parts = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw ServiceError(status: 0)
        }
        if !query.isEmpty {
            parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        }
        guard let url = parts.url else { throw ServiceError(status: 0) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NMTS/\(UpdateInfo.currentVersion)", forHTTPHeaderField: "User-Agent")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token {
            guard NMTSAccessCodeStore.isValid(token) else { throw ServiceError(status: 401) }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        guard !isOfflineUITest else { throw URLError(.notConnectedToInternet) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ServiceError(status: (response as? HTTPURLResponse)?.statusCode ?? 500)
        }
        guard data.count <= 4 * 1024 * 1024 else { throw ServiceError(status: 502) }
        return data
    }
}
