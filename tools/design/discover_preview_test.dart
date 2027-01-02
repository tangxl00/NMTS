import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/discover_screen.dart';
import 'package:tingyou/ios_style/storage.dart';
import 'package:tingyou/ios_style/source_router.dart';
import 'package:tingyou/ios_style/widgets.dart';
import 'support/discovery_fixture.dart';
import 'package:tingyou/ios_style/ximalaya_catalog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    expect(Platform.environment['GITHUB_ACTIONS'], 'true');
    expect(Platform.environment['RUNNER_ENVIRONMENT'], 'github-hosted');
    for (final entry in const {
      'PreviewCJK': '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
      'PreviewEmoji': '/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf',
    }.entries) {
      final bytes = await File(entry.value).readAsBytes();
      await (FontLoader(entry.key)
            ..addFont(Future.value(ByteData.sublistView(bytes))))
          .load();
    }
  });
  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('actual discovery component ${brightness.name}', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final store = LocalStore.instance;
      await store.load();
      final boundary = GlobalKey();
      final visible = XimalayaCatalog.discoveryCategories.length;
      expect(visible, int.parse(Platform.environment['EXPECTED_CATEGORIES']!));
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: store),
          Provider<SourceRouter>.value(value: DiscoveryFixtureRouter()),
        ],
        child: RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              useMaterial3: true,
              colorSchemeSeed: const Color(0xFF3F6ED8),
              brightness: brightness,
              fontFamily: 'PreviewCJK',
              fontFamilyFallback: const ['PreviewEmoji'],
            ),
            home: Scaffold(
              body: const DiscoverScreen(),
              bottomNavigationBar: NavigationBar(
                selectedIndex: 1,
                destinations: const [
                  NavigationDestination(icon: Icon(Icons.menu_book_outlined), selectedIcon: Icon(Icons.menu_book), label: '书架'),
                  NavigationDestination(icon: Icon(Icons.explore_outlined), selectedIcon: Icon(Icons.explore), label: '发现'),
                  NavigationDestination(icon: Icon(Icons.local_fire_department_outlined), selectedIcon: Icon(Icons.local_fire_department), label: '热榜'),
                  NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: '我的'),
                ],
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discover_search_field')), findsOneWidget);
      expect(find.byType(BookGrid), findsOneWidget);
      for (final category in XimalayaCatalog.discoveryCategories) {
        expect(find.byKey(Key('ximalaya_category_${category.id}')), findsOneWidget);
      }
      for (final id in XimalayaCatalog.hiddenEmptyCategoryIds) {
        expect(find.byKey(Key('ximalaya_category_$id')), findsNothing);
      }
      Future<void> capture(String section) async {
        final render = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 2);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          final folder = Directory('${Platform.environment['RUNNER_TEMP']}/nmts-discover');
          await folder.create(recursive: true);
          await File('${folder.path}/discover-${brightness.name}-$section.png')
              .writeAsBytes(png!.buffer.asUint8List());
          image.dispose();
        });
      }
      await capture('top');
      await tester.tap(find.byKey(const Key('ximalaya_category_3')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ximalaya_option_3_all')), findsOneWidget);
      expect(find.text('文学'), findsOneWidget);
      await capture('bottom');
      await tester.tap(find.text('文学'));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('ximalaya_selection_3'))).data, '文学');
      await capture('selected');
      expect(tester.takeException(), isNull);
      // Printed only in the GitHub-hosted preview workflow.
      // ignore: avoid_print
      print('Actual DiscoverScreen ${brightness.name}: $visible categories; source ${Platform.environment['GITHUB_SHA']}');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
