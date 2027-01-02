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
  testWidgets('点击父分类直接展开其子分类，选中后加载对应书籍宫格', (tester) async {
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
    String label(int id) => tester.widget<Text>(find.byKey(Key('ximalaya_selection_$id'))).data!;
    Finder checkIn(String option) => find.descendant(
      of: find.byKey(Key(option)), matching: find.byIcon(Icons.check),
    );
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
    expect(find.byKey(const Key('discover_subcategory_menu')), findsNothing);
    expect(find.text('三级分类'), findsNothing);
    expect(label(3), '有声书');
    final beforeMenu = router.calls.length;
    await tester.tap(tabs[0]);
    await tester.pumpAndSettle();
    expect(router.calls.length, beforeMenu);
    expect(find.byKey(const Key('ximalaya_option_3_all')), findsOneWidget);
    expect(find.byKey(const Key('ximalaya_option_3_文学')), findsOneWidget);
    expect(find.byKey(const Key('ximalaya_option_9_正史')), findsNothing);
    expect(checkIn('ximalaya_option_3_all'), findsOneWidget);
    expect(checkIn('ximalaya_option_3_文学'), findsNothing);
    expect(tester.getTopLeft(find.byIcon(Icons.check)).dx,
        greaterThanOrEqualTo(tester.getTopRight(find.text('全部')).dx));
    await tester.tap(find.byKey(const Key('ximalaya_option_3_文学')));
    await tester.pumpAndSettle();
    expect(router.calls.last, '3|文学');
    expect(find.text('文学 · 1'), findsOneWidget);
    expect(label(3), '文学');
    expect(label(9), '历史');
    await tester.tap(tabs[0]);
    await tester.pumpAndSettle();
    expect(checkIn('ximalaya_option_3_文学'), findsOneWidget);
    expect(checkIn('ximalaya_option_3_all'), findsNothing);
    final beforeCancel = router.calls.length;
    await tester.tapAt(const Offset(385, 830));
    await tester.pumpAndSettle();
    expect(router.calls.length, beforeCancel);
    expect(label(3), '文学');
    expect(find.byKey(const Key('ximalaya_option_3_all')), findsNothing);
    await tester.ensureVisible(tabs[3]);
    await tester.pumpAndSettle();
    await tester.tap(tabs[3]);
    await tester.pumpAndSettle();
    expect(router.calls.last, '3|文学');
    expect(find.byKey(const Key('ximalaya_option_9_正史')), findsOneWidget);
    expect(find.byKey(const Key('ximalaya_option_3_文学')), findsNothing);
    expect(find.byIcon(Icons.check), findsNothing);
    await tester.tap(find.byKey(const Key('ximalaya_option_9_正史')));
    await tester.pumpAndSettle();
    expect(router.calls.last, '9|正史');
    expect(find.text('正史 · 1'), findsOneWidget);
    expect(label(9), '正史');
    expect(label(3), '有声书');
    for (final parent in [12, 6, 15]) {
      expect(label(parent), {12: '相声评书', 6: '儿童', 15: '广播剧'}[parent]);
    }
    await tester.tap(tabs[3]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ximalaya_option_9_all')));
    await tester.pumpAndSettle();
    expect(router.calls.last, '9');
    expect(label(9), '历史');
    tester.view.physicalSize = const Size(900, 844);
    await tester.pumpAndSettle();
    expect((tester.getTopLeft(tabs.first).dx + tester.getTopRight(tabs.last).dx) / 2,
        closeTo(450, 1));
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
    expect(find.byKey(const Key('ximalaya_option_15_架空')), findsOneWidget);
    await tester.tap(find.byKey(const Key('ximalaya_option_15_all')));
    await tester.pumpAndSettle();
    expect(router.calls.last, '15');
    final children = find.byKey(const Key('ximalaya_category_6'));
    await tester.ensureVisible(children);
    await tester.pumpAndSettle();
    await tester.tap(children);
    await tester.pumpAndSettle();
    final option = find.byKey(const Key('ximalaya_option_6_科普百科'));
    expect(option, findsOneWidget);
    expect(tester.getTopLeft(option).dx, greaterThanOrEqualTo(0));
    expect(tester.getTopRight(option).dx, lessThanOrEqualTo(320));
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(router.calls.last, '6|科普百科');
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect((grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount, 2);
    expect(tester.widget<Text>(find.byKey(const Key('ximalaya_selection_6'))).data, '科普百科');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
