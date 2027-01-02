import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/remote_sources.dart';
import 'package:tingyou/ios_style/source_registry.dart';
import 'package:tingyou/ios_style/source_router.dart';
import 'package:tingyou/ios_style/tingyou_api.dart';
import 'package:tingyou/ios_style/ximalaya_api.dart';
import 'package:tingyou/services/nmts_cloud.dart';

const _album = {'albumId': 42, 'title': '云端专辑'};

class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter(this.respond, this.status);

  final Object? Function(RequestOptions request) respond;
  final int status;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(respond(options)), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
  );

  @override
  void close({bool force = false}) {}
}

Dio _fixture(
  Object? Function(RequestOptions request) respond, {
  int status = 200,
}) {
  final dio = Dio();
  dio.httpClientAdapter = _FixtureAdapter(respond, status);
  return dio;
}

XimalayaApi _api(Dio dio, {String? token = 'personal-code-for-nmts-user-0001'}) => XimalayaApi(
  dio: dio,
  baseUrl: 'https://cloud.example/nmts/',
  tokenProvider: () async => token,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('个人授权码独立保存、拒绝空白字符并可清除', () async {
    await NmtsCloudSession.save('  personal-code-for-nmts-user-0001  ');
    expect(await NmtsCloudSession.read(), 'personal-code-for-nmts-user-0001');
    await expectLater(NmtsCloudSession.save('bad code'),
        throwsA(isA<FormatException>()));
    expect(await NmtsCloudSession.read(), 'personal-code-for-nmts-user-0001');
    await NmtsCloudSession.clear();
    expect(await NmtsCloudSession.read(), isNull);
  });

  test('分类发送数字 category 与 subcategory，并使用个人 Bearer 授权', () async {
    SharedPreferences.setMockInitialValues({
      'xmly_cookie_v1': 'legacy-cookie',
      'xmly_cookie_at_v1': 123,
    });
    final api = _api(_fixture((request) {
      expect(request.uri.path, '/nmts/audio/v1/browse');
      expect(request.queryParameters, {
        'category': 3, 'subcategory': '文学', 'page': 2,
      });
      expect(request.headers['Authorization'], 'Bearer personal-code-for-nmts-user-0001');
      expect(request.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('cookie')));
      expect(request.followRedirects, isFalse);
      return {'items': [_album], 'hasMore': true};
    }));
    final result = await api.categoryAlbums(3, metadataValue: '文学', page: 2);
    expect(result.items.single.source, SourceRegistry.ximalayaFm);
    expect(result.hasMore, isTrue);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.containsKey('xmly_cookie_v1'), isFalse);
    expect(preferences.containsKey('xmly_cookie_at_v1'), isFalse);
  });

  test('路由保留二级分类，保存验证先检查个人权限再探测分类 3', () async {
    final routes = <String>[];
    final queries = <Map<String, dynamic>>[];
    final api = _api(_fixture((request) {
      routes.add(request.uri.path);
      queries.add(Map<String, dynamic>.from(request.queryParameters));
      expect(request.headers['Authorization'], 'Bearer personal-code-for-nmts-user-0001');
      if (request.uri.path.endsWith('/access')) return {'access': 'personal'};
      return {'items': <Object>[], 'hasMore': false};
    }));
    await SourceRouter(ximalaya: api)
        .discoverCategory(SourceRegistry.ximalayaFm, '3|文学', page: 2);
    await api.probe();
    expect(routes, [
      '/nmts/audio/v1/browse',
      '/nmts/audio/v1/access',
      '/nmts/audio/v1/browse',
    ]);
    expect(queries, [
      {'category': 3, 'subcategory': '文学', 'page': 2},
      <String, dynamic>{},
      {'category': 3, 'page': 1},
    ]);
  });

  test('目录检查专用码在个人权限检查时被拒绝且不会继续请求目录', () async {
    final routes = <String>[];
    final api = _api(_fixture((request) {
      routes.add(request.uri.path);
      return {'code': 'ACCESS_SCOPE_DENIED', 'error': 'untrusted provider details'};
    }, status: 403));
    await expectLater(api.probe(), throwsA(isA<ApiException>().having(
      (error) => error.message, 'message', '此授权码仅用于目录检查，请填写个人云端授权码',
    )));
    expect(routes, ['/nmts/audio/v1/access']);
  });

  test('播放传递 albumId 与 chapterId，不把授权码传给音频站点', () async {
    final result = await _api(_fixture((request) {
      expect(request.uri.path, '/nmts/audio/v1/play');
      expect(request.queryParameters, {'albumId': 42, 'chapterId': 73});
      return {'url': 'https://audio.example/73.m4a?expires=123'};
    })).playUrl(42, 73);
    expect(result.url, 'https://audio.example/73.m4a?expires=123');
    expect(result.headers, isEmpty);
  });

  test('章节保留付费状态且忽略服务端夹带的直链', () async {
    final chapters = await _api(_fixture((request) {
      expect(request.uri.path, '/nmts/audio/v1/chapters');
      expect(request.queryParameters, {'albumId': 42});
      return {'items': [
        {'chapterId': 73, 'index': 0, 'title': '第一章',
          'isPaid': true, 'uri': 'https://audio.example/bypass'},
      ]};
    })).chapters(42);
    expect(chapters.single.paid, isTrue);
    expect(chapters.single.uri, isNull);
  });

  test('公开内容允许无授权请求，格式无效的个人码仍在本机拒绝', () async {
    var requests = 0;
    final dio = _fixture((_) {
      requests++;
      return {'items': <Object>[], 'hasMore': false};
    });
    for (final token in [null, '']) {
      await _api(dio, token: token).categoryAlbums(3);
    }
    expect(requests, 2);
    for (final token in ['bad code']) {
      await expectLater(_api(dio, token: token).probe(),
          throwsA(isA<ApiException>()));
    }
    expect(requests, 2);
  });

  for (final status in [401, 403, 302]) {
    test('云端返回 $status 时报告授权或服务错误', () async {
      final api = _api(_fixture((_) => {'error': 'rejected'}, status: status));
      await expectLater(api.probe(), throwsA(isA<ApiException>()));
    });
  }

  test('502 播放地址缺失保留固定诊断，不被 Dio 通用网络错误覆盖', () async {
    final api = _api(_fixture((request) {
      expect(request.uri.path, '/nmts/audio/v1/play');
      return {'code': 'PLAYBACK_URL_UNAVAILABLE', 'error': 'secret upstream response'};
    }, status: 502));
    await expectLater(api.playUrl(42, 73), throwsA(isA<ApiException>().having(
      (error) => error.message, 'message', '云端未获取到可用播放地址，请稍后重试',
    )));
  });

  for (final row in [
    (401, 'ACCESS_REQUIRED', '请到「我的 → 云端授权」填写有效的个人授权码'),
    (403, 'UPSTREAM_ACCESS_DENIED', '内容平台拒绝了云端请求，请联系服务管理员检查平台登录状态或内容权限'),
    (503, 'UPSTREAM_UNAVAILABLE', '内容服务暂不可用，请稍后重试'),
    (403, 'unknown-provider-code', '云端请求被拒绝，暂时无法确认原因，请联系服务管理员'),
  ]) {
    test('只按固定诊断码 ${row.$2} 区分个人授权与平台响应', () async {
      final api = _api(_fixture((_) => {
        'code': row.$2, 'error': '未购买 secret-provider-session',
      }, status: row.$1));
      await expectLater(api.categoryAlbums(3), throwsA(isA<ApiException>().having(
        (error) => error.message, 'message', row.$3,
      )));
    });
  }

  for (final status in [404, 405, 501]) {
    test('旧云端 access 接口返回 $status 时提示升级并且不回退目录验证', () async {
      final routes = <String>[];
      final api = _api(_fixture((request) {
        routes.add(request.uri.path);
        return {'error': 'legacy endpoint'};
      }, status: status));
      await expectLater(api.probe(), throwsA(isA<ApiException>().having(
        (error) => error.message, 'message', '云端需更新授权验证接口，请联系服务管理员',
      )));
      expect(routes, ['/nmts/audio/v1/access']);
    });
  }

  for (final payload in <Object>[
    {'items': <Object>[], 'hasMore': false},
    {'access': 'metadata'},
    'legacy non-object response',
  ]) {
    test('旧云端 200 响应未确认 personal 时不得继续目录请求：$payload', () async {
      final routes = <String>[];
      final api = _api(_fixture((request) {
        routes.add(request.uri.path);
        return payload;
      }));
      await expectLater(api.probe(), throwsA(isA<ApiException>().having(
        (error) => error.message, 'message', '云端需更新授权验证接口，请联系服务管理员',
      )));
      expect(routes, ['/nmts/audio/v1/access']);
    });
  }

  test('拒绝无效分类、分页和非 HTTPS 云服务地址', () async {
    var requests = 0;
    final dio = _fixture((_) { requests++; return {}; });
    final api = _api(dio);
    await expectLater(api.categoryAlbums(0), throwsA(isA<ApiException>()));
    await expectLater(api.categoryAlbums(3, page: 0), throwsA(isA<ApiException>()));
    final insecure = XimalayaApi(
      dio: dio, baseUrl: 'http://cloud.example',
      tokenProvider: () async => 'personal-code-for-nmts-user-0001',
    );
    await expectLater(insecure.probe(), throwsA(isA<ApiException>()));
    expect(requests, 0);
  });

  test('远端清单不能通过 fallback 重新启用旧音源', () {
    const fallback = ['tingyou', 'bili', 'gw_test', 'ximalaya_fm'];
    expect(RemoteSources.ordered(fallback), ['ximalaya_fm']);
    expect(RemoteSources.ordered(fallback, discover: true), ['ximalaya_fm']);
  });
}
