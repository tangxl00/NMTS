import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'source_registry.dart';
import 'tingyou_api.dart' show ApiException;
import 'ximalaya_catalog.dart';

/// 喜马拉雅付费/VIP 类错误：message 直接展示给用户。
class XimalayaPaidException extends ApiException {
  XimalayaPaidException(super.message);
}

/// 账号 Cookie：云端下发（腾讯云 SCF 凭据端点，Cookie 只存云端凭据管理/SSM）。
/// 客户端运行时经 Bearer 鉴权拉取并缓存本地；仓库与安装包均不包含明文。
class XimalayaSession {
  XimalayaSession._();

  static const _prefsKey = 'xmly_cookie_v1';
  static const _prefsAtKey = 'xmly_cookie_at_v1';
  static const _endpoint =
      'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/xmly-session';

  /// 构建期由 GitHub Secrets 经 --dart-define 注入，与云端 XMLY_SESSION_TOKEN 同值。
  static const _sessionKey = String.fromEnvironment('XMLY_SESSION_KEY');

  /// 本地缓存最长复用时间：过期后向云端换一次新 Cookie（云端 Cookie 轮换自动跟上）。
  static const _cacheTtl = Duration(hours: 12);

  static DateTime _lastAttempt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 粗校验：Cookie 头至少含 1&_token=（云端下发的 Cookie 没有独立的 1&_uid 键）。
  static bool looksValid(String raw) => raw.contains('1&_token=');

  static Future<String?> read() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_prefsKey);
  }

  static Future<void> _save(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, value);
    await prefs.setInt(_prefsAtKey, DateTime.now().millisecondsSinceEpoch);
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
    await prefs.remove(_prefsAtKey);
  }

  static Future<bool> _cacheFresh() async {
    final prefs = await SharedPreferences.getInstance();
    final at = prefs.getInt(_prefsAtKey) ?? 0;
    if (at <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch - at < _cacheTtl.inMilliseconds;
  }

  /// 播放前调用：本地缓存有效且未过期直接复用；缺失、无效或过期时向云端拉取（失败降级旧缓存）。
  static Future<String?> ensure() async {
    final cached = await read();
    if (cached != null && looksValid(cached)) {
      if (await _cacheFresh()) return cached;
      return (await refresh(force: true)) ?? cached;
    }
    return refresh(force: true);
  }

  /// 拉取云端登录态。失败静默降级：返回本地缓存或 null（仅影响付费集）。
  /// [force] 为 true 时绕过 5 分钟节流（缓存过期或取流被判失效时立即重拉）。
  static Future<String?> refresh({bool force = false}) async {
    if (_sessionKey.isEmpty) return read();
    final now = DateTime.now();
    if (!force && now.difference(_lastAttempt) < const Duration(minutes: 5)) {
      return read();
    }
    _lastAttempt = now;
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 4),
        receiveTimeout: const Duration(seconds: 4),
        validateStatus: (_) => true,
      ));
      final res = await dio.get<dynamic>(
        _endpoint,
        options: Options(
          headers: {'Authorization': 'Bearer $_sessionKey'},
          responseType: ResponseType.json,
        ),
      );
      final body = res.data;
      final map = body is Map ? body : const <dynamic, dynamic>{};
      final raw = '${map['cookie'] ?? ''}';
      if (res.statusCode == 200 && looksValid(raw)) {
        await _save(raw);
        return raw;
      }
    } catch (_) {
      // 云端暂不可用：不打断播放流程。
    }
    return read();
  }
}

class XimalayaApi {
  XimalayaApi({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 20),
              validateStatus: (_) => true,
            ));

  final Dio _dio;

  static const pcUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Safari/537.36';
  static const mobileUa =
      'ting_v3.0.3_c5(CFNetwork, iOS 16.2, iPhone13,4) ;xmly(lite)/3.0.3/ios_1';
  static const _acceptLanguage =
      'zh-Hans-US;q=1, en-GB;q=0.9, en-US;q=0.8, zh-Hant-US;q=0.7';

  static const _aesKey = 'a0QnjTaA9YicRj7H';
  static const _rc4Key = 'MZe3GV3txvMOKb1p';
  static const _pageSize = 30;
  static const _maxPages = 200;
  static const _feedPageSize = 20;

  final Map<int, ({DateTime at, List<AppChapter> items})> _chapterCache = {};

  // ---------- 搜索 ----------

  Future<List<AppAlbum>> search(String keyword, {int page = 1}) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final cookie = await XimalayaSession.read();
    try {
      final res = await _dio.get<dynamic>(
        'https://www.ximalaya.com/revision/search',
        queryParameters: {'core': 'album', 'kw': kw, 'page': page, 'rows': 20},
        options: Options(headers: _pcHeaders(cookie), responseType: ResponseType.json),
      );
      final docs = _digList(_asMap(res.data), ['data', 'result', 'response', 'docs']);
      final items = <AppAlbum>[];
      final seen = <int>{};
      for (final d in docs) {
        final a = _albumFromDoc(_asMap(d));
        if (a.albumId > 0 && seen.add(a.albumId)) items.add(a);
      }
      if (items.isNotEmpty) return items;
    } catch (_) {}
    return page == 1 ? _searchSuggest(kw) : const [];
  }

  Future<List<AppAlbum>> _searchSuggest(String kw) async {
    try {
      final res = await _dio.get<dynamic>(
        'https://www.ximalaya.com/revision/suggest',
        queryParameters: {'kw': kw},
        options: Options(
          headers: _pcHeaders(await XimalayaSession.read()),
          responseType: ResponseType.json,
        ),
      );
      final r = _digMap(_asMap(res.data), ['data', 'result']);
      final list = (r['albumResultList'] as List?) ?? const [];
      final out = <AppAlbum>[];
      final seen = <int>{};
      for (final e in list) {
        final a = _albumFromDoc(_asMap(e));
        if (a.albumId > 0 && seen.add(a.albumId)) out.add(a);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  AppAlbum _albumFromDoc(Map<String, dynamic> d) {
    final id = _int(d['id'] ?? d['albumId']) ?? 0;
    final title = _cleanText('${d['title'] ?? d['albumTitle'] ?? ''}');
    return AppAlbum(
      albumId: id,
      title: title.isEmpty ? '专辑$id' : title,
      author: _strOrNull(_cleanText('${d['nickname'] ?? d['author'] ?? d['announcer'] ?? ''}')),
      coverUrl: _cover('${d['cover_path'] ?? d['coverUrl'] ?? d['imgPath'] ?? d['cover'] ?? ''}'),
      chapterCount: _int(d['tracks'] ?? d['tracksCount'] ?? d['tracks_count']),
      playCount: _int(d['play'] ?? d['playCount']),
      available: true,
      source: SourceRegistry.ximalayaFm,
      detailPath: '$id',
    );
  }

  // ---------- 专辑详情 ----------

  Future<AppAlbum?> albumDetail(int albumId) async {
    final cookie = await XimalayaSession.read();
    final res = await _dio.get<dynamic>(
      'https://www.ximalaya.com/revision/album/v1/simple',
      queryParameters: {'albumId': albumId},
      options: Options(headers: _pcHeaders(cookie), responseType: ResponseType.json),
    );
    final body = _asMap(res.data);
    if (_int(body['ret']) != 200) {
      throw ApiException('喜马拉雅专辑信息获取失败（ret=${body['ret']}）');
    }
    final m = _digMap(body, ['data', 'albumPageMainInfo']);
    if (m.isEmpty) return null;
    final id = _int(m['albumId'] ?? m['id']) ?? albumId;
    final intro = _cleanMultiline('${m['shortIntro'] ?? ''}');
    final rich = _cleanMultiline('${m['richIntro'] ?? ''}');
    return AppAlbum(
      albumId: id,
      title: _cleanText('${m['albumTitle'] ?? ''}'),
      author: _strOrNull(_cleanText('${m['anchorName'] ?? ''}')),
      coverUrl: _cover('${m['cover'] ?? ''}'),
      intro: intro.isNotEmpty ? intro : _strOrNull(rich),
      chapterCount: _int(m['tracksCount'] ?? m['tracks']),
      playCount: _int(m['playCount']),
      status: _int(m['isFinished']),
      available: true,
      source: SourceRegistry.ximalayaFm,
      detailPath: '$id',
    );
  }

  // ---------- 章节列表 ----------

  Future<List<AppChapter>> chapters(int albumId, {bool forceRefresh = false}) async {
    final hit = _chapterCache[albumId];
    if (!forceRefresh &&
        hit != null &&
        DateTime.now().difference(hit.at) < const Duration(minutes: 10)) {
      return hit.items;
    }
    final cookie = await XimalayaSession.read();
    final rows = <Map<String, dynamic>>[];
    final seen = <int>{};
    for (var page = 1; page <= _maxPages; page++) {
      final res = await _dio.get<dynamic>(
        'https://www.ximalaya.com/revision/play/v1/show',
        queryParameters: {'id': albumId, 'num': page, 'size': _pageSize, 'ptype': 0},
        options: Options(
          headers: _pcHeaders(cookie, albumId: albumId),
          responseType: ResponseType.json,
        ),
      );
      final body = _asMap(res.data);
      if (_int(body['ret']) != 200) {
        throw ApiException('喜马拉雅章节加载失败（ret=${body['ret']}）');
      }
      final raw = ((_asMap(body['data'])['tracksAudioPlay']) as List?) ?? const [];
      var added = 0;
      for (final r in raw.map(_asMap)) {
        final tid = _int(r['trackId']) ?? 0;
        if (tid > 0 && seen.add(tid)) {
          rows.add(r);
          added++;
        }
      }
      if (raw.length < _pageSize || added == 0) break;
    }
    rows.sort((a, b) {
      final ia = _int(a['index']) ?? 0;
      final ib = _int(b['index']) ?? 0;
      if (ia != ib) return ia.compareTo(ib);
      return (_int(a['trackId']) ?? 0).compareTo(_int(b['trackId']) ?? 0);
    });
    final items = <AppChapter>[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final title = _cleanText('${r['trackName'] ?? ''}');
      items.add(AppChapter(
        chapterId: _int(r['trackId'])!,
        index: i,
        title: title.isEmpty ? '第${i + 1}集' : title,
        durationSec: _int(r['duration']),
      ));
    }
    _chapterCache[albumId] = (at: DateTime.now(), items: items);
    return items;
  }

  // ---------- 分类专辑 ----------

  /// 喜马拉雅分类专辑列表：categoryId 为一级分类 id，metadataValue 为二级筛选值。
  Future<({List<AppAlbum> items, bool hasMore})> categoryAlbums(
    int categoryId, {
    String? metadataValue,
    int page = 1,
  }) async {
    final res = await _dio.get<dynamic>(
      'https://www.ximalaya.com/revision/category/v2/albums',
      queryParameters: {
        'categoryId': categoryId,
        'pageNum': page,
        'pageSize': _feedPageSize,
        'sort': 1,
        if (metadataValue != null && metadataValue.isNotEmpty)
          'metadataValues': metadataValue,
      },
      options: Options(
        headers: _pcHeaders(null),
        responseType: ResponseType.json,
      ),
    );
    final body = _asMap(res.data);
    if (_int(body['ret']) != 200) {
      throw ApiException('喜马拉雅分类内容获取失败（ret=${body['ret']}）');
    }
    final data = _asMap(body['data']);
    final raw = (data['albums'] as List?) ?? const [];
    final items = <AppAlbum>[];
    final seen = <int>{};
    for (final e in raw.map(_asMap)) {
      final id = _int(e['albumId']) ?? 0;
      if (id <= 0 || !seen.add(id)) continue;
      final title = _cleanText('${e['albumTitle'] ?? ''}');
      items.add(AppAlbum(
        albumId: id,
        title: title.isEmpty ? '专辑$id' : title,
        author: _strOrNull(_cleanText('${e['albumUserNickName'] ?? ''}')),
        coverUrl: _cover('${e['albumCoverPath'] ?? ''}'),
        chapterCount: _int(e['albumTrackCount']),
        playCount: _int(e['albumPlayCount']),
        available: true,
        source: SourceRegistry.ximalayaFm,
        detailPath: '$id',
      ));
    }
    final total = _int(data['total']) ?? 0;
    return (
      items: items,
      hasMore: items.isNotEmpty && page * _feedPageSize < total,
    );
  }

  // ---------- 官方热榜 ----------

  /// 喜马拉雅热榜：v3/element 一次返回 6 个子榜（精选/人气/热播/飙升/畅销/上新）。
  Future<List<XimalayaRankBoard>> rankBoards() async {
    final res = await _dio.get<dynamic>(
      'https://www.ximalaya.com/revision/rank/v3/element',
      queryParameters: {'rankingId': 100006, 'pageNum': 1},
      options: Options(
        headers: _pcHeaders(null),
        responseType: ResponseType.json,
      ),
    );
    final body = _asMap(res.data);
    if (_int(body['ret']) != 200) {
      throw ApiException('喜马拉雅热榜获取失败（ret=${body['ret']}）');
    }
    final raw = (_asMap(body['data'])['rankList'] as List?) ?? const [];
    final boards = <XimalayaRankBoard>[];
    for (final b in raw.map(_asMap)) {
      final title = _cleanText('${b['title'] ?? ''}');
      final albums = <AppAlbum>[];
      final seen = <int>{};
      for (final e in (((b['albums']) as List?) ?? const []).map(_asMap)) {
        final id = _int(e['id']) ?? 0;
        if (id <= 0 || !seen.add(id)) continue;
        final name = _cleanText('${e['albumTitle'] ?? ''}');
        albums.add(AppAlbum(
          albumId: id,
          title: name.isEmpty ? '专辑$id' : name,
          author: _strOrNull(_cleanText('${e['anchorName'] ?? ''}')),
          coverUrl: _cover('${e['cover'] ?? ''}'),
          chapterCount: _int(e['trackCount']),
          playCount: _int(e['playCount']),
          available: true,
          source: SourceRegistry.ximalayaFm,
          detailPath: '$id',
        ));
      }
      if (title.isNotEmpty && albums.isNotEmpty) {
        boards.add(XimalayaRankBoard(
          title,
          _cleanText('${b['subtitle'] ?? ''}'),
          albums,
        ));
      }
    }
    return boards;
  }

  // ---------- 播放地址 ----------

  /// 全局串行链：所有取流请求排队执行，同一时刻最多 1 个请求打到喜马拉雅。
  static Future<void> _playChain = Future<void>.value();

  /// 同集播放地址短缓存：同一集 5 分钟内重复播放直接复用，不再取流。
  static final Map<int, (DateTime, ResolvedAudio)> _playCache =
      <int, (DateTime, ResolvedAudio)>{};
  static const _playCacheTtl = Duration(minutes: 5);

  static Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _playChain = _playChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<ResolvedAudio> playUrl(int trackId) {
    final hit = _playCache[trackId];
    if (hit != null && DateTime.now().difference(hit.$1) < _playCacheTtl) {
      return Future.value(hit.$2);
    }
    return _serialized(() async {
      final again = _playCache[trackId];
      if (again != null && DateTime.now().difference(again.$1) < _playCacheTtl) {
        return again.$2;
      }
      final resolved = await _playUrl(trackId);
      _playCache[trackId] = (DateTime.now(), resolved);
      return resolved;
    });
  }

  Future<ResolvedAudio> _playUrl(int trackId) async {
    final cookie = await XimalayaSession.ensure();
    final head = await _trackHead(trackId, cookie);
    final link = _https(
      '${head?['play_path_64'] ?? head?['play_path_32'] ?? head?['play_path'] ?? ''}',
    );
    if (link.isNotEmpty) {
      _checkAudioHost(link);
      return ResolvedAudio(url: link);
    }
    final paid = head?['is_paid'] == true || head?['isPaid'] == true;
    if (cookie == null || cookie.isEmpty) {
      if (paid) {
        throw XimalayaPaidException(
            '喜马拉雅云端登录态暂不可用，付费内容请稍后重试或切换其它音源');
      }
      throw ApiException('喜马拉雅未返回可用音频地址（资源可能已下架）');
    }
    // 云端下发 Cookie 兜底；付费集统一走支付域取流。
    return _paidPlayUrl(trackId, cookie);
  }

  Future<Map<String, dynamic>?> _trackHead(int trackId, String? cookie) async {
    try {
      final res = await _dio.get<dynamic>(
        'https://m.ximalaya.com/tracks/$trackId.json',
        options: Options(
          headers: {
            'User-Agent': mobileUa,
            'Referer': 'https://m.ximalaya.com/',
            if (cookie != null) 'Cookie': cookie,
          },
          responseType: ResponseType.json,
        ),
      );
      if (res.statusCode != 200) return null;
      final m = _asMap(res.data);
      return m.isEmpty ? null : m;
    } catch (_) {
      return null;
    }
  }

  Future<ResolvedAudio> _paidPlayUrl(int trackId, String cookie) async {
    var res = await _requestPaidTrack(trackId, cookie);
    if (res.statusCode == 401 || res.statusCode == 403) {
      // 本地缓存的 Cookie 可能已被喜马拉雅作废：强刷云端凭据，换新后重试一次。
      final fresh = await XimalayaSession.refresh(force: true);
      if (fresh != null && fresh.isNotEmpty) {
        res = await _requestPaidTrack(trackId, fresh);
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        await XimalayaSession.clear();
        throw XimalayaPaidException('喜马拉雅云端登录态已失效，请稍后重试或切换其它音源');
      }
    }
    final body = _asMap(res.data);
    final ret = _int(body['ret']);
    final fileId = '${body['fileId'] ?? ''}';
    final ep = '${body['ep'] ?? ''}';
    if (ret != 0 || fileId.isEmpty || ep.isEmpty) {
      if (ret == 726) {
        throw XimalayaPaidException(
            '该集暂无播放权益（或云端登录态已失效），请切换其它音源');
      }
      if (ret == 130 || ret == 76) {
        throw ApiException('喜马拉雅未找到该单集（ret=$ret）');
      }
      throw ApiException('喜马拉雅取流失败（ret=$ret ${body['msg'] ?? ''}）'.trim());
    }
    final domain = _https('${body['domain'] ?? ''}');
    final path = _decryptPath(fileId);
    final sig = _decryptEp(ep);
    final url = '$domain/download/1.0.0/$path'
        '?buy_key=${sig[0]}&sign=${sig[1]}&timestamp=${sig[3]}&token=${sig[2]}'
        '&duration=${_int(body['duration']) ?? 0}';
    _checkAudioHost(url);
    return ResolvedAudio(url: url);
  }

  Future<Response<dynamic>> _requestPaidTrack(int trackId, String cookie) {
    final ms = DateTime.now().millisecondsSinceEpoch;
    return _dio.get<dynamic>(
      'https://mpaywsa.ximalaya.com/mobile/track/pay/$trackId/ts-$ms',
      queryParameters: {'device': 'iPhone', 'trackQualityLevel': 1},
      options: Options(
        headers: {
          'Cookie': cookie,
          'User-Agent': mobileUa,
          'Accept-Language': _acceptLanguage,
        },
        responseType: ResponseType.json,
      ),
    );
  }

  // ---------- 解密 ----------

  String _decryptPath(String fileId) {
    final encrypter = enc.Encrypter(
      enc.AES(enc.Key.fromUtf8(_aesKey), mode: enc.AESMode.ecb, padding: 'PKCS7'),
    );
    var plain = encrypter.decrypt64(fileId.trim());
    if (plain.startsWith('{')) {
      final j = jsonDecode(plain);
      if (j is Map) {
        plain = '${j['path'] ?? j['data'] ?? ''}';
      }
    }
    if (plain.isEmpty) throw ApiException('喜马拉雅音频路径解析失败');
    return plain;
  }

  List<String> _decryptEp(String ep) {
    var s = ep.trim();
    s = s.padRight(s.length + ((4 - s.length % 4) % 4), '=');
    final raw = _rc4(utf8.encode(_rc4Key), base64.decode(s));
    final parts = utf8.decode(raw).split('-');
    if (parts.length < 4) throw ApiException('喜马拉雅签名参数解析失败');
    return parts;
  }

  static Uint8List _rc4(List<int> key, List<int> data) {
    final s = List<int>.generate(256, (i) => i);
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j + s[i] + key[i % key.length]) & 255;
      final t = s[i];
      s[i] = s[j];
      s[j] = t;
    }
    var i = 0;
    j = 0;
    final out = Uint8List(data.length);
    for (var n = 0; n < data.length; n++) {
      i = (i + 1) & 255;
      j = (j + s[i]) & 255;
      final t = s[i];
      s[i] = s[j];
      s[j] = t;
      out[n] = data[n] ^ s[(s[i] + s[j]) & 255];
    }
    return out;
  }

  // ---------- 探测 ----------

  Future<void> probe() async {
    final items = await search('有声书');
    if (items.isEmpty) throw ApiException('喜马拉雅搜索未返回结果');
  }

  // ---------- 工具 ----------

  Map<String, String> _pcHeaders(String? cookie, {int? albumId}) => {
        'User-Agent': pcUa,
        'Referer': albumId == null
            ? 'https://www.ximalaya.com/'
            : 'https://www.ximalaya.com/album/$albumId',
        'Accept': 'application/json, text/plain, */*',
        if (cookie != null && cookie.isNotEmpty) 'Cookie': cookie,
      };

  void _checkAudioHost(String raw) {
    final uri = Uri.tryParse(raw);
    final host = uri?.host ?? '';
    final ok = uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        host.endsWith('.xmcdn.com');
    if (!ok) throw ApiException('喜马拉雅返回了不安全的音频地址');
  }

  static String _https(String raw) {
    final s = raw.trim();
    if (s.startsWith('http://')) return 'https://${s.substring(7)}';
    if (s.startsWith('//')) return 'https:$s';
    return s;
  }

  static String? _cover(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    s = s.split('!').first;
    if (s.startsWith('http://')) s = 'https://${s.substring(7)}';
    if (s.startsWith('//')) s = 'https:$s';
    if (!s.startsWith('https://') && !s.startsWith('http://')) {
      s = 'https://imagev2.xmcdn.com/${s.replaceFirst(RegExp(r'^/+'), '')}';
    }
    return s;
  }

  static String _cleanText(String raw) {
    var s = raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&#39;', "'");
    return s.replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  static String _cleanMultiline(String raw) => _cleanText(raw);

  static String? _strOrNull(String s) => s.isEmpty ? null : s;

  static Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return v.map((k, val) => MapEntry('$k', val));
    if (v is String && v.trim().isNotEmpty) {
      try {
        final j = jsonDecode(v);
        if (j is Map) return j.map((k, val) => MapEntry('$k', val));
      } catch (_) {}
    }
    return const {};
  }

  static List<dynamic> _digList(Map<String, dynamic> root, List<String> keys) {
    dynamic cur = root;
    for (final k in keys) {
      if (cur is Map && cur.containsKey(k)) {
        cur = cur[k];
      } else {
        return const [];
      }
    }
    return cur is List ? cur : const [];
  }

  static Map<String, dynamic> _digMap(Map<String, dynamic> root, List<String> keys) {
    dynamic cur = root;
    for (final k in keys) {
      if (cur is Map && cur.containsKey(k)) {
        cur = cur[k];
      } else {
        return const {};
      }
    }
    return _asMap(cur);
  }

  static int? _int(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }
}
