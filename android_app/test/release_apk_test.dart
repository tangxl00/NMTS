import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/core/app_meta.dart';
import 'package:tingyou/services/app_update.dart';
import 'package:tingyou/services/release_apk.dart';

const _tag = 'v2.7.5';
const _url = '${AppMeta.repoUrl}/releases/download/$_tag/${ReleaseApk.name}';
const _sha = '1945c07d48163064a0f28f000efbd3227c4f287386e9306669ce1ad3bea4d454';
const _size = 28659105;

Map _release({Map<String, Object?> asset = const {}, Map<String, Object?> fields = const {}}) => {
  'tag_name': _tag,
  'draft': false,
  'prerelease': false,
  'assets': [
    {'name': 'preview.apk', 'browser_download_url': 'https://example.org/preview.apk'},
    {
      'name': ReleaseApk.name,
      'state': 'uploaded',
      'size': _size,
      'browser_download_url': _url,
      'digest': 'sha256:$_sha',
      ...asset,
    },
  ],
  ...fields,
};

void main() {
  test('普通版本查询与安装包线路独立，备用镜像只下载文件', () {
    const api = 'https://api.github.com/repos/tangxl00/tingshu/releases/latest';
    expect(AppUpdate.apiUrls, [api, 'https://gh-proxy.com/$api']);
    expect(DownloadMirrors.candidates(_url), [
      'https://gh-proxy.com/$_url',
      'https://ghproxy.net/$_url',
      _url,
      'https://gh-proxy.org/$_url',
    ]);
  });
  test('只选择本仓库的正式 APK，镜像 API 的摘要不参与续传', () {
    final official = ReleaseApk.parse(_release(), trusted: true)!;
    expect(official.url, _url);
    expect(official.size, _size);
    expect(official.sha256, _sha);
    expect(ReleaseApk.parse(_release(), trusted: false)!.sha256, isNull);
    for (final invalid in [null, 'md5:$_sha', 'sha256:abc', 'sha256:${_sha}0']) {
      expect(ReleaseApk.parse(_release(asset: {'digest': invalid}), trusted: true)!.sha256, isNull);
    }
    for (final data in [
      _release(asset: {'browser_download_url': 'https://example.org/$_url'}),
      _release(asset: {'state': 'starter'}),
      _release(asset: {'size': 0}),
      _release(fields: {'prerelease': true}),
      _release(fields: {'tag_name': 'v2.7.4'}),
      _release(fields: {'draft': true}),
    ]) {
      expect(ReleaseApk.parse(data, trusted: true), isNull);
    }
  });

  test('同版优先使用有可信摘要的发布记录，旧版不能覆盖新版', () {
    const legacy = UpdateResult(configured: true, latestVersion: '2.7.5', apkUrl: _url, apkSize: _size);
    const full = UpdateResult(configured: true, latestVersion: '2.7.5',
        apkUrl: _url, apkSize: _size, apkSha256: _sha);
    const later = UpdateResult(configured: true, latestVersion: '2.7.10');
    expect(AppUpdate.preferred(legacy, full), same(full));
    expect(AppUpdate.preferred(full, legacy), same(full));
    expect(AppUpdate.preferred(later, full), same(later));
  });

  test('缺少摘要才按原标签查询，不能替换成其他版本、大小或来源', () async {
    final queries = <String>[];
    Future<Map> fetch(String tag) async {
      queries.add(tag);
      return _release();
    }
    expect(await ReleaseApk.resolveSha256(_url, _size, _sha, fetch: fetch), _sha);
    expect(await ReleaseApk.resolveSha256('https://ghproxy.net/$_url', _size, null, fetch: fetch), isNull);
    expect(queries, isEmpty);
    expect(await ReleaseApk.resolveSha256(_url, _size, null, fetch: fetch), _sha);
    expect(queries, [_tag]);
    expect(await ReleaseApk.resolveSha256(_url, _size - 1, null, fetch: fetch), isNull);
    expect(await ReleaseApk.resolveSha256(_url, _size, null,
        fetch: (_) async => _release(fields: {'tag_name': 'v2.8.0'})), isNull);
    expect(await ReleaseApk.resolveSha256(_url, _size, null,
        fetch: (_) async => throw StateError('offline')), isNull);
  });
}
