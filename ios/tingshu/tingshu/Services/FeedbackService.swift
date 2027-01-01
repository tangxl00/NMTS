import Foundation

/// 反馈只发送至 NMTS 独立云端，客户端不持有第三方机器人凭据。
enum FeedbackService {
    static func send(_ text: String) async throws {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        try await submit(["platform": "ios", "version": UpdateInfo.currentVersion, "text": content])
    }

    static func sendPhoto(_ caption: String, imageData: Data, fileName: String = "feedback.jpg") async throws {
        guard imageData.count <= 1024 * 1024 else { throw FeedbackError.imageTooLarge }
        try await submit(["platform": "ios", "version": UpdateInfo.currentVersion,
                          "text": caption, "imageBase64": imageData.base64EncodedString(), "fileName": fileName])
    }

    private static func submit(_ payload: [String: String]) async throws {
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await NMTSCloud.request("feedback", body: body)
    }

    enum FeedbackError: LocalizedError {
        case imageTooLarge
        var errorDescription: String? { "反馈图片过大，请压缩到 1 MB 以内" }
    }
}