import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/public_rss.dart';
import 'package:tingyou/ios_style/tingyou_api.dart' show ApiException;
import 'package:tingyou/ios_style/source_registry.dart';
import 'package:tingyou/ios_style/source_router.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const xml =
      '''<rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
 <item><title>后</title><guid>2</guid><itunes:duration>1:02:03</itunes:duration><enclosure url="https://jt.ximalaya.com/2"/></item>
 <item><title><![CDATA[前 & 一]]></title><guid>1</guid><itunes:duration>91:09</itunes:duration><enclosure url="https://jt.ximalaya.com/1?a=1&amp;b=2"/></item>
 </channel></rss>''';
  Uint8List data(String text) => Uint8List.fromList(utf8.encode(text));

  test('旧源不可搜索、发现或播放，也不会按相同书号回退到公开订阅', () async {
    final router = SourceRouter();
    const chapter = AppChapter(chapterId: 1, index: 0, title: '序');
    for (final source in ['ximalaya', 'tingyou_ximalaya']) {
      final album = AppAlbum(source: source, albumId: 83145214, title: '旧书');
      expect(SourceRegistry.searchSources, isNot(contains(source)));
      expect(SourceRegistry.discoverSources, isNot(contains(source)));
      expect(SourceRegistry.gatedSources, isNot(contains(source)));
      expect(DiscoverCatalog.categories(source), isEmpty);
      expect(
        (await router.discoverCategory(source, 'recommend')).items,
        isEmpty,
      );
      expect(await router.albumDetail(album), isNull);
      await expectLater(
        router.search(source, '旧书'),
        throwsA(isA<ApiException>()),
      );
      await expectLater(router.chapters(album), throwsA(isA<ApiException>()));
      await expectLater(
        router.playUrl(album, chapter),
        throwsA(isA<ApiException>()),
      );
    }
  });

  test('按订阅顺序解析时长、CDATA、转义、去重和地址限制', () {
    final b = RssBook({
      'source': 'xm_rss',
      'id': 1,
      'title': '示例',
      'category': 'novel',
      'reverse': true,
    });
    final t = PublicRss.parse((book: b, data: data(xml)));
    expect(t.map((r) => r.chapter.title), ['前 & 一', '后']);
    expect(t.map((r) => r.chapter.durationSec), [5469, 3723]);
    expect(t.first.url, endsWith('?a=1&b=2'));
    expect(
      PublicRss.parse((
        book: b,
        data: data(xml.replaceFirst('>2</guid>', '>1</guid>')),
      )),
      hasLength(1),
    );
    for (final bad in [
      'https://jt.ximalaya.com.invalid',
      'http://jt.ximalaya.com',
      'https://cdn.lizhi.fm',
      'https://user@jt.ximalaya.com',
    ]) {
      expect(
        () => PublicRss.parse((
          book: b,
          data: data(xml.replaceAll('https://jt.ximalaya.com', bad)),
        )),
        throwsFormatException,
      );
    }
    expect(
      () => PublicRss.parse((book: b, data: data('<!DOCTYPE rss>$xml'))),
      throwsFormatException,
    );
  });

  test('两个音源独立可见，按标题与主播搜索，章节共用请求且支持重试', () async {
    int calls = 0;
    final rss = PublicRss(
      fetch: (uri) async {
        calls++;
        if (calls == 2) throw const FormatException('失败');
        return data(
          uri.host == 'rss.lizhi.fm'
              ? xml
                    .replaceAll('jt.ximalaya.com', 'cdn.lizhi.fm')
                    .replaceAll('91:09', '125')
              : xml,
        );
      },
    );
    final router = SourceRouter(rss: rss);
    for (final source in ['xm_rss', 'lizhi_rss']) {
      // v2.8.3 单源收敛：网关源不再进清单，但适配器/分页能力保留（Fake rss 验证）。
      expect(SourceRegistry.discoverSources, isNot(contains(source)));
      expect(SourceRegistry.gatedSources, isNot(contains(source)));
      final list = await router.discoverCategory(source, 'recommend');
      expect(list.hasMore, isFalse);
      expect(list.items, hasLength(source == 'xm_rss' ? 971 : 29));
      expect(
        (await router.discoverCategory(source, 'recommend', page: 2)).items,
        isEmpty,
      );
      final a = list.items.first;
      final mixed = await router.search(source, '${a.title}　 ${a.teller}');
      expect(mixed.map((e) => e.key), contains(a.key));
      if (source == 'xm_rss') {
        expect(list.items.map((e) => e.albumId), isNot(contains(39391561)));
        expect((await rss.book(source, 39391561)).album.title, '每晚一个历史故事');
        expect(
          (await rss.browse(source, keyword: '每晚 一个 历史故事')).first.albumId,
          39391561,
        );
      }
      expect(
        (await router.search(source, a.teller!)).map((e) => e.key),
        contains(a.key),
      );
      expect(
        (await router.search(source, a.title)).map((e) => e.key),
        contains(a.key),
      );
      expect((await router.albumDetail(a))?.key, a.key);
      final both = await Future.wait([router.chapters(a), router.chapters(a)]);
      final chapter = both.first.first;
      expect(
        (await router.playUrl(a, chapter)).url,
        startsWith(
          source == 'xm_rss'
              ? 'https://jt.ximalaya.com/'
              : 'https://cdn.lizhi.fm/',
        ),
      );
      if (source == 'xm_rss') {
        expect(calls, 1);
        await expectLater(
          router.chapters(a, forceRefresh: true),
          throwsFormatException,
        );
        await router.chapters(a, forceRefresh: true);
        expect(calls, 3);
      } else {
        expect(both.first.map((c) => c.durationSec), contains(125));
      }
      await router.discoverCategory(source, 'probe');
    }
    expect(calls, 6);
    expect((await rss.book('lizhi_rss', 1710118)).reverse, isFalse);
    expect((await rss.book('lizhi_rss', 1819271)).category, 'novel');
    expect(SourceRegistry.displayName('xm_rss'), '喜马拉雅');
    expect(SourceRegistry.displayName('lizhi_rss'), '荔枝');
    await expectLater(rss.book('ximalaya', 83145214), throwsFormatException);
  });

  const fixtures = String.fromEnvironment('RSS_FIXTURES');
  if (fixtures.isNotEmpty) {
    test('完整订阅样本的章节数、序号及标识一致', () async {
      final rss = PublicRss();
      var total = 0;
      // 旧版离线 XML 样本仅包含最初 46 张专辑。
      final config = jsonDecode(
        File('../tingyou-update-proxy/sources-v1.json').readAsStringSync(),
      );
      for (final row in config['sources']) {
        final String src = row['id'];
        for (final entry in row['books'] ?? []) {
          final album = (await rss.book(src, entry['id'])).album;
          final b = await rss.book(src, album.albumId);
          final bytes = await File(
            '$fixtures/sources-feed${src[0]}${album.albumId}',
          ).readAsBytes();
          final entries = PublicRss.parse((book: b, data: bytes));
          expect(entries.length, album.chapterCount, reason: album.title);
          expect(entries.last.chapter.index, entries.length - 1);
          if (album.albumId == 1710118) {
            expect(entries.first.chapter.title, contains('五凤朝阳刀》001'));
          }
          total += entries.length;
        }
      }
      expect(total, 17466);
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
