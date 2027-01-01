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
    // v2.8.3 单源 baseline（仅 ximalaya_fm native）：gateway 行用合成 xm_rss 数据。
    final gwRow = jsonDecode(jsonEncode({
      'id': 'gw_test',
      'name': '测试书单',
      'driver': 'gateway_v1',
      'enabled': true,
      'searchOrder': 9,
      'discoverOrder': 9,
      'provider': 'xm_rss',
      'categories': {'novel': '小说'},
      'books': [
        {
          'title': '测试专辑',
          'teller': '测试主播',
          'id': 1,
          'count': 3,
          'cover': 'https://fdfs.xmcdn.com/1.jpg',
          'category': 'novel',
          'reverse': false,
        },
      ],
    }));
    rows.add(gwRow);
    expect(RemoteSources.apply(jsonEncode(config)), isTrue);
    expect(SourceRegistry.visibleDiscoverSources, isNot(contains('gw_test')));
    expect(SourceRegistry.effectiveSearch, ['ximalaya_fm']);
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
    final album = (await router.search('gw_test', gwRow['books'][0]['title'])).first;
    final chapter = (await router.chapters(album)).single;
    expect((await router.playUrl(album, chapter)).url, 'https://jt.ximalaya.com/1');
    config['revision'] = 3;
    final before = jsonEncode(config);
    expect(RemoteSources.apply(before.replaceAll('fdfs.xmcdn.com','invalid.example')), isFalse);
    expect(RemoteSources.revision.value, 2);
    gwRow['enabled'] = false;
    expect(RemoteSources.apply(jsonEncode(config)), isTrue);
    expect(SourceRegistry.effectiveSearch, isNot(contains('gw_test')));
    await expectLater(router.playUrl(album, chapter), throwsA(isA<SourceUnavailable>()));
    expect(RemoteSources.apply(raw), isFalse);
    config['revision'] = 4;
    gwRow['enabled'] = true;
    expect(RemoteSources.apply(jsonEncode(config)), isTrue);
    expect((await router.chapters(album)).single.chapterId, 44);
  });
}
