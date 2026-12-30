import 'dart:async';

import 'package:dio/dio.dart';
import 'tingyou_web_api.dart';

import '../services/source_config.dart';
import 'models.dart';
import 'source_registry.dart';

class ApiException implements Exception {
  final String message;
  ApiException(this.message);

  @override
  String toString() => message;
}

class TingyouNetworkFailure extends ApiException {
  TingyouNetworkFailure() : super('听友暂时连接不上，请检查网络后重试');
}

Map<String, dynamic> asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return <String, dynamic>{};
}

List<dynamic> asList(Object? value) {
  if (value is List) return value;
  return const [];
}

int asInt(Object? value, [int fallback = 0]) {
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? fallback;
}

String? asString(Object? value) {
  if (value == null) return null;
  final s = '$value';
  return s.isEmpty ? null : s;
}

/// 听友FM JSON API（对应 iOS APIClient + AlbumRepository）。
class TingYouApi {
  TingYouApi({Dio? dio, TingyouWebApi? backup})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              // 听友当前主域。旧域名会重定向，POST 必须直接发往新地址。
              // 新域 play 接口要求 x-listening-timezone 头，缺失会返回 404（实测）。
              baseUrl: 'https://tingyouba.com/listening-api/',
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              headers: const {
                'User-Agent': 'TingYou-Android/1.0',
                'x-listening-timezone': 'Asia/Shanghai',
              },
            ),
          ),
      _backup = backup ?? TingyouWebApi();

  final Dio _dio;
  final TingyouWebApi _backup;
  static const _cloud = 'children-audio/v2';
  DateTime? _expires;

  /// v2.1.2：连接级瞬时故障退避阶梯（对齐 iOS RetryConfig.transportBackoffSecs
  /// 前两档 0.5s / 1s）。冷启动恰逢 TLS 握手 / DNS / 连接复用抖动时，
  /// 重发请求会重建 TCP/TLS 连接，可显式覆盖该窗口。
  static const List<Duration> _retryBackoffs = [
    Duration(milliseconds: 500),
    Duration(milliseconds: 1000),
  ];

  /// 只重试连接层故障与临时网关错误。
  static bool _isRetryableDioError(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return true;
      case DioExceptionType.badResponse:
        // 网关类 502/503/504 与 iOS HttpRetryPolicy.retryableStatuses 同源。
        final code = e.response?.statusCode;
        return code == 502 || code == 503 || code == 504;
      default:
        return false;
    }
  }

  /// 会话内探测到的可用端点（内存，不持久化——换网络后主域可能恢复）。
  String? _preferredBase;

  /// 端点候选顺序：会话内已验证可用的优先，其后按配置（主域 → fallback）。
  List<String> get _orderedBases {
    // 旧缓存及远程配置可能仍指向迁移前的地址，不能让它们覆盖新版基线。
    final all = SourceConfigStore.current.bases
        .where(
          (b) => !const {
            'tingyou.fm',
            'tingyoufm.com',
          }.contains(Uri.tryParse(b)?.host),
        )
        .toList();
    if (all.isEmpty) all.add(SourceConfigBaseline.apiBase);
    all.add(_cloud);
    final pref = _expires?.isAfter(DateTime.now()) == true
        ? _preferredBase
        : null;
    if (pref != null && all.contains(pref)) {
      return <String>[pref, ...all.where((b) => b != pref)];
    }
    return all;
  }

  /// 合并请求头：配置头（含 x-listening-timezone）为基线，调用方覆盖。
  Map<String, String> _mergedHeaders(Map<String, String> extra) {
    final h = <String, String>{...SourceConfigStore.current.headers};
    h.addAll(extra);
    return h;
  }

  // 每条线路只尝试一次，两个端点都遇到瞬时故障后再退避重试。
  // 检测使用独立的总时限，避免离开页面后仍持续请求。
  Future<Map<String, dynamic>> _requestWithRetry(
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    bool form = false,
    bool fresh = false,
    CancelToken? probeToken,
  }) async {
    final routes = _orderedBases;
    for (var attempt = 0; attempt <= _retryBackoffs.length; attempt++) {
      final base = routes[attempt % routes.length];
      final cloud = base == _cloud;
      if (attempt >= routes.length) {
        if (probeToken != null) break;
        await Future<void>.delayed(_retryBackoffs[attempt - 1]);
      }
      if (probeToken?.isCancelled == true) break;
      final cancel = probeToken ?? CancelToken();
      final deadline = probeToken == null
          ? Timer(
              Duration(seconds: cloud ? 12 : 6),
              () => cancel.cancel('timeout'),
            )
          : null;
      try {
        final options = Options(
          method: body == null ? 'GET' : 'POST',
          contentType: form ? Headers.formUrlEncodedContentType : null,
          headers: cloud
              ? null
              : _mergedHeaders({if (fresh) 'Cache-Control': 'no-cache'}),
          connectTimeout: Duration(milliseconds: cloud ? 3600 : 2200),
          receiveTimeout: Duration(seconds: cloud ? 10 : 4),
          followRedirects: false,
        );
        final Map<String, dynamic> data;
        if (cloud) {
          data = await _backup.native(path, query, body, options, cancel);
        } else {
          final result = await _dio.request<dynamic>(
            '$base$path',
            queryParameters: query,
            data: body,
            cancelToken: cancel,
            options: options,
          );
          data = asMap(result.data);
        }
        if (data.isEmpty) continue;
        if (path.startsWith('chapters/')) {
          if (data['available'] == false) throw ApiException('本书暂不可用');
          if (asInt(data['id']) != int.parse(path.split('/').last)) continue;
          final rows = asList(data['chapters']);
          if (rows.isEmpty ||
              rows.any(
                (e) =>
                    asInt(asMap(e)['index']) < 1 || asInt(asMap(e)['id']) < 1,
              )) {
            continue;
          }
        }
        if (path == 'rank' &&
            (data['items'] is! List ||
                (probeToken != null && asList(data['items']).isEmpty))) {
          continue;
        }
        if (path == 'search' && data['results'] is! List) continue;
        if (path == 'category' && data['data'] is! List) continue;
        if (path.startsWith('album/') &&
            asInt(data['id']) != int.parse(path.split('/').last)) {
          continue;
        }
        if (path == 'play' &&
            asString(data['play_url'] ?? data['playUrl']) == null) {
          throw ApiException('听友未返回播放地址');
        }
        if (_preferredBase != base ||
            _expires?.isAfter(DateTime.now()) != true) {
          _preferredBase = base;
          _expires = DateTime.now().add(const Duration(minutes: 5));
        }
        return data;
      } on DioException catch (e) {
        if (probeToken?.isCancelled == true) break;
        if (e.type == DioExceptionType.cancel && deadline?.isActive == false) {
          continue;
        }
        if (!_isRetryableDioError(e)) {
          final code = e.response?.statusCode;
          if ((code != null && code >= 300 && code < 400) ||
              code == 404 ||
              e.type == DioExceptionType.badCertificate) {
            continue;
          }
          throw ApiException('听友请求未成功，请稍后重试');
        }
      } finally {
        deadline?.cancel();
      }
    }
    throw TingyouNetworkFailure();
  }

  AppAlbum _albumFromDto(Map<String, dynamic> m) => AppAlbum(
    albumId: asInt(m['id']),
    title: asString(m['title']) ?? '',
    author: asString(m['author']),
    teller: asString(m['teller']),
    // 服务端实际返回 snake_case；保留 camelCase 兼容以便测试桩/未来改版不失效。
    coverUrl: asString(m['cover_url']) ?? asString(m['coverUrl']),
    intro:
        asString(m['intro']) ??
        asString(m['description']) ??
        asString(m['synopsis']),
    chapterCount: m['count'] == null ? null : asInt(m['count']),
    playCount: (m['play_count'] ?? m['playCount']) == null
        ? null
        : asInt(m['play_count'] ?? m['playCount']),
    updatedAt:
        int.tryParse('${m["updated_at"] ?? m["updatedAt"]}') ??
        DateTime.tryParse(
          '${m["updated_at"] ?? m["updatedAt"]}',
        )?.millisecondsSinceEpoch,
    status: m['status'] == null ? null : asInt(m['status']),
    available: m['available'] as bool?,
    source: SourceRegistry.tingyou,
  );

  AppChapter _chapterFromDto(Map<String, dynamic> m) => AppChapter(
    chapterId: asInt(m['id']),
    index: asInt(m['index']),
    title: asString(m['title']) ?? '',
    durationSec: m['duration'] == null ? null : asInt(m['duration']),
  );

  Future<({List<AppAlbum> items, bool hasMore})> rank({
    required String section,
    int page = 1,
    CancelToken? probeToken,
  }) async {
    final body = await _requestWithRetry(
      'rank',
      probeToken: probeToken,
      query: {'section': section, 'page': page},
    );
    final items = asList(
      body['items'],
    ).whereType<Map>().map((e) => _albumFromDto(asMap(e))).toList();
    return (items: items, hasMore: _hasMore(body));
  }

  /// v2.4.7 · 三段式真分类：category=1 评书 / category=2 小说，可加 type 细分。
  Future<({List<AppAlbum> items, bool hasMore})> category({
    required int catId,
    int? typeId,
    int page = 1,
  }) async {
    final query = <String, dynamic>{
      'category': catId,
      'cat_id': catId,
      'page': page,
    };
    if (typeId != null) {
      query['type'] = typeId;
      query['type_id'] = typeId;
    }
    final body = await _requestWithRetry('category', query: query);
    final items = asList(
      body['data'],
    ).whereType<Map>().map((e) => _albumFromDto(asMap(e))).toList();
    final p = asInt(body['page'], 1);
    final pages = asInt(body['pages'], 1);
    return (items: items, hasMore: p < pages);
  }

  Future<({List<AppAlbum> items, bool hasMore})> search({
    required String keyword,
    int page = 1,
  }) async {
    final body = await _requestWithRetry(
      'search',
      body: {'keyword': keyword, 'page': page},
    );
    final items = asList(
      body['results'],
    ).whereType<Map>().map((e) => _albumFromDto(asMap(e))).toList();
    return (items: items, hasMore: _hasMore(body));
  }

  static bool _hasMore(Map<String, dynamic> body) =>
      body['has_more'] == true || body['hasMore'] == true;

  Future<AppAlbum> detail(int albumId) async {
    final body = await _requestWithRetry('album/$albumId');
    return _albumFromDto(body);
  }

  Future<List<AppChapter>> chapters(
    int albumId, {
    bool fresh = false,
    CancelToken? probeToken,
  }) async {
    final body = await _requestWithRetry(
      'chapters/$albumId',
      fresh: fresh,
      probeToken: probeToken,
    );
    return asList(
      body['chapters'],
    ).whereType<Map>().map((e) => _chapterFromDto(asMap(e))).toList();
  }

  /// 以可用专辑的真实目录作为判断依据。小目录优先，避免大部头拖慢检测。
  Future<void> probe() async {
    final token = CancelToken();
    // 榜单和真实目录是两次串行请求；云端冷启动时合计可能超过 12 秒。
    // 共享总时限仍会取消在途请求，不额外重跑整轮检测。
    final timeout = Timer(
      const Duration(seconds: 25),
      () => token.cancel('timeout'),
    );
    try {
      final books =
          (await rank(section: 'recommend', probeToken: token)).items
              .where(
                (a) =>
                    a.albumId > 0 &&
                    a.available != false &&
                    a.chapterCount != 0,
              )
              .toList()
            ..sort(
              (a, b) => (a.chapterCount ?? 999999).compareTo(
                b.chapterCount ?? 999999,
              ),
            );
      for (final book in books.take(2)) {
        try {
          if ((await chapters(
            book.albumId,
            fresh: true,
            probeToken: token,
          )).isNotEmpty) {
            return;
          }
        } on ApiException {
          continue;
        }
      }
      throw ApiException('听友未返回可用目录');
    } finally {
      timeout.cancel();
    }
  }

  Future<String> playUrl(int albumId, int chapterIdx) async {
    final body = await _requestWithRetry(
      'play',
      form: true,
      body: {'album_id': '$albumId', 'chapter_idx': '$chapterIdx'},
    );
    final url = asString(body['play_url']) ?? asString(body['playUrl']);
    if (url == null || url.isEmpty) {
      throw ApiException('听友 未返回播放地址');
    }
    return url;
  }
}
