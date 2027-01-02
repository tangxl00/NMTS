import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/library_sync.dart';
import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LocalStore.instance;
  const local = AppAlbum(albumId: 1, title: '本机书架', source: 'bili');
  const remote = AppAlbum(albumId: 2, title: '备份书架', source: 'bili');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await store.load();
  });

  Future<Map<String, dynamic>> makeBackup() async {
    await store.addFavorite(remote);
    final backup = jsonDecode(LibraryBackup.export(store)) as Map<String, dynamic>;
    await store.removeFavorite(remote.key);
    await store.addFavorite(local);
    return backup;
  }

  test('NMTS 两端共享专用备份身份和独立 WebDAV 文件，不复用旧应用备份', () async {
    final backup = await makeBackup();
    expect(backup['application'], 'com.tangxl00.nmts');
    expect(backup['version'], 1);
    expect(davFile('https://example.org/books/').path, '/books/nmts-v1.json');
    await LibraryBackup.merge(store, jsonEncode(backup));
    expect(store.favorites.map((book) => book.key), containsAll([local.key, remote.key]));
  });

  test('WebDAV 恢复拒绝未标记和其他应用备份，保持当前书架不变', () async {
    final backup = await makeBackup();
    for (final application in [null, 'com.tangxl00.tingyou.ios']) {
      final other = {...backup};
      if (application == null) {
        other.remove('application');
      } else {
        other['application'] = application;
      }
      await expectLater(
        LibraryBackup.merge(store, jsonEncode(other)),
        throwsFormatException,
      );
      await store.load();
      expect(store.favorites.single.key, local.key);
    }
  });

  test('仅明确允许时合并未标记旧备份，不将旧版兼容扩大到其他应用标记', () async {
    final backup = await makeBackup();
    final legacy = {...backup}..remove('application');
    final legacyJson = jsonEncode(legacy);
    expect(LibraryBackup.isUnmarked(legacyJson), isTrue);
    await LibraryBackup.merge(store, legacyJson, allowLegacy: true);
    expect(store.favorites.map((book) => book.key), containsAll([local.key, remote.key]));
    final snapshot = LibraryBackup.export(store);
    final foreign = {...backup, 'application': 'com.tangxl00.tingyou.ios'};
    expect(LibraryBackup.isUnmarked(jsonEncode(foreign)), isFalse);
    await expectLater(
      LibraryBackup.merge(store, jsonEncode(foreign), allowLegacy: true),
      throwsFormatException,
    );
    expect(LibraryBackup.export(store), snapshot);
  });
}
