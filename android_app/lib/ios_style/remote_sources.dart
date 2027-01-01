import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/nmts_cloud.dart';

class SourceUnavailable implements Exception {
  @override
  String toString() => '音源或专辑已下架';
}

class RemoteSources {
  static const host = '1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com';
  static const _key = 'nmtsSourceCatalogV1';
  static const _native = {
    'tingyou',
    'bili',
    'ytysxs',
    'children',
    'qingting',
    'ximalaya_fm'
  };
  static const _providers = {'xm_rss', 'lizhi_rss'};
  static final revision = ValueNotifier<int>(0);
  static Map<String, Map<String, dynamic>> _rows = {};
  static Map<String, dynamic>? row(String id) => _rows[id];

  static void check(String id) {
    if (revision.value == 0) return;
    final r = row(id);
    // 旧版清单未收录的新源先放行，联网刷新到新清单后按其 enabled 管控。
    if (r == null && id == 'ximalaya_fm') return;
    if ((_native.contains(id) ||
            _providers.contains(id) ||
            id.startsWith('gw_')) &&
        r?['enabled'] != true) {
      throw SourceUnavailable();
    }
  }

  static List<String> ordered(List<String> fallback, {bool discover = false}) {
    // 清单只调整本版本启用的音源，旧源和动态行不可重新进入自动发现或搜索。
    fallback = fallback.where((id) => id == 'ximalaya_fm').toList();
    if (revision.value == 0) return fallback;
    final order = discover ? 'discoverOrder' : 'searchOrder';
    final ids = _rows.keys
        .where((id) => fallback.contains(id) && _rows[id]!['enabled'] == true)
        .toList();
    ids.sort((a, b) {
      final diff = (_rows[a]![order] as int).compareTo(_rows[b]![order] as int);
      return diff == 0 ? a.compareTo(b) : diff;
    });
    // 旧版远端清单尚未收录 ximalaya_fm：按本机清单补到末尾，避免升级后被旧清单隐藏。
    if (!_rows.containsKey('ximalaya_fm') &&
        fallback.contains('ximalaya_fm') &&
        !ids.contains('ximalaya_fm')) {
      ids.add('ximalaya_fm');
    }
    return ids;
  }

  static bool valid(String raw, String host) {
    final uri = Uri.tryParse(raw);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == host &&
        uri.userInfo.isEmpty &&
        uri.port == 443 &&
        uri.path.length > 1;
  }

  static bool apply(String text) {
    try {
      if (utf8.encode(text).length > 320000) return false;
      final config = jsonDecode(text);
      final next = config['revision'] as int;
      final sources = config['sources'] as List;
      if (config['schema'] != 1 ||
          next <= 0 ||
          next < revision.value ||
          sources.length > 32) {
        return false;
      }
      final rows = <String, Map<String, dynamic>>{};
      for (final s in sources) {
        final id = s['id'] as String;
        final name = s['name'] as String;
        if (rows.containsKey(id) ||
            name.trim().isEmpty ||
            name.length > 20 ||
            s['enabled'] is! bool ||
            [
              s['discoverOrder'],
              s['searchOrder'],
            ].any((n) => n is! int || n < 0 || n > 999)) {
          return false;
        }
        rows[id] = s;
        if (s['driver'] == 'native') {
          if (!_native.contains(id) ||
              s['books'] != null ||
              s['provider'] != null ||
              s['categories'] != null) {
            return false;
          }
          continue;
        }
        final provider = s['provider'];
        final cats = s['categories'] as Map;
        final books = s['books'] as List;
        if (s['driver'] != 'gateway_v1' ||
            !_providers.contains(provider) ||
            (id != provider && !RegExp(r'^gw_[a-z0-9_]{1,28}$').hasMatch(id)) ||
            cats.isEmpty ||
            cats.length > 20 ||
            cats.keys.any((k) => ['probe', 'recommend'].contains(k)) ||
            cats.values.any((v) => v is! String || v.isEmpty) ||
            books.isEmpty) {
          return false;
        }
        final ids = <int>{};
        for (final b in books) {
          if ((b['id'] as int) <= 0 ||
              !ids.add(b['id']) ||
              (b['count'] as int) <= 0 ||
              !cats.containsKey(b['category']) ||
              b['reverse'] is! bool ||
              b['teller'] is! String ||
              (b['title'] as String).isEmpty ||
              !valid(
                b['cover'],
                provider == 'xm_rss' ? 'fdfs.xmcdn.com' : 'cdn.lizhi.fm',
              )) {
            return false;
          }
        }
      }
      if (!rows.values.any((r) => r['enabled'] == true)) return false;
      if (revision.value == next) return true;
      _rows = rows;
      revision.value = next;
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      apply(prefs.getString(_key) ?? '');
    } catch (_) {}
  }

  static Future<bool> refresh() async {
    try {
      final endpoint = NmtsCloud.endpoint('v1/sources');
      if (endpoint == null) return false;
      final prefs = await SharedPreferences.getInstance();
      final text = utf8.decode(await download(Uri.parse(endpoint)));
      final previous = revision.value;
      if (!apply(text)) return false;
      return revision.value == previous || await prefs.setString(_key, text);
    } catch (_) {
      return false;
    }
  }

  static Future<Uint8List> download(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    Future<Uint8List> read() async {
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      final response = await req.close();
      if (response.statusCode >= 500) throw const HttpException('服务暂不可用');
      if (response.statusCode != 200) throw SourceUnavailable();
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
}
