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

Dio _fixture(
  Object? Function(RequestOptions request) respond, {
  int status = 200,
}) {
  final dio = Dio();
  dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
    handler.resolve(Response<dynamic>(
      requestOptions: request,
      statusCode: status,
      data: respond(request),
    ));
  }));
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

  test('路由保留二级分类，音源检测始终探测数字分类 3', () async {
    final queries = <Map<String, dynamic>>[];
    final api = _api(_fixture((request) {
      queries.add(Map<String, dynamic>.from(request.queryParameters));
      return {'items': <Object>[], 'hasMore': false};
    }));
    await SourceRouter(ximalaya: api)
        .discoverCategory(SourceRegistry.ximalayaFm, '3|文学', page: 2);
    await api.probe();
    expect(queries, [
      {'category': 3, 'subcategory': '文学', 'page': 2},
      {'category': 3, 'page': 1},
    ]);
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
      await _api(dio, token: token).probe();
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
