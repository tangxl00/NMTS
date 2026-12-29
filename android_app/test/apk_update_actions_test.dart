import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/core/app_meta.dart';
import 'package:tingyou/ios_style/mine_screen.dart';
import 'package:tingyou/ios_style/required_update_screen.dart';
import 'package:tingyou/ios_style/update_layout.dart';
import 'package:tingyou/services/app_update.dart';
import 'package:tingyou/services/required_update.dart';

const _version = '99.0.0';
const _name = 'tingyou-android-release.apk';
const _url = '${AppMeta.repoUrl}/releases/download/v$_version/$_name';
const _hash = '1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef';
const _apk = MethodChannel('tingyou/apk_installer');
const _file = {'path': '/updates/test.apk', 'size': 23456};

Widget _page(bool mandatory, UpdatePolicyController policy) {
  if (mandatory) {
    final update = RequiredUpdate.evaluate(const ReleaseResponse({
      'tag_name': 'v$_version',
      'published_at': '2026-12-23T12:00:00Z',
      'html_url': '${AppMeta.repoUrl}/releases/tag/v$_version',
      'assets': [
        {'name': _name, 'browser_download_url': _url, 'size': 23456, 'digest': 'sha256:$_hash'},
      ],
    }, cache: 'MISS', date: 'Sat, 26 Dec 2026 12:00:00 GMT'))!.update;
    policy.requiredUpdate.value = update;
    return RequiredUpdateScreen(update: update, policy: policy);
  }
  return UpdatePage(
    child: OptionalUpdatePanel(
      info: const UpdateResult(
        configured: true,
        latestVersion: _version,
        apkUrl: _url,
        apkSize: 23456,
        apkSha256: _hash,
      ),
      onDismiss: () {},
    ),
  );
}

void main() {
  for (final mandatory in [false, true]) {
    final kind = mandatory ? '强制更新' : '普通更新';
    testWidgets('$kind 默认测速，手选线路只发一个地址，验包失败不安装', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final policy = UpdatePolicyController(
        fetch: (_) => throw StateError('unexpected refresh'),
        supportsRelease: () async => true,
      );
      final requests = <Map>[];
      final installs = <Map>[];
      final pending = Completer<Map<String, Object>>();
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
        return null;
      });
      messenger.setMockMethodCallHandler(_apk, (call) async {
        switch (call.method) {
          case 'canInstallUnknownApps':
            return true;
          case 'download':
            requests.add(call.arguments as Map);
            if (requests.length == 1) return pending.future;
            if (requests.length == 2) return {..._file, 'size': 3};
            return _file;
          case 'install':
            installs.add(call.arguments as Map);
            return {'installed': true};
        }
        throw StateError(call.method);
      });

      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(MaterialApp(home: _page(mandatory, policy)));
      final choices = DownloadMirrors.candidates(_url);
      await tap('立即更新');
      expect(find.textContaining('正在测速'), findsOneWidget);
      expect(requests.single['urls'], choices);
      expect(requests.single['expectedSize'], 23456);
      expect(requests.single['expectedVersion'], _version);
      expect(requests.single['sha256'], _hash);
      pending.complete(_file);
      await tester.pumpAndSettle();
      expect(installs.single['expectedVersion'], _version);

      await tap('加速 2');
      await tap('备用下载');
      expect(find.text('GitHub 备用直链'), findsOneWidget);
      await tap('复制下载链接');
      expect(copied, choices[1]);
      await tap('立即更新');
      expect(requests.last['url'], choices[1]);
      expect(requests.last['urls'], [choices[1]]);
      expect(find.textContaining('校验失败'), findsOneWidget);
      expect(installs, hasLength(1));

      await tap('GitHub');
      await tap('立即更新');
      expect(requests.last['urls'], [_url]);
      await tap('加速 1');
      await tap('立即更新');
      expect(requests.last['urls'], [choices.first]);
      await tap('备用 gh-proxy.org');
      await tap('立即更新');
      expect(requests.last['urls'], ['https://gh-proxy.org/$_url']);
      await tap('自动测速');
      await tap('立即更新');
      expect(requests.last['urls'], choices);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
