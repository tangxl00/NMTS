import Foundation
import Observation

@MainActor
@Observable
final class NmtsAccountStore {
    private let client: NmtsAccountClient
    private(set) var user: NmtsAccountUser?
    private(set) var mode: NmtsAccountMode = .invite
    private(set) var needsSetup = false
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var verified = false
    private(set) var devices: [NmtsAccountDevice] = []
    private(set) var codes: [String] = []
    private(set) var message = ""
    private(set) var isError = false
    var configured: Bool { client.configured }

    init(client: NmtsAccountClient? = nil) { self.client = client ?? NmtsAccountClient.shared }

    @discardableResult
    private func perform(_ work: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        message = ""
        isError = false
        defer { busy = false }
        do { try await work(); return true }
        catch is CancellationError { return false }
        catch {
            if let failure = error as? NmtsAccountError, [401, 409].contains(failure.status) {
                user = nil; devices = []; codes = []; verified = false
            }
            message = error.localizedDescription
            isError = true
            return false
        }
    }

    func refresh() async {
        let success = await perform {
            let reply = try await client.call("session")
            user = reply.user
            mode = reply.mode ?? .invite
            needsSetup = reply.setup == true
            verified = true
            loaded = true
            if user == nil { devices = []; codes = [] }
        }
        if !success && !busy { loaded = true; verified = false }
    }

    func authenticate(create: Bool, name: String, password: String, confirmation: String,
                      code: String, setupKey: String, remember: Bool) async -> Bool {
        guard !busy else { return false }
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).range(of: "^[a-zA-Z0-9_\u{4e00}-\u{9fff}]{2,24}$", options: .regularExpression) != nil else {
            message = "用户名限 2 至 24 位中文、字母、数字或下划线"; isError = true; return false
        }
        guard (8...128).contains(password.utf16.count), !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "密码需为 8 至 128 个字符，不能全为空格"; isError = true; return false
        }
        if (create || needsSetup) && password != confirmation { message = "两次输入的密码不一致"; isError = true; return false }
        if needsSetup && setupKey.isEmpty { message = "请输入管理员提供的一次性初始化密钥"; isError = true; return false }
        if create && !needsSetup && mode == .invite && code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { message = "请输入邀请码"; isError = true; return false }
        return await perform {
            let action = needsSetup ? "setup" : create ? "register" : "login"
            let body: [String: Any] = ["name": name.trimmingCharacters(in: .whitespacesAndNewlines),
                "password": password, "remember": remember, "code": code, "key": setupKey]
            let reply = try await client.call(action, body: body, remember: remember)
            user = reply.user
            mode = reply.mode ?? .invite
            needsSetup = false; verified = true; loaded = true
            devices = []; codes = []; message = "登录成功"
        }
    }

    func logout() async {
        await perform {
            _ = try await client.call("logout", body: [:])
            user = nil; devices = []; codes = []; verified = true
            message = "已退出登录"
        }
    }

    func changePassword(previous: String, password: String, confirmation: String) async -> Bool {
        guard !busy else { return false }
        guard password == confirmation else { message = "两次输入的密码不一致"; isError = true; return false }
        guard (8...128).contains(password.utf16.count), !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "新密码需为 8 至 128 个字符，不能全为空格"; isError = true; return false
        }
        return await perform {
            _ = try await client.call("password", body: ["previous": previous, "password": password])
            user = nil; devices = []; codes = []; verified = true
            message = "密码已修改，请使用新密码登录"
        }
    }

    func loadDevices() async {
        guard let user else { return }
        await perform { devices = try await client.call("devices", body: ["id": user.id]).devices ?? [] }
    }

    func disconnect(_ device: NmtsAccountDevice) async {
        guard let user, !device.current else { return }
        await perform {
            _ = try await client.call("disconnect", body: ["id": user.id, "device": device.id])
            devices.removeAll { $0.id == device.id }
            message = "已移除此设备"
        }
    }

    func changeMode(_ value: NmtsAccountMode) async {
        guard user?.canManage == true else { return }
        await perform {
            _ = try await client.call("mode", body: ["mode": value.rawValue])
            mode = value; message = "注册方式已更新"
        }
    }

    func generateInvites(count: Int, uses: Int, days: Int, ttl: Int) async {
        guard user?.canManage == true else { return }
        await perform {
            let reply = try await client.call("generate", body: ["count": count, "uses": uses, "days": days, "ttl": ttl])
            guard let generated = reply.codes, !generated.isEmpty else { throw NmtsAccountError("未收到邀请码，请重试") }
            codes = generated
            message = "邀请码只在本次显示，请及时复制保存"
        }
    }

    func clearCodes() { codes = [] }
}
