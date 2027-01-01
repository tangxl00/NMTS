import 'dart:async';

import 'package:dio/dio.dart';

import '../core/app_meta.dart';
import 'apk_installer.dart';
import 'device_id.dart';
import 'nmts_cloud.dart';
import 'release_apk.dart';
import 'required_update.dart';
import 'source_config.dart';
import 'usage_tracker.dart';
import 'wuyu_gateway.dart';

/// 检查更新：数据源走 GitHub Releases。
///
/// 仓库地址与 AppMeta.repoUrl 同源；发布时由 android.yml 在 tag 上创建 Release
/// 并附上 APK，App 读取 latest release 的 tag / body / assets 即可。
class UpdateResult {
  const UpdateResult({
    required this.configured,
    this.error,
    this.latestVersion,
    this.latestName,
    this.changelog,
    this.htmlUrl,
    this.apkUrl,
    this.apkSize,
    this.apkSha256,
    this.publishedAt,
  });

  /// 是否已配置 GitHub 仓库（未配置时不会发起请求）
  final bool configured;
  final String? error;
  final String? latestVersion;
  final String? latestName;
  final String? changelog;
  final String? htmlUrl;
  final String? apkUrl;
  final int? apkSize;
  final String? apkSha256;

  /// Release 发布日期，格式 yyyy-MM-dd
  final String? publishedAt;

  /// v2.0.6：首选镜像下载地址（非 GitHub 直链原样返回）。
  String? get apkDownloadUrl => DownloadMirrors.primary(apkUrl);

  /// v2.0.6：全部下载候选（镜像 + 原直链），供 UI 切换。
  List<String> get apkCandidates => DownloadMirrors.candidates(apkUrl);

  bool get hasNewer {
    if (!configured) return false;
    final v = latestVersion;
    if (v == null) return false;
    return _compareVersion(AppMeta.version, v) < 0;
  }
}

/// 自动模式比较常用镜像和 GitHub 直链，全部失败后才尝试备用镜像。
class DownloadMirrors {
  DownloadMirrors._();

  /// 备用列表的显示顺序，自动模式由原生层比较实际下载速度。
  static const List<String> prefixes = <String>[
    'https://gh-proxy.com/',
    'https://ghproxy.net/',
  ];

  static const backupPrefix = 'https://gh-proxy.org/';

  /// 把 GitHub 直链转成首选镜像链接；非 GitHub 链接原样返回。
  static String? primary(String? url) {
    if (url == null || url.isEmpty) return null;
    if (!isGitHubReleaseAsset(url)) return url;
    return prefixes.first + url;
  }

  /// 手选和自动选线使用相同的候选列表。
  static List<String> candidates(String? url) {
    if (url == null || url.isEmpty) return <String>[];
    if (!isGitHubReleaseAsset(url)) return <String>[url];
    final result = prefixes.map((p) => p + url).toList();
    result.add(url);
    result.add(backupPrefix + url);
    return result;
  }

  /// 只对 release 资产直链加速，api.github.com / Release 页面不动。
  static bool isGitHubReleaseAsset(String url) {
    return url.startsWith('https://github.com/') &&
        url.contains('/releases/download/');
  }
}

/// GitHub 语义化版本比较：等价返回 0，a 大返回 1，a 小返回 -1
int _compareVersion(String a, String b) {
  int toInt(String s) => int.tryParse(s.replaceAll(RegExp(r'\D'), '')) ?? 0;
  final pa = a.split('.');
  final pb = b.split('.');
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? toInt(pa[i]) : 0;
    final y = i < pb.length ? toInt(pb[i]) : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

class AppUpdate {
  AppUpdate._();

  /// GitHub 仓库（检查更新数据源）
  static const String githubOwner = 'tangxl00';
  static const String githubRepo = 'NMTS';

  static bool get configured => githubOwner.isNotEmpty && githubRepo.isNotEmpty;

  /// 只有 GitHub 及其 API 镜像提供普通更新信息。备用下载域名不参与版本查询。
  static const List<String> apiUrls = <String>[
    'https://api.github.com/repos/tangxl00/NMTS/releases/latest',
    'https://gh-proxy.com/https://api.github.com/repos/tangxl00/NMTS/releases/latest',
  ];

  static String get _ownLatest =>
      NmtsCloud.endpoint('latest') ?? 'https://nmts.invalid/latest';

  // 强制门槛只从自有 HTTPS 接口读取，普通更新独立比较 GitHub 发布记录。
  static final policy = UpdatePolicyController(
    fetch: (sendStatistics) => _request(_ownLatest, sendStatistics),
    supportsRelease: ApkInstaller.supportsOfficialRelease,
  );

  static Future<ReleaseResponse> _request(String apiUrl, bool sendStatistics) async {
    if (apiUrl == _ownLatest && NmtsCloud.endpoint('latest') == null) {
      throw StateError('尚未配置 NMTS 云端服务');
    }
    final tracker = UsageTracker.instance;
    if (sendStatistics) await tracker.initialize();
    final identity = sendStatistics ? tracker.identity : null;
    final stats = statisticsHeaders(apiUrl, identity);
    final token = stats.isEmpty ? null : tracker.trackRequest();
    final own = apiUrl == _ownLatest;
    try {
      final resp = await Dio().get(
        apiUrl,
        cancelToken: token,
        options: Options(
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'NMTS/${AppMeta.version}',
            ...stats,
          },
          followRedirects: !own && apiUrl != _githubLatest,
          responseType: ResponseType.json,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
      if ((own || apiUrl == _githubLatest) && (resp.statusCode != 200 ||
          resp.redirects.isNotEmpty || resp.realUri.toString() != apiUrl)) {
        throw const FormatException('无效的更新来源');
      }
      final data = resp.data as Map;
      if (!own) return ReleaseResponse(data);
      return ReleaseResponse(
        data,
        cache: resp.headers.value('x-cache'),
        age: resp.headers.value('x-cache-age'),
        date: resp.headers.value('date'),
      );
    } catch (e) {
      if (identity != null && identical(identity, tracker.identity) &&
          !(e is DioException && CancelToken.isCancel(e))) {
        UsageTracker.instance.recordNetworkFailure(
          source: _updateSourceCode(apiUrl),
          reason: _updateFailureCode(e),
        );
      }
      rethrow;
    } finally {
      if (token != null) tracker.finishRequest(token);
    }
  }

  static Map<String, String> statisticsHeaders(String url, DeviceId? identity,
      {String? cloudEndpoint}) {
    final endpoint = cloudEndpoint ?? NmtsCloud.endpoint('latest');
    if (endpoint == null || identity == null || !identity.enabled || url != endpoint) {
      return const {};
    }
    return {
      'X-Private-Device-Id': identity.id,
      if (identity.alias != null) 'X-Private-Device-Alias': identity.alias!,
    };
  }

  /// v2.5.1：更新源短码（只存分类，不存 URL）。
  static String _updateSourceCode(String url) {
    if (url.contains('gh-proxy.com')) return 'proxy';
    if (url.contains('api.github.com')) return 'github';
    if (url == _ownLatest) return 'cloud';
    return 'other';
  }

  /// v2.5.1：失败原因短码（只存分类，不存错误原文）。
  static String _updateFailureCode(Object e) {
    if (e is DioException) {
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return 'timeout';
        case DioExceptionType.connectionError:
          return 'network';
        case DioExceptionType.badResponse:
          final code = e.response?.statusCode ?? 0;
          if (code == 403) return 'http_403';
          return code >= 500 ? 'http_5xx' : 'http_4xx';
        default:
          return 'other';
      }
    }
    return 'other';
  }

  static String get _downloadBase =>
      'https://github.com/$githubOwner/$githubRepo/releases/latest';

  static const _githubLatest =
      'https://api.github.com/repos/$githubOwner/$githubRepo/releases/latest';

  /// 同版本优先采用有正式包、可信摘要的完整响应，避免旧入口缺摘要时重复查询。
  static UpdateResult preferred(UpdateResult? best, UpdateResult candidate) {
    if (best == null) return candidate;
    final order = _compareVersion(candidate.latestVersion ?? '', best.latestVersion ?? '');
    if (order != 0) return order > 0 ? candidate : best;
    if (candidate.apkUrl != null && (best.apkUrl == null ||
        (best.apkSha256 == null && candidate.apkSha256 != null))) {
      return candidate;
    }
    return best;
  }

  /// 单独更新强制策略和运行配置，接口不可达时不阻塞普通更新。
  static Future<void> _refreshPolicy() async {
    try {
      final data = await policy.refresh(sendStatistics: true);
      if (data == null) return;
      if (data['source_config'] != null) {
        await SourceConfigStore.apply(data['source_config']);
      }
      if (data['gateway'] != null) {
        await GatewayConfigStore.apply(data['gateway']);
      }
    } catch (_) {
      // 保留已有配置。
    }
  }

  static Future<UpdateResult> check() async {
    if (!configured) {
      return const UpdateResult(configured: false);
    }
    unawaited(_refreshPolicy());
    UpdateResult? best;
    for (final apiUrl in apiUrls) {
      try {
        final data = (await _request(apiUrl, true)).data;
        final apk = ReleaseApk.parse(data, trusted: apiUrl == _githubLatest);
        final tag = '${data['tag_name'] ?? ''}';
        final published = '${data['published_at'] ?? ''}';
        final candidate = UpdateResult(
          configured: true,
          latestVersion: tag.isEmpty ? null : tag.replaceFirst(RegExp(r'^v'), ''),
          latestName: '${data['name'] ?? ''}',
          changelog: '${data['body'] ?? ''}'.trim(),
          htmlUrl: '${data['html_url'] ?? _downloadBase}',
          apkUrl: apk?.url,
          apkSize: apk?.size,
          apkSha256: apk?.sha256,
          publishedAt: published.length >= 10 ? published.substring(0, 10) : null,
        );
        best = preferred(best, candidate);
      } catch (_) {
        continue;
      }
    }
    return best ?? UpdateResult(configured: true, error: '检查更新失败，请稍后重试');
  }
}
