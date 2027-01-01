import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/source_manage_screen.dart';
import 'package:tingyou/ios_style/source_router.dart';
import 'package:tingyou/ios_style/storage.dart';

class _ProbeRouter extends Fake implements SourceRouter {
  final initialProbe = Completer<void>();
  int probes = 0;
  final categories = <String>[];

  @override
  Future<({List<AppAlbum> items, bool hasMore})> discoverCategory(
    String source,
    String categoryId, {
    int page = 1,
  }) async {
    probes++;
    categories.add(categoryId);
    await initialProbe.future;
    return (items: <AppAlbum>[], hasMore: false);
  }
}

void main() {
  testWidgets('进入时自动检测，刷新是唯一手动入口，清单下载失败仍可重测', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final router = _ProbeRouter();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<SourceRouter>.value(value: router),
          ChangeNotifierProvider<LocalStore>.value(value: LocalStore.instance),
        ],
        child: const MaterialApp(home: SourceManageScreen()),
      ),
    );
    await tester.pump();
    expect(router.probes, 1);
    expect(router.categories, ['3']);
    expect(find.text('检测'), findsNothing);
    final busy = find.widgetWithText(TextButton, '检测中…');
    expect(tester.widget<TextButton>(busy).onPressed, isNull);
    router.initialProbe.complete();
    await tester.pumpAndSettle();
    final refresh = find.widgetWithText(TextButton, '刷新');
    expect(refresh, findsOneWidget);
    // Flutter 的测试 HTTP 客户端以 400 拒绝清单下载，仍应调用同一轮检测。
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('清单同步失败，使用当前清单检测'), findsOneWidget);
    expect(router.probes, 2);
    expect(tester.widget<TextButton>(refresh).onPressed, isNotNull);
    expect(find.textContaining('右上角'), findsNothing);
  });
}
