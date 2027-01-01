import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/discover_screen.dart';
import 'package:tingyou/ios_style/source_router.dart';
import 'package:tingyou/ios_style/storage.dart';
import 'package:tingyou/ios_style/widgets.dart';
import 'support/discovery_fixture.dart';

void main() {
  testWidgets('五个横向菜单、三级下拉筛选与书籍宫格切换一致', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final store = LocalStore.instance;
    await store.load();
    final router = DiscoveryFixtureRouter();
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider.value(value: store),
      Provider<SourceRouter>.value(value: router),
    ], child: const MaterialApp(home: Scaffold(body: DiscoverScreen()))));
    await tester.pumpAndSettle();
    final tabs = [for (final id in [3, 12, 6, 9, 15]) find.byKey(Key('ximalaya_category_$id'))];
    for (final tab in tabs) { expect(tab, findsOneWidget); }
    for (var n = 1; n < tabs.length; n++) {
      expect(tester.getCenter(tabs[n]).dy, tester.getCenter(tabs[0]).dy);
      expect(tester.getCenter(tabs[n]).dx, greaterThan(tester.getCenter(tabs[n - 1]).dx));
    }
    expect(router.calls.last, '3');
    expect(find.byType(BookGrid), findsOneWidget);
    final first = find.byKey(const Key('discover_album_row_0'));
    final second = find.byKey(const Key('discover_album_row_1'));
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(second).dx));
    final menu = find.byKey(const Key('discover_subcategory_menu'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('文学').last);
    await tester.pumpAndSettle();
    expect(router.calls.last, '3|文学');
    expect(find.text('文学 · 1'), findsOneWidget);
    await tester.tap(tabs[3]);
    await tester.pumpAndSettle();
    expect(router.calls.last, '9');
    expect(tester.widget<DropdownButton<String>>(menu).value, '');
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('正史'), findsOneWidget);
    expect(find.text('文学'), findsNothing);
    await tester.tap(find.text('正史').last);
    await tester.pumpAndSettle();
    expect(router.calls.last, '9|正史');
    expect(find.text('正史 · 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('窄屏大字号可横滑五个菜单，下拉筛选和两列书籍不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final store = LocalStore.instance;
    await store.load();
    final router = DiscoveryFixtureRouter();
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider.value(value: store),
      Provider<SourceRouter>.value(value: router),
    ], child: MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: child!,
      ),
      home: const Scaffold(body: DiscoverScreen()),
    )));
    await tester.pumpAndSettle();
    final broadcast = find.byKey(const Key('ximalaya_category_15'));
    await tester.ensureVisible(broadcast);
    await tester.pumpAndSettle();
    await tester.tap(broadcast);
    await tester.pumpAndSettle();
    expect(router.calls.last, '15');
    final children = find.byKey(const Key('ximalaya_category_6'));
    await tester.ensureVisible(children);
    await tester.pumpAndSettle();
    await tester.tap(children);
    await tester.pumpAndSettle();
    final menu = find.byKey(const Key('discover_subcategory_menu'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('科普百科').last);
    await tester.pumpAndSettle();
    expect(router.calls.last, '6|科普百科');
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect((grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount, 2);
    expect(tester.getTopLeft(menu).dx, greaterThanOrEqualTo(0));
    expect(tester.getTopRight(menu).dx, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
