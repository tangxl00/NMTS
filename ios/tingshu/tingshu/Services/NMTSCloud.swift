import Foundation

/// NMTS 独立云端服务。这里只读取公开 HTTPS 基址；音源凭据由云端运行时管理。
enum NMTSCloud {
    enum FailureCode: String {
        case accessRequired = "ACCESS_REQUIRED"
        case accessScopeDenied = "ACCESS_SCOPE_DENIED"
        case upstreamAccessDenied = "UPSTREAM_ACCESS_DENIED"
        case playbackURLUnavailable = "PLAYBACK_URL_UNAVAILABLE"
        case upstreamUnavailable = "UPSTREAM_UNAVAILABLE"
        // Local compatibility error; this value is never decoded from server text.
        case accessCheckUnsupported
    }

    struct ServiceError: LocalizedError {
        let status: Int
        let code: FailureCode?

        init(status: Int, code: FailureCode? = nil) {
            self.status = status
            self.code = code
        }

        var errorDescription: String? {
            switch code {
            case .accessRequired: return "请到「我的 → 云端授权」填写有效的个人授权码"
            case .accessScopeDenied: return "此授权码仅用于目录检查，请填写个人云端授权码"
            case .upstreamAccessDenied: return "内容平台拒绝了云端请求，请联系服务管理员检查平台登录状态或内容权限"
            case .playbackURLUnavailable: return "云端未获取到可用播放地址，请稍后重试"
            case .upstreamUnavailable: return "云端内容服务暂不可用，请稍后重试"
            case .accessCheckUnsupported: return "云端需更新授权验证接口，请联系服务管理员"
            case nil: break
            }
            switch status {
            case 0: return "尚未配置 NMTS 云端服务"
            case 401: return "请到「我的 → 云端授权」填写有效的个人授权码"
            case 403: return "云端请求被拒绝，暂时无法确认原因，请联系服务管理员"
            case 404: return "云端暂未提供此内容"
            case 429: return "请求较多，请稍后重试"
            case 501, 503: return "云端服务尚未配置完成，请稍后重试"
            default: return "云端请求失败，请稍后重试"
            }
        }
    }

    private struct ErrorEnvelope: Decodable { let code: String? }

    private static func failure(status: Int, data: Data) -> ServiceError {
        guard data.count <= 64 * 1024,
              let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
              let raw = envelope.code, let code = FailureCode(rawValue: raw) else {
            return ServiceError(status: status)
        }
        // The server cannot supply arbitrary user-visible text or local compatibility codes.
        let permitted: Bool
        switch code {
        case .accessRequired: permitted = status == 401
        case .accessScopeDenied, .upstreamAccessDenied: permitted = status == 403
        case .playbackURLUnavailable: permitted = status == 502
        case .upstreamUnavailable: permitted = [502, 503].contains(status)
        case .accessCheckUnsupported: permitted = false
        }
        return ServiceError(status: status, code: permitted ? code : nil)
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
            throw failure(status: (response as? HTTPURLResponse)?.statusCode ?? 500, data: data)
        }
        guard data.count <= 4 * 1024 * 1024 else { throw ServiceError(status: 502) }
        return data
    }
}
