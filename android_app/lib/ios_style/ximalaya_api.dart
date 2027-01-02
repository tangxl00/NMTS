import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/nmts_cloud.dart';
import 'models.dart';
import 'source_registry.dart';
import 'tingyou_api.dart' show ApiException;
import 'ximalaya_catalog.dart';

/// 升级时清理旧版遗留的上游登录态；客户端不再读取或请求上游 Cookie。
class XimalayaSession {
  XimalayaSession._();

  static Future<void> clear() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove('xmly_cookie_v1');
    await preferences.remove('xmly_cookie_at_v1');
  }
}

/// NMTS 云端音源协议适配器。平台凭据与上游接口仅由云服务处理。
class XimalayaApi {
  XimalayaApi({
    Dio? dio,
    String? baseUrl,
    Future<String?> Function()? tokenProvider,
  }) : _dio = dio ?? Dio(),
       _baseUrl = baseUrl ?? NmtsCloud.baseUrl,
       _tokenProvider = tokenProvider ?? NmtsCloudSession.read;

  final Dio _dio;
  final String _baseUrl;
  final Future<String?> Function() _tokenProvider;
  Future<void>? _cleanup;

  static const _accessUpgradeMessage = '云端需更新授权验证接口，请联系服务管理员';
  static const _diagnosticCodes = {
    'ACCESS_REQUIRED',
    'ACCESS_SCOPE_DENIED',
    'UPSTREAM_ACCESS_DENIED',
    'PLAYBACK_URL_UNAVAILABLE',
    'UPSTREAM_UNAVAILABLE',
  };

  // Only the cloud contract's fixed codes select local messages. Provider text
  // may contain private details and must never become a user-facing error.
  static String _failureMessage(int? status, Object? data) {
    final rawCode = data is Map ? data['code'] : null;
    final code = rawCode is String && _diagnosticCodes.contains(rawCode)
        ? rawCode : null;
    switch (code) {
      case 'ACCESS_REQUIRED':
        return '请到「我的 → 云端授权」填写有效的个人授权码';
      case 'ACCESS_SCOPE_DENIED':
        return '此授权码仅用于目录检查，请填写个人云端授权码';
      case 'UPSTREAM_ACCESS_DENIED':
        return '内容平台拒绝了云端请求，请联系服务管理员检查平台登录状态或内容权限';
      case 'PLAYBACK_URL_UNAVAILABLE':
        return '云端未获取到可用播放地址，请稍后重试';
      case 'UPSTREAM_UNAVAILABLE':
        return '内容服务暂不可用，请稍后重试';
      default:
        if (status == 401) {
          return '请到「我的 → 云端授权」填写有效的个人授权码';
        }
        if (status == 403) {
          return '云端请求被拒绝，暂时无法确认原因，请联系服务管理员';
        }
        return '云音源暂不可用，请稍后重试';
    }
  }

  Uri _endpoint(String route) {
    final base = Uri.tryParse(_baseUrl);
    if (base == null || base.scheme != 'https' || base.host.isEmpty ||
        base.userInfo.isNotEmpty || base.hasQuery || base.hasFragment ||
        (base.hasPort && base.port != 443)) {
      throw ApiException('云音源尚未配置，请联系服务管理员');
    }
    final prefix = base.path.replaceFirst(RegExp(r'/+$'), '');
    return base.replace(path: '$prefix/audio/v1/$route');
  }

  Future<Map<String, dynamic>> _request(
    String route, [Map<String, Object> query = const {}]
  ) async {
    await (_cleanup ??= XimalayaSession.clear());
    final endpoint = _endpoint(route);
    final token = (await _tokenProvider())?.trim();
    try {
      if (token != null && token.isNotEmpty) NmtsCloudSession.normalize(token);
    } on FormatException {
      throw ApiException('云端授权码格式无效，请到「我的 → 云端授权」更新');
    }
    try {
      final response = await _dio.get<dynamic>(
        endpoint.toString(),
        queryParameters: query,
        options: Options(
          headers: {
            'Accept': 'application/json',
            if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
          },
          followRedirects: false,
          responseType: ResponseType.json,
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 20),
          validateStatus: (status) => status != null && status >= 200 && status < 600,
        ),
      );
      if (response.redirects.isNotEmpty ||
          response.realUri.origin != endpoint.origin ||
          response.realUri.path != endpoint.path) {
        throw ApiException('云音源暂不可用，请稍后重试');
      }
      if (route == 'access' && {404, 405, 501}.contains(response.statusCode)) {
        throw ApiException(_accessUpgradeMessage);
      }
      if (response.statusCode != 200) {
        throw ApiException(_failureMessage(response.statusCode, response.data));
      }
      if (response.data is! Map) {
        throw ApiException(route == 'access'
            ? _accessUpgradeMessage : '云音源暂不可用，请稍后重试');
      }
      return Map<String, dynamic>.from(response.data as Map);
    } on DioException {
      throw ApiException('云音源暂不可用，请稍后重试');
    }
  }

  static List<dynamic> _items(Object? value) {
    if (value is! List) throw ApiException('云音源返回的数据无效');
    return value;
  }

  static Map<String, dynamic> _object(Object? value) {
    if (value is! Map) throw ApiException('云音源返回的数据无效');
    return Map<String, dynamic>.from(value);
  }

  static AppAlbum _album(Object? value) {
    final album = AppAlbum.fromJson({
      ..._object(value),
      'source': SourceRegistry.ximalayaFm,
    });
    if (album.albumId <= 0 || album.title.trim().isEmpty) {
      throw ApiException('云音源返回的专辑无效');
    }
    return album;
  }

  Future<List<AppAlbum>> search(String keyword, {int page = 1}) async {
    final query = keyword.trim();
    if (query.isEmpty) return [];
    final data = await _request('search', {'q': query, 'page': page});
    return _items(data['items']).map(_album).toList();
  }

  Future<AppAlbum?> albumDetail(int albumId) async {
    final data = await _request('album', {'albumId': albumId});
    return data['album'] == null ? null : _album(data['album']);
  }

  Future<List<AppChapter>> chapters(int albumId, {bool forceRefresh = false}) async {
    final data = await _request('chapters', {'albumId': albumId});
    return _items(data['items']).map((value) {
      final row = _object(value);
      final chapter = AppChapter.fromJson({
        ...row,
        'uri': null,
        'paid': row['isPaid'] == true || row['paid'] == true,
      });
      if (chapter.chapterId <= 0 || chapter.index < 0 || chapter.title.trim().isEmpty) {
        throw ApiException('云音源返回的章节无效');
      }
      return chapter;
    }).toList();
  }

  Future<({List<AppAlbum> items, bool hasMore})> categoryAlbums(
    int categoryId, {String? metadataValue, int page = 1}
  ) async {
    if (categoryId <= 0 || page <= 0) {
      throw ApiException('云音源分类或页码无效');
    }
    final subcategory = metadataValue?.trim();
    final data = await _request('browse', {
      'category': categoryId,
      'page': page,
      if (subcategory != null && subcategory.isNotEmpty) 'subcategory': subcategory,
    });
    if (data['hasMore'] is! bool) {
      throw ApiException('云音源返回的分页数据无效');
    }
    return (
      items: _items(data['items']).map(_album).toList(),
      hasMore: data['hasMore'] == true,
    );
  }

  Future<List<XimalayaRankBoard>> rankBoards() async {
    final data = await _request('ranks');
    return _items(data['boards']).map((value) {
      final row = _object(value);
      return XimalayaRankBoard(
        '${row['title'] ?? ''}',
        '${row['subtitle'] ?? ''}',
        _items(row['albums']).map(_album).toList(),
      );
    }).where((board) => board.albums.isNotEmpty).toList();
  }

  Future<ResolvedAudio> playUrl(int albumId, int chapterId) async {
    final data = await _request('play', {'albumId': albumId, 'chapterId': chapterId});
    final raw = data['url'];
    final url = raw is String ? Uri.tryParse(raw) : null;
    if (url == null || url.scheme != 'https' || url.host.isEmpty ||
        url.userInfo.isNotEmpty || url.hasFragment) {
      throw ApiException('云音源未返回有效的播放地址');
    }
    // 只传递云端审核后的短期 URL，不向音频站点发送用户令牌或上游凭据。
    return ResolvedAudio(url: url.toString());
  }

  Future<void> probe() async {
    final access = await _request('access');
    if (access['access'] != 'personal') {
      throw ApiException(_accessUpgradeMessage);
    }
    await categoryAlbums(3);
  }
}
