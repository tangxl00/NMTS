import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/services/source_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/ios_style/tingyou_api.dart';
import 'package:tingyou/ios_style/tingyou_web_api.dart';

Dio route(dynamic Function(RequestOptions) handler) {
  final dio = Dio(
    BaseOptions(baseUrl: 'https://gateway.invalid/children-audio'),
  );
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, action) {
        final data = handler(request);
        if (data is DioExceptionType) {
          action.reject(DioException(requestOptions: request, type: data));
        } else {
          action.resolve(
            Response<dynamic>(
              requestOptions: request,
              data: data,
              statusCode: 200,
            ),
          );
        }
      },
    ),
  );
  return dio;
}

Map<String, dynamic> chapters(int id) => {
  'id': id,
  'available': true,
  'chapters': [
    {'id': 98294, 'index': 1, 'duration': 42, 'title': '第一回'},
  ],
};
void main() {
  testWidgets('云端榜单和目录累计超过 12 秒时仍可完成真实检测', (tester) async {
    var completed = false;
    Object? failure;
    final cloud = Dio(
      BaseOptions(baseUrl: 'https://gateway.invalid/children-audio'),
    );
    cloud.interceptors.add(
      InterceptorsWrapper(
        onRequest: (r, h) async {
          final ranking = r.uri.path.endsWith('/rank');
          await Future<void>.delayed(Duration(seconds: ranking ? 5 : 8));
          h.resolve(
            Response<dynamic>(
              requestOptions: r,
              statusCode: 200,
              data: ranking
                  ? {
                      'items': [
                        {'id': 77, 'count': 599},
                      ],
                    }
                  : chapters(77),
            ),
          );
        },
      ),
    );
    final api = TingYouApi(
      dio: route((_) => DioExceptionType.connectionError),
      backup: TingyouWebApi(dio: cloud),
    );
    final checking = api.probe().then(
      (_) {
        completed = true;
      },
      onError: (Object e) {
        failure = e;
      },
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 8));
    await checking;
    expect(failure, isNull);
    expect(completed, isTrue);
  });
  testWidgets('总时限到达后取消云端在途请求，不再继续重试', (tester) async {
    var finished = false;
    Object? failure;
    RequestOptions? request;
    final cloud = Dio(
      BaseOptions(baseUrl: 'https://gateway.invalid/children-audio'),
    );
    cloud.interceptors.add(
      InterceptorsWrapper(
        onRequest: (r, h) async {
          request = r;
          await Future<void>.delayed(const Duration(seconds: 30));
          h.resolve(
            Response<dynamic>(
              requestOptions: r,
              statusCode: 200,
              data: {'items': []},
            ),
          );
        },
      ),
    );
    final api = TingYouApi(
      dio: route((_) => DioExceptionType.connectionError),
      backup: TingyouWebApi(dio: cloud),
    );
    final checking = api.probe().then(
      (_) {
        finished = true;
      },
      onError: (Object e) {
        failure = e;
        finished = true;
      },
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 24));
    expect(finished, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await checking;
    expect(failure, isA<ApiException>());
    expect(request?.cancelToken?.isCancelled, isTrue);
    await tester.pump(const Duration(seconds: 5));
  });
  test('升级后兼容两个旧域名缓存，直接用新域请求且不向重定向转发数据', () async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(SourceConfigStore.resetForTest);
    await SourceConfigStore.apply({
      'apiBase': 'https://tingyoufm.com/listening-api/',
      'fallback': ['https://tingyou.fm/listening-api/'],
    });
    final client = TingYouApi(
      dio: route((r) {
        expect(r.uri.host, 'tingyouba.com');
        expect(r.followRedirects, isFalse);
        return chapters(77);
      }),
      backup: TingyouWebApi(dio: route((_) => fail('unexpected'))),
    );
    expect((await client.chapters(77)).single.chapterId, 98294);
  });
  test('主站失败立刻使用云端，保留原始 ID 与一基序号', () async {
    var direct = 0;
    final seen = <String>[];
    final client = TingYouApi(
      dio: route((r) {
        direct++;
        return DioExceptionType.connectionTimeout;
      }),
      backup: TingyouWebApi(
        dio: route((r) {
          seen.add(r.uri.path);
          expect(r.followRedirects, isFalse);
          if (r.uri.path.endsWith('/rank')) {
            return {
              'items': [
                {'id': 77, 'title': '示例', 'count': 1},
              ],
            };
          }
          if (r.uri.path.endsWith('/play')) {
            expect(r.data, {'album_id': '77', 'chapter_idx': '1'});
            expect(r.contentType, Headers.formUrlEncodedContentType);
            return {'play_url': 'https://media.invalid/one'};
          }
          return chapters(77);
        }),
      ),
    );
    await client.probe();
    final row = (await client.chapters(77)).single;
    expect([row.chapterId, row.index, row.durationSec], [98294, 1, 42]);
    expect(await client.playUrl(77, row.index), 'https://media.invalid/one');
    expect(direct, 1);
    expect(seen, [
      '/children-audio/v2/rank',
      '/children-audio/v2/chapters/77',
      '/children-audio/v2/chapters/77',
      '/children-audio/v2/play',
    ]);
  });
  test('主站正常时不调用云端，不把鉴权头发送到官网', () async {
    final api = TingYouApi(
      dio: route((r) {
        expect(r.headers.containsKey('X-API-Key'), isFalse);
        expect(r.headers['x-listening-timezone'], 'Asia/Shanghai');
        return chapters(77);
      }),
      backup: TingyouWebApi(dio: route((_) => fail('unexpected'))),
    );
    expect((await api.chapters(77)).single.chapterId, 98294);
  });
  test('只有榜单可用时检测失败，空目录及串书不能通过', () async {
    final api = TingYouApi(
      dio: route(
        (r) => r.uri.path.endsWith('/rank')
            ? {
                'items': [
                  {'id': 1, 'title': '甲'},
                ],
              }
            : {'id': 1, 'chapters': []},
      ),
      backup: TingyouWebApi(dio: route((_) => chapters(2))),
    );
    await expectLater(api.probe(), throwsA(isA<ApiException>()));
  });
  test('首本已下架时换一本检测，不用备用线路覆盖下架标记', () async {
    final api = TingYouApi(
      dio: route((r) {
        if (r.uri.path.endsWith('/rank')) {
          return {
            'items': [
              {'id': 1, 'count': 1},
              {'id': 2, 'count': 2},
            ],
          };
        }
        if (r.uri.path.endsWith('/1')) return {'available': false};
        return chapters(2);
      }),
      backup: TingyouWebApi(dio: route((_) => fail('unexpected'))),
    );
    await api.probe();
  });
  test('备用线路临时失效后能切回主站', () async {
    var online = false;
    final api = TingYouApi(
      dio: route((r) => online ? chapters(2) : '<html></html>'),
      backup: TingyouWebApi(
        dio: route(
          (r) => online ? DioExceptionType.connectionError : chapters(1),
        ),
      ),
    );
    expect((await api.chapters(1)).single.index, 1);
    online = true;
    expect((await api.chapters(2)).single.index, 1);
  });
}
