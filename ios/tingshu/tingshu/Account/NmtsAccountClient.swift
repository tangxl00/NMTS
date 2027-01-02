import Foundation
import Security

enum NmtsAccountMode: String, Codable, CaseIterable, Hashable {
    case invite, open, closed
    var title: String {
        switch self { case .invite: return "邀请注册"; case .open: return "开放注册"; case .closed: return "关闭注册" }
    }
}

struct NmtsAccountUser: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let role: String
    let until: Double?
    let disabled: Bool
    var roleTitle: String { ["owner": "超级管理员", "admin": "管理员", "user": "普通用户"][role] ?? "普通用户" }
    var canManage: Bool { role == "owner" || role == "admin" }
    var isValid: Bool { !id.isEmpty && ["owner", "admin", "user"].contains(role) && !disabled && (until == nil || until! > Date().timeIntervalSince1970 * 1000) }
}

struct NmtsAccountDevice: Decodable, Identifiable {
    let id: String
    let device: String
    let created: Double
    let expires: Double
    let current: Bool
}

struct NmtsAccountReply: Decodable {
    var user: NmtsAccountUser?
    var mode: NmtsAccountMode?
    var setup: Bool?
    var devices: [NmtsAccountDevice]?
    var codes: [String]?
    var error: String?
}

struct NmtsAccountError: LocalizedError {
    let message: String
    let status: Int
    init(_ message: String, status: Int = 0) { self.message = message; self.status = status }
    var errorDescription: String? { message }
}

protocol NmtsAccountTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

final class NmtsAccountNetwork: NSObject, NmtsAccountTransport, URLSessionTaskDelegate {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard !NMTSCloud.isOfflineUITest else { throw URLError(.notConnectedToInternet) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, data.count <= 256 * 1024 else {
            throw NmtsAccountError("账号服务返回了无法识别的响应，请重试")
        }
        return (data, http)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct NmtsAccountCredential: Codable, Equatable {
    let endpoint: String
    let token: String
    let userID: String
    let expires: Double
}

protocol NmtsAccountCredentialVault {
    func read() throws -> NmtsAccountCredential?
    func write(_ value: NmtsAccountCredential?) throws
}

struct NmtsAccountKeychain: NmtsAccountCredentialVault {
    private let service = "com.tangxl00.nmts.account.session.v1"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "nmts-session"]
    }
    func read() throws -> NmtsAccountCredential? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw NmtsAccountError("无法读取账户登录状态，请重试") }
        guard let credential = try? JSONDecoder().decode(NmtsAccountCredential.self, from: data) else {
            try write(nil)
            return nil
        }
        return credential
    }
    func write(_ value: NmtsAccountCredential?) throws {
        if let value {
            let data = try JSONEncoder().encode(value)
            let changes = [kSecValueData as String: data]
            let updated = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            if updated == errSecSuccess { return }
            guard updated == errSecItemNotFound else { throw NmtsAccountError("无法保存账户登录状态，请重试") }
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw NmtsAccountError("无法保存账户登录状态，请重试") }
        } else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw NmtsAccountError("无法清除账户登录状态，请重试") }
        }
    }
}

/// Owns only NMTS account cookies; content access codes and the SXYD cookie jar are never read.
@MainActor
final class NmtsAccountClient {
    static let shared = NmtsAccountClient()
    static let cookieName = "__Secure-nmts_sid"
    let baseURL: URL?
    private let transport: NmtsAccountTransport
    private let vault: NmtsAccountCredentialVault
    private var credential: NmtsAccountCredential?
    private var didLoad = false

    init(baseURL: URL? = NMTSCloud.baseURL, transport: NmtsAccountTransport = NmtsAccountNetwork(),
         vault: NmtsAccountCredentialVault = NmtsAccountKeychain()) {
        self.baseURL = baseURL
        self.transport = transport
        self.vault = vault
    }

    var configured: Bool { baseURL.flatMap { NMTSCloud.parseBaseURL($0.absoluteString) } != nil }

    private func load() throws {
        guard !didLoad else { return }
        let stored = try vault.read()
        didLoad = true
        if let stored, stored.endpoint == baseURL?.absoluteString, stored.expires > Date().timeIntervalSince1970,
           Self.validToken(stored.token), stored.userID == stored.token.components(separatedBy: ".").first {
            credential = stored
        } else if stored != nil { try vault.write(nil) }
    }

    static func validToken(_ token: String) -> Bool {
        token.range(of: #"^[0-9a-f]{32}\.[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil
    }

    func forget() throws {
        credential = nil
        didLoad = true
        try vault.write(nil)
    }

    func call(_ action: String, body: [String: Any]? = nil, remember: Bool? = nil) async throws -> NmtsAccountReply {
        guard configured, let baseURL else { throw NmtsAccountError("此版本尚未配置 NMTS 账号服务，请联系管理员") }
        guard action.range(of: "^[a-z]+$", options: .regularExpression) != nil else { throw NmtsAccountError("账户操作无效") }
        try load()
        var request = URLRequest(url: baseURL.appendingPathComponent("accounts").appendingPathComponent(action), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = action == "session" ? "GET" : "POST"
        request.setValue("1", forHTTPHeaderField: "X-NMTS")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NMTS iOS (iPhone)", forHTTPHeaderField: "User-Agent")
        if action != "session" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body ?? [:])
        }
        if let credential {
            request.setValue(Self.cookieName + "=" + credential.token, forHTTPHeaderField: "Cookie")
            request.setValue(credential.userID, forHTTPHeaderField: "X-NMTS-Account")
        }
        let data: Data
        let response: HTTPURLResponse
        do { (data, response) = try await transport.send(request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw NmtsAccountError("无法连接 NMTS 账号服务，请检查网络后重试") }
        try Task.checkCancellation()
        guard data.count <= 256 * 1024, let reply = try? JSONDecoder().decode(NmtsAccountReply.self, from: data) else {
            throw NmtsAccountError("账号服务返回了无法识别的响应，请重试")
        }
        guard (200...299).contains(response.statusCode) else {
            if response.statusCode == 401 || response.statusCode == 409 { try forget() }
            let error = reply.error.map { String($0.prefix(200)) } ?? "账户操作失败，请重试"
            throw NmtsAccountError(error, status: response.statusCode)
        }
        if action == "session" {
            guard reply.mode != nil, reply.setup != nil, reply.user == nil || reply.user?.isValid == true else { throw NmtsAccountError("无法确认账户状态，请重试") }
            if let user = reply.user, credential?.userID != user.id {
                try forget()
                throw NmtsAccountError("账户状态不一致，请重新登录", status: 409)
            }
        }
        if ["login", "register", "setup"].contains(action) {
            guard let user = reply.user, user.isValid, reply.mode != nil,
                  let raw = response.value(forHTTPHeaderField: "Set-Cookie"),
                  let token = Self.token(from: raw), token.components(separatedBy: ".").first == user.id else {
                throw NmtsAccountError("无法确认登录结果，请重试")
            }
            let keep = remember == true
            let lifetime: Int
            if keep {
                guard let seconds = Self.maxAge(from: raw), (1...2_592_000).contains(seconds) else {
                    throw NmtsAccountError("无法确认自动登录期限，请重试")
                }
                lifetime = seconds
            } else { lifetime = 86400 }
            let stored = NmtsAccountCredential(endpoint: baseURL.absoluteString, token: token, userID: user.id,
                expires: Date().timeIntervalSince1970 + Double(lifetime))
            try vault.write(keep ? stored : nil)
            credential = stored
        } else if action == "logout" || action == "password" || (action == "session" && reply.user == nil) {
            try forget()
        }
        return reply
    }

    static func token(from header: String) -> String? {
        guard let first = header.components(separatedBy: ";").first else { return nil }
        let parts = first.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == cookieName else { return nil }
        let token = String(parts[1])
        return validToken(token) ? token : nil
    }

    static func maxAge(from header: String) -> Int? {
        for part in header.components(separatedBy: ";").dropFirst() {
            let pair = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if pair.count == 2 && pair[0].lowercased() == "max-age" { return Int(pair[1]) }
        }
        return nil
    }
}
