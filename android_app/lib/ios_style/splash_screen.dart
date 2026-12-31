import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';
import 'ytysxs_index_updater.dart';
import 'zhaoxi_art.dart';

/// 每次创建启动页只抽取一次。保留预加载和更新流程，动画不阻塞进入首页。
class LaunchSplash extends StatefulWidget {
  final Widget child;
  @visibleForTesting
  final Future<void> Function()? preload;
  @visibleForTesting
  final math.Random? random;

  const LaunchSplash({
    super.key,
    required this.child,
    this.preload,
    this.random,
  });

  @override
  State<LaunchSplash> createState() => _LaunchSplashState();
}

class _LaunchSplashState extends State<LaunchSplash>
    with SingleTickerProviderStateMixin {
  static const _minTicks = 16;
  static const _totalTicks = 60;
  static const _step = Duration(milliseconds: 50);
  static final _duration = _step * _totalTicks;

  late final Timer _timer;
  late final LaunchScene _variant;
  late final AnimationController _clock;
  bool _preloadDone = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    final random = widget.random ?? math.Random();
    _variant = LaunchScene.values[random.nextInt(LaunchScene.values.length)];
    _clock = AnimationController(
      vsync: this,
      duration: _duration,
      animationBehavior: AnimationBehavior.preserve,
    )..forward();
    // 动画跟随屏幕刷新率，独立的截止时间在后台或减少动态效果时也有效。
    _timer = Timer.periodic(_step, (timer) {
      final tick = timer.tick;
      if (tick >= _totalTicks || (tick >= _minTicks && _preloadDone)) {
        timer.cancel();
        _clock.stop();
        setState(() => _done = true);
      }
    });
    unawaited(_startPreload());
  }

  Future<void> _startPreload() async {
    try {
      await (widget.preload ?? _preload)();
    } catch (_) {
      // 预加载只是优化，失败后仍由首页自行加载。
    } finally {
      _preloadDone = true;
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _clock.dispose();
    super.dispose();
  }

  Future<void> _preload() async {
    final router = SourceRouter(
      importedBooks: () => LocalStore.instance.importedBooks,
    );
    await Future.wait([
      _warm(router, SourceRegistry.tingyou, 'recommend'),
      _warm(router, SourceRegistry.ytysxs, 'yanqing'),
    ]);
    // v2.4.1：每日一次拉取悦听远程索引（新书无需等发版）。非阻塞、测试宿主跳过，
    // 不拖慢开屏、不污染 CI；失败静默回退随包索引。
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(YtysxsIndexUpdater.refreshIfNeeded());
    }
  }

  Future<void> _warm(
    SourceRouter router,
    String source,
    String category,
  ) async {
    try {
      await router.discoverCategory(source, category, page: 1);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _variant == LaunchScene.night
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Semantics(
        key: const Key('splash_step'),
        label: '牛马听书',
        image: true,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: ZhaoxiArt(_variant, reduced ? null : _clock),
            size: Size.infinite,
            willChange: !reduced,
          ),
        ),
      ),
    );
  }
}
