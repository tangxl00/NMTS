import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/ios_style/tingyou_api.dart';

class DirectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HttpOverrides.global = DirectNetwork();
  });
  tearDown(() {
    HttpOverrides.global = null;
  });

  test('normal routing: probe and chapter directory without proxy', () async {
    final api = TingYouApi();
    await api.probe();
    final rows = await api.chapters(1774038097, fresh: true);
    expect(rows.length, greaterThanOrEqualTo(485));
    // ignore: avoid_print
    print('VERIFIED normal probe=true album=1774038097 chapters=${rows.length}');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('forced fallback: probe, directories, search and playback URLs', () async {
    final broken = Dio();
    var directCalls = 0;
    broken.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      directCalls++;
      handler.reject(DioException(
        requestOptions: request,
        type: DioExceptionType.connectionError,
      ));
    }));
    final api = TingYouApi(dio: broken);
    await api.probe();
    expect(directCalls, greaterThan(0));
    const expected = {1774038097: 485, 6602402979: 733, 9633955826: 55};
    for (final entry in expected.entries) {
      final rows = await api.chapters(entry.key, fresh: true);
      expect(rows.length, greaterThanOrEqualTo(entry.value));
      for (final row in [rows.first, rows[rows.length ~/ 2], rows.last]) {
        final uri = Uri.parse(await api.playUrl(entry.key, row.index));
        expect(uri.scheme, 'https');
        expect(uri.host, isNotEmpty);
      }
      // ignore: avoid_print
      print('VERIFIED fallback album=${entry.key} chapters=${rows.length} playback_urls=3');
    }
    final search = await api.search(keyword: '乱世枭雄');
    expect(search.items, isNotEmpty);
    // ignore: avoid_print
    print('VERIFIED fallback search=${search.items.length} direct_failures=$directCalls');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
