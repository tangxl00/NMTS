import 'package:shared_preferences/shared_preferences.dart';

/// 仅包含公开服务地址。平台 Cookie、管理密钥及共享授权码不得放进 dart-define。
class NmtsCloud {
  NmtsCloud._();

  static const baseUrl = String.fromEnvironment('NMTS_CLOUD_BASE_URL');

  static String? endpoint(String path) {
    final base = Uri.tryParse(baseUrl);
    if (base == null || base.scheme != 'https' || base.host.isEmpty ||
        base.userInfo.isNotEmpty || base.hasQuery || base.hasFragment ||
        (base.hasPort && base.port != 443)) return null;
    final prefix = base.path.replaceFirst(RegExp(r'/+$'), '');
    return base.replace(path: '$prefix/$path').toString();
  }
}

/// 仅保存用户在「云端授权」中输入的个人授权码，独立于旧版网关 JWT。
class NmtsCloudSession {
  NmtsCloudSession._();
  static const _key = 'nmtsCloudAccessTokenV1';

  static Future<String?> read() async {
    final preferences = await SharedPreferences.getInstance();
    final token = preferences.getString(_key)?.trim();
    return token == null || token.isEmpty ? null : token;
  }

  static String normalize(String accessToken) {
    final token = accessToken.trim();
    if (!RegExp(r'^[A-Za-z0-9._~-]{24,256}$').hasMatch(token)) {
      throw const FormatException('请输入完整的 24 至 256 位云端授权码');
    }
    return token;
  }

  static Future<void> save(String accessToken) async {
    final token = normalize(accessToken);
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setString(_key, token)) {
      throw StateError('云端授权码保存失败，请重试');
    }
  }

  static Future<void> clear() async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.remove(_key)) {
      throw StateError('云端授权码清除失败，请重试');
    }
  }
}
