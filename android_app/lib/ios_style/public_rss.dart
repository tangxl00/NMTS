import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
    : _fetch = fetch ?? _download;
  final Future<Uint8List> Function(Uri) _fetch;
  late final Future<List<RssBook>> _catalog = rootBundle
      .loadString('assets/rss_catalog.json')
      .then((s) => (jsonDecode(s) as List).map((r) => RssBook(r)).toList());
  final _cache = <String, ({DateTime time, List<RssTrack> tracks})>{};
  final _pending = <String, Future<List<RssTrack>>>{};

  Future<RssBook> book(String source, int id) async =>
      (await _catalog).firstWhere(
        (r) => r.album.source == source && r.album.albumId == id,
        orElse: () => throw const FormatException('订阅未收录'),
      );

  Future<List<AppAlbum>> browse(
    String source, {
    String category = 'recommend',
    String keyword = '',
  }) async {
    final books = (await _catalog).where((b) => b.album.source == source);
    if (category == 'probe') {
      final sample = books.reduce(
        (a, b) => a.album.chapterCount! < b.album.chapterCount! ? a : b,
      );
      await tracks(sample.album, refresh: true);
      return [sample.album];
    }
    final q = keyword.trim().toLowerCase();
    return books
        .where((b) => category == 'recommend' || b.category == category)
        .map((b) => b.album)
        .where(
          (a) =>
              a.title.toLowerCase().contains(q) ||
              (a.teller ?? '').toLowerCase().contains(q),
        )
        .toList();
  }

  Future<List<RssTrack>> tracks(AppAlbum album, {bool refresh = false}) async {
    final b = await book(album.source, album.albumId);
    final key = album.key;
    final active = _pending[key];
    if (active != null) return active;
    final hit = _cache[key];
    if (!refresh &&
        hit != null &&
        DateTime.now().difference(hit.time) < const Duration(minutes: 15)) {
      return hit.tracks;
    }
    final future = _fetch(
      b.feed,
    ).then((data) => compute(parse, (book: b, data: data)));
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

  Future<String> playUrl(AppAlbum album, AppChapter chapter) async {
    final items = await tracks(album);
    return items
        .firstWhere(
          (t) => t.chapter.chapterId == chapter.chapterId,
          orElse: () => throw const FormatException('请刷新章节列表'),
        )
        .url;
  }

  static Future<Uint8List> _download(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    Future<Uint8List> read() async {
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      final response = await req.close();
      if (response.statusCode != 200) {
        throw HttpException('订阅请求失败 ${response.statusCode}');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > 8 * 1024 * 1024) {
          throw const FormatException('订阅过大');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    }

    try {
      return await read().timeout(const Duration(seconds: 9));
    } finally {
      client.close(force: true);
    }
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
