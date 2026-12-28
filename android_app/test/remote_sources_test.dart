import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/ios_style/public_rss.dart';
import 'package:tingyou/ios_style/remote_sources.dart';
import 'package:tingyou/ios_style/source_registry.dart';
import 'package:tingyou/ios_style/source_router.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('动态新增、统一章节、校验、下架与回滚', () async {
    final raw = File('../tingyou-update-proxy/sources-v1.json').readAsStringSync();
    final config = jsonDecode(raw);
    final rows = config['sources'] as List;
    final row = jsonDecode(jsonEncode(rows[5]));
    row['id'] = 'gw_test';
    row['name'] = '测试书单';
    rows.add(row);
    expect(RemoteSources.apply(jsonEncode(config)), isTrue);
    expect(SourceRegistry.visibleDiscoverSources, contains('gw_test'));
    expect(SourceRegistry.displayName('gw_test'), '测试书单');
    expect(DiscoverCatalog.categories('gw_test').first.id, 'recommend');
    final router = SourceRouter(rss: PublicRss(fetch: (uri) async {
      expect(uri.host, RemoteSources.host);
      expect(uri.queryParameters['source'], 'gw_test');
      expect(uri.queryParameters['op'], 'tracks');
      return Uint8List.fromList(utf8.encode(jsonEncode({
        'tracks': [{'chapterId': 44, 'title':'第一章','url':'https://jt.ximalaya.com/1'}]
      })));
    }));
    final album = (await router.search('gw_test', row['books'][0]['title'])).first;
    final chapter = (await router.chapters(album)).single;
    expect((await router.playUrl(album, chapter)).url, 'https://jt.ximalaya.com/1');
    config['revision'] = 2;
    final before = jsonEncode(config);
    expect(RemoteSources.apply(before.replaceAll('fdfs.xmcdn.com','invalid.example')), isFalse);
    expect(RemoteSources.revision.value, 1);
    row['enabled'] = false;
    expect(RemoteSources.apply(jsonEncode(config)), isTrue);
    expect(SourceRegistry.effectiveSearch, isNot(contains('gw_test')));
    await expectLater(router.playUrl(album, chapter), throwsA(isA<SourceUnavailable>()));
    expect(RemoteSources.apply(raw), isFalse);
    config['revision'] = 3;
    row['enabled'] = true;
    expect(RemoteSources.apply(jsonEncode(config)), isTrue);
    expect((await router.chapters(album)).single.chapterId, 44);
  });
}
