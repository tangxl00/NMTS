import 'remote_sources.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

import 'models.dart';
import 'source_registry.dart';

class RssBook {
  RssBook(Map<String, dynamic> r)
    : album = AppAlbum(
        source: r['source'],
        albumId: r['id'],
        title: r['title'],
        teller: r['teller'],
        coverUrl: r['cover'],
        chapterCount: r['count'],
      ),
      category = r['category'],
      reverse = r['reverse'];

  final AppAlbum album;
  final String category;
  final bool reverse;
  late final String titleKey = compact(album.title);
  late final String tellerKey = compact(album.teller ?? '');
  static final spaces = RegExp(r'\s+');
  static String compact(String text) =>
      text.toLowerCase().replaceAll(spaces, '');

  // 旧书架仍可打开有断集的专辑，浏览列表不再主动推荐。
  bool get incomplete =>
      album.source == SourceRegistry.xmRss && album.albumId == 39391561;

  Uri get feed => switch (album.source) {
    SourceRegistry.xmRss => Uri.https(
      'www.ximalaya.com',
      '/album/${album.albumId}.xml',
    ),
    SourceRegistry.lizhiRss => Uri.https(
      'rss.lizhi.fm',
      '/rss/${album.albumId}.xml',
    ),
    _ => throw const FormatException('未知订阅'),
  };
}

typedef RssTrack = ({AppChapter chapter, String url});

class PublicRss {
  PublicRss({Future<Uint8List> Function(Uri)? fetch})
    : _fetch = fetch ?? RemoteSources.download;
  final Future<Uint8List> Function(Uri) _fetch;
  late final Future<List<RssBook>> _catalog = rootBundle
      .loadString('assets/rss_catalog.json')
      .then((s) => (jsonDecode(s) as List).map((r) => RssBook(r)).toList());
  final _cache = <String, ({DateTime time, List<RssTrack> tracks})>{};
  final _pending = <String, Future<List<RssTrack>>>{};

  int _revision = -1;
  final _remoteBooks = <String, List<RssBook>>{};

  Future<List<RssBook>> _books(String source) async {
    RemoteSources.check(source);
    if (RemoteSources.revision.value == 0) return _catalog;
    final list = RemoteSources.row(source)?['books'] as List?;
    if (list == null) throw SourceUnavailable();
    final revision = RemoteSources.revision.value;
    if (_revision != revision) {
      _revision = revision;
      _remoteBooks.clear();
    }
    return _remoteBooks[source] ??= list
        .map((b) => RssBook({...b as Map<String, dynamic>, 'source': source}))
        .toList();
  }

  Future<RssBook> book(String source, int id) async =>
      (await _books(source)).firstWhere(
        (r) => r.album.source == source && r.album.albumId == id,
        orElse: () => throw const FormatException('订阅未收录'),
      );

  Future<List<AppAlbum>> browse(
    String source, {
    String category = 'recommend',
    String keyword = '',
  }) async {
    final books = (await _books(source)).where((b) => b.album.source == source);
    if (category == 'probe') {
      final sample = books.reduce(
        (a, b) => a.album.chapterCount! < b.album.chapterCount! ? a : b,
      );
      await tracks(sample.album, refresh: true);
      return [sample.album];
    }
    final words = keyword
        .toLowerCase()
        .split(RssBook.spaces)
        .where((w) => w.isNotEmpty)
        .toList();
    final query = words.join();
    final exact = <AppAlbum>[];
    final matches = <AppAlbum>[];
    for (final b in books) {
      if (category != 'recommend' && b.category != category) continue;
      if (query.isEmpty) {
        if (!b.incomplete) matches.add(b.album);
      } else if (b.titleKey == query || b.tellerKey == query) {
        exact.add(b.album);
      } else if (words.every(
        (word) => b.titleKey.contains(word) || b.tellerKey.contains(word),
      )) {
        matches.add(b.album);
      }
    }
    return [...exact, ...matches];
  }

  Future<List<RssTrack>> tracks(AppAlbum album, {bool refresh = false}) async {
    final b = await book(album.source, album.albumId);
    final key = '${RemoteSources.revision.value}|${album.key}';
    final active = _pending[key];
    if (active != null) return active;
    final hit = _cache[key];
    if (!refresh &&
        hit != null &&
        DateTime.now().difference(hit.time) < const Duration(minutes: 15)) {
      return hit.tracks;
    }
    final future = _resolve(b);
    _pending[key] = future;
    try {
      final result = await future;
      _cache.remove(key);
      if (_cache.length >= 6) _cache.remove(_cache.keys.first);
      _cache[key] = (time: DateTime.now(), tracks: result);
      return result;
    } finally {
      _pending.remove(key);
    }
  }

  Future<List<RssTrack>> _resolve(RssBook b) async {
    final source = b.album.source;
    final provider = RemoteSources.row(source)?['provider'];
    if (provider != null) {
      try {
        final uri = Uri.https(RemoteSources.host, '/v1/content', {
          'source': source,
          'op': 'tracks',
          'albumId': b.album.albumId.toString(),
          'revision': RemoteSources.revision.value.toString(),
        });
        final data = await _fetch(uri);
        return await compute(parseTracks, (
          data: data,
          provider: provider as String,
        ));
      } catch (e) {
        if (source != provider ||
            (e is! SocketException &&
                e is! HttpException &&
                e is! TimeoutException)) {
          rethrow;
        }
      }
    }
    final data = await _fetch(b.feed);
    return compute(parse, (book: b, data: data));
  }

  static List<RssTrack> parseTracks(({Uint8List data, String provider}) input) {
    final tracks = jsonDecode(utf8.decode(input.data))['tracks'] as List;
    final host = input.provider == 'xm_rss'
        ? 'jt.ximalaya.com'
        : 'cdn.lizhi.fm';
    if (tracks.isEmpty || tracks.length > 12000) {
      throw const FormatException('无效章节');
    }
    final result = <RssTrack>[];
    final ids = <int>{};
    for (final row in tracks) {
      if (!RemoteSources.valid(row['url'], host) ||
          !ids.add(row['chapterId']) ||
          row['chapterId'] < 0 ||
          (row['title'] as String).isEmpty) {
        throw const FormatException('无效章节');
      }
      result.add((
        url: row['url'] as String,
        chapter: AppChapter(
          chapterId: row['chapterId'],
          index: result.length,
          title: row['title'],
          durationSec: row['durationSec'],
        ),
      ));
    }
    return result;
  }

  Future<String> playUrl(AppAlbum album, AppChapter chapter) async {
    final items = await tracks(album);
    return items
        .firstWhere(
          (t) => t.chapter.chapterId == chapter.chapterId,
          orElse: () => throw const FormatException('请刷新章节列表'),
        )
        .url;
  }

  // 与 iOS 一致，按 GUID 生成稳定标识，新增节目或刷新后不依赖列表下标。
  static int _id(String guid) =>
      utf8.encode(guid).fold<int>(0, (h, c) => (h * 31 + c) & 0x1fffffffffffff);

  static int? _seconds(String value) {
    final parts = value.split(':');
    if (parts.length > 3) return null;
    var seconds = 0;
    for (final part in parts) {
      final n = int.tryParse(part);
      if (n == null || n < 0 || n > 9999999) return null;
      seconds = seconds * 60 + n;
    }
    return seconds > 0 ? seconds : null;
  }

  static List<RssTrack> parse(({RssBook book, Uint8List data}) input) {
    final xml = utf8.decode(input.data);
    if (xml.contains('<!DOCTYPE')) throw const FormatException('不支持的订阅');
    final root = XmlDocument.parse(xml).rootElement;
    final entries = root.getElement('channel')?.findElements('item').toList();
    if (root.name.local != 'rss' || entries == null) {
      throw const FormatException('订阅格式错误');
    }
    final host = input.book.album.source == SourceRegistry.xmRss
        ? 'jt.ximalaya.com'
        : 'cdn.lizhi.fm';
    final seen = <int>{};
    final result = <RssTrack>[];
    for (final entry in input.book.reverse ? entries.reversed : entries) {
      String field(String name) =>
          entry.getElement(name)?.innerText.trim() ?? '';
      final url =
          entry.getElement('enclosure')?.getAttribute('url')?.trim() ?? '';
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != host ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          uri.path.isEmpty) {
        continue;
      }
      final guid = field('guid');
      final id = _id(guid.isEmpty ? uri.path : guid);
      if (!seen.add(id)) continue;
      final title = field('title');
      result.add((
        url: url,
        chapter: AppChapter(
          chapterId: id,
          index: result.length,
          title: title.isEmpty ? '第${result.length + 1}集' : title,
          durationSec: _seconds(field('itunes:duration')),
        ),
      ));
    }
    if (result.isEmpty) throw const FormatException('订阅中没有可播放的章节');
    return result;
  }
}
