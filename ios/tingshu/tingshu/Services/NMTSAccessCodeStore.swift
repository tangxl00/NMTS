import Foundation
import Security

/// 每位用户可撤销的 NMTS 访问码。与历史音源授权独立，且不参与 iCloud 同步。
enum NMTSAccessCodeStore {
    enum InputError: LocalizedError {
        case empty
        case malformed

        var errorDescription: String? {
            switch self {
            case .empty:
                return "请先粘贴 Cloud Shell 输出的手机授权码原文。"
            case .malformed:
                return "授权码格式不完整：请只粘贴 24–256 位手机授权码原文，不要带标签、引号或空格。"
            }
        }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "云端验证已通过，但 iOS 钥匙串保存失败（\(status)）。请检查自签工具的钥匙串权限。"
        }
    }
    private static let service = "com.tangxl00.nmts.cloud-access"
    private static let account = "audio-access-code"

    static func isValid(_ value: String) -> Bool {
        value.range(of: "\\A[A-Za-z0-9._~-]{24,256}\\z", options: .regularExpression) != nil
    }

    static func validatedInput(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw InputError.empty }
        guard isValid(value) else { throw InputError.malformed }
        return value
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    static var token: String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8),
              isValid(value) else { return nil }
        return value
    }

    static func save(_ raw: String) throws {
        let value = try validatedInput(raw)
        let data = Data(value.utf8)
        let updates = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CocoaError(.fileWriteUnknown) }
    }
}
