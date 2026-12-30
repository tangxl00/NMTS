import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/ios_style/splash_screen.dart';
import 'package:tingyou/ios_style/zhaoxi_art.dart';

class _FixedRandom extends Fake implements math.Random {
  _FixedRandom(this.choice);
  final int choice;
  int draws = 0;

  @override
  int nextInt(int max) {
    expect(max, 4);
    draws++;
    return choice;
  }
}

Widget _host(
  _FixedRandom random,
  Future<void> Function() preload, {
  bool reduced = false,
}) => MediaQuery(
  data: MediaQueryData(disableAnimations: reduced),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: LaunchSplash(
      random: random,
      preload: preload,
      child: const SizedBox(key: Key('home')),
    ),
  ),
);

ZhaoxiArt art(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find.byWidgetPredicate(
                (w) => w is CustomPaint && w.painter is ZhaoxiArt,
              ),
            )
            .painter!
        as ZhaoxiArt;

void main() {
  for (final scene in LaunchScene.values) {
    testWidgets('冷启动只抽取一次，横竖屏切换保持 ${scene.name}，就绪后 800ms 进入首页', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final r = _FixedRandom(scene.index);
      await tester.pumpWidget(_host(r, () async {}));
      expect(art(tester).scene, scene);
      await tester.pump(const Duration(milliseconds: 300));
      expect(art(tester).t, closeTo(.3, .002));
      await tester.binding.setSurfaceSize(const Size(844, 390));
      await tester.pumpWidget(_host(r, () async {}));
      await tester.pump(const Duration(milliseconds: 499));
      expect(art(tester).scene, scene);
      expect(r.draws, 1);
      expect(find.byKey(const Key('home')), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(const Key('home')), findsOneWidget);
      expect(find.byKey(const Key('splash_step')), findsNothing);
    });
  }

  testWidgets('预热未完成也在 3 秒进入首页，延迟回调不影响下次启动', (tester) async {
    final pending = Completer<void>();
    final first = _FixedRandom(1);
    await tester.pumpWidget(_host(first, () => pending.future));
    await tester.pump(const Duration(milliseconds: 2999));
    expect(art(tester).scene, LaunchScene.night);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const Key('home')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete();
    final second = _FixedRandom(3);
    await tester.pumpWidget(
      _host(second, () async {
        throw StateError('offline');
      }),
    );
    expect(art(tester).scene, LaunchScene.friend);
    expect(second.draws, 1);
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byKey(const Key('home')), findsOneWidget);
  });

  testWidgets('减少动态效果展示完整定帧，提前离开时停止时钟', (tester) async {
    final r = _FixedRandom(2);
    await tester.pumpWidget(_host(r, () async {}, reduced: true));
    expect(art(tester).t, 1.5);
    expect(art(tester).clock, isNull);
    await tester.pump(const Duration(milliseconds: 390));
    expect(art(tester).t, 1.5);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
  });
}
