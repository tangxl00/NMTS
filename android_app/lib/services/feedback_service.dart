/// 反馈通道须由 NMTS 云端配置，客户端不持有 Bot 或管理凭据。
class FeedbackService {
  static Future<void> sendPhoto(
    String text, List<int> imageBytes, {String fileName = 'feedback.jpg'}
  ) async {
    if (text.trim().isEmpty) return;
    throw StateError('NMTS 云端反馈暂未配置，请通过项目 Issues 反馈');
  }

  static Future<void> send(String text) async {
    if (text.trim().isEmpty) return;
    throw StateError('NMTS 云端反馈暂未配置，请通过项目 Issues 反馈');
  }
}
