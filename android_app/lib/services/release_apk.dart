import 'package:dio/dio.dart';

import '../core/app_meta.dart';

/// 下载地址、大小和摘要必须指向同一正式版 APK。第三方只负责传输。
class ReleaseApk {
  const ReleaseApk._(this.url, this.size, this.sha256);

  static const name = 'tingyou-android-release.apk';
  static const _base = '${AppMeta.repoUrl}/releases/download/';
  static final _tag = RegExp(r'^v[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$');
  static final _digest = RegExp(r'^sha256:([0-9a-fA-F]{64})$');

  final String url;
  final int size;
  final String? sha256;

  static String? parseDigest(Object? value) => value is String
      ? _digest.firstMatch(value)?.group(1)?.toLowerCase()
      : null;

  static ReleaseApk? parse(Map release, {required bool trusted}) {
    final tag = release['tag_name'];
    final assets = release['assets'];
    if (tag is! String || !_tag.hasMatch(tag) || assets is! List ||
        release['draft'] == true || release['prerelease'] == true) {
      return null;
    }
    final url = '$_base$tag/$name';
    for (final item in assets) {
      if (item is! Map || item['name'] != name || item['browser_download_url'] != url ||
          (item.containsKey('state') && item['state'] != 'uploaded')) {
        continue;
      }
      final size = item['size'];
      if (size is! int || size <= 0) continue;
      final hash = trusted ? parseDigest(item['digest']) : null;
      return ReleaseApk._(url, size, hash);
    }
    return null;
  }

  /// 旧版自有接口不含摘要。只在点下载时按标签查询，避免 latest 已切换版本。
  /// 官方 API 不可达时允许完整下载，原生仍必须校验版本、包名和签名。
  static Future<String?> resolveSha256(
    String directUrl,
    int? expectedSize,
    String? knownSha256, {
    Future<Map> Function(String tag)? fetch,
  }) async {
    if (!directUrl.startsWith(_base)) return null;
    final tag = directUrl.substring(_base.length).split('/').first;
    if (!_tag.hasMatch(tag) || directUrl != '$_base$tag/$name') return null;
    if (knownSha256 != null && _digest.hasMatch('sha256:$knownSha256')) {
      return knownSha256.toLowerCase();
    }
    try {
      final data = await (fetch ?? _byTag)(tag);
      final apk = parse(data, trusted: true);
      if (apk == null || apk.url != directUrl || apk.size != expectedSize ||
          data['draft'] != false || data['prerelease'] != false) {
        return null;
      }
      return apk.sha256;
    } catch (_) {
      return null;
    }
  }

  static Future<Map> _byTag(String tag) async {
    final client = Dio();
    try {
      final url = 'https://api.github.com/repos/tangxl00/tingshu/releases/tags/$tag';
      final response = await client.get<Map>(
        url,
        options: Options(
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'TingYou/${AppMeta.version}',
          },
          followRedirects: false,
        ),
      ).timeout(const Duration(seconds: 3));
      if (response.statusCode != 200 || response.realUri.toString() != url) {
        throw const FormatException('无效的发布来源');
      }
      return response.data!;
    } finally {
      client.close(force: true);
    }
  }
}
