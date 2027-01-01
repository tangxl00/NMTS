import 'dart:math' as m;
import 'package:flutter/material.dart';

/// 朝晖入卷、星海听潮、水墨行舟、小书戴耳机。
enum LaunchScene { dawn, night, ink, friend }

/// 直接绘制，动画帧只重绘画布。减少动态效果时不监听时钟，展示完整定帧。
class ZhaoxiArt extends CustomPainter {
  ZhaoxiArt(this.scene, this.clock) : super(repaint: clock);

  final LaunchScene scene;
  final AnimationController? clock;
  double get t => clock == null ? 1.5 : clock!.value * 3;
  int get variant => scene.index;

  late Canvas c;
  final pen = Paint();
  static const pi = m.pi;
  static const white = 0xffffff;
  double ease(double a, double b) {
    final x = ((t - a) / (b - a)).clamp(0.0, 1.0);
    return x * x * (3 - 2 * x);
  }

  double sin(num n) => m.sin(n);
  double cos(num n) => m.cos(n);
  Color col(int v, [double opacity = 1]) =>
      Color(0xff000000 | v).withValues(alpha: opacity.clamp(0.0, 1.0));
  Paint ink(int color, [double a = 1, double w = 0]) => pen
    ..shader = null
    ..color = col(color, a)
    ..style = w > 0 ? PaintingStyle.stroke : PaintingStyle.fill
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  Paint grad(
    double x,
    double y,
    double xx,
    double yy,
    List<int> colors, [
    List<double>? stops,
  ]) => ink(white)
    ..shader = LinearGradient(
      colors: colors.map((v) => col(v)).toList(),
      stops: stops,
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ).createShader(Rect.fromLTRB(x, y, xx, yy));
  Paint vertical(double a, double b, List<int> colors, [List<double>? stops]) =>
      ink(white)
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors.map((v) => col(v)).toList(),
          stops: stops,
        ).createShader(Rect.fromLTRB(-5, a, 5, b));
  void light(double x, double y, double r, int color, double opacity) {
    final b = Rect.fromCircle(center: Offset(x, y), radius: r);
    c.drawRect(
      b,
      ink(white)
        ..shader = RadialGradient(
          colors: [
            col(color, opacity),
            col(color, opacity * .47),
            col(color, 0),
          ],
          stops: const [0, .43, 1],
        ).createShader(b),
    );
  }

  void ellipse(double x, double y, double rx, double ry, Paint p) => c.drawOval(
    Rect.fromCenter(center: Offset(x, y), width: rx * 2, height: ry * 2),
    p,
  );
  void line(double x, double y, double x2, double y2, Paint p) =>
      c.drawLine(Offset(x, y), Offset(x2, y2), p);
  void box(double x, double y, double w, double h, double r, Paint p) =>
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        p,
      );
  void star(double x, double y, double r, int color, [double a = 1]) {
    if (r <= 0 || a <= 0) return;
    c.save();
    c.translate(x, y);
    c.scale(r);
    c.drawPath(
      Path()
        ..moveTo(0, -1)
        ..quadraticBezierTo(.09, -.09, .82, 0)
        ..quadraticBezierTo(.09, .09, 0, 1)
        ..quadraticBezierTo(-.09, .09, -.82, 0)
        ..quadraticBezierTo(-.09, -.09, 0, -1),
      ink(color, a),
    );
    c.restore();
  }

  void birds(double x, double y, double scale, int color) {
    for (var i = 0; i < 3; i++) {
      final s = scale * (1 - .18 * i);
      c.save();
      c.translate(
        x + i * 23 * scale + 9 * t,
        y + (i == 1 ? -14 : 4) * scale - 3 * t,
      );
      c.scale(s, s);
      final h = 5 + 3 * sin(6 * t + i);
      c.drawPath(
        Path()
          ..moveTo(-10, -h)
          ..quadraticBezierTo(-3, -h * .8, 0, 0)
          ..quadraticBezierTo(3, -h - 2, 10, -h - 2)
          ..quadraticBezierTo(3, -h * .65, 0, 2)
          ..quadraticBezierTo(-5, -h * .8, -10, -h),
        ink(color, .84 * ease(.19, .55)),
      );
      c.restore();
    }
  }

  void word(
    String s,
    double x,
    double y,
    double size,
    int color, {
    double a = 1,
    String face = 'Microsoft YaHei',
    bool bold = false,
  }) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontFamily: face,
          fontFamilyFallback: const [
            'Noto Sans CJK SC',
            'PingFang SC',
            'sans-serif',
          ],
          fontSize: size,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          color: col(color, a),
          height: 1.15,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(c, Offset(x - p.width / 2, y - p.height / 2));
    p.dispose();
  }

  void brand(
    double y,
    int color, {
    double size = 32,
    String face = 'Microsoft YaHei',
    bool bold = true,
  }) {
    for (int i = 0; i < 4; i++) {
      final a = ease(.21 + .055 * i, .52 + .06 * i);
      word(
        'NMTS'[i],
        (i - 1.5) * (size + 7),
        y + 13 * (1 - a),
        size,
        color,
        a: a,
        face: face,
        bold: bold,
      );
    }
    word('牛马听书', 0, y + size * 1.15, 14, color,
        a: ease(.42, .78), face: face);
  }

  void pulse(double y, int color, [double a = 1]) {
    for (var i = -3; i <= 3; i++) {
      final h =
          1.7 + (1 - i.abs() / 4) * (3 + 5 * (1 + sin(7 * t - i * 1.08)) * .5);
      line(
        i * 5.7,
        y - h,
        i * 5.7,
        y + h,
        ink(color, a * (.96 - i.abs() * .12), 2.4),
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    c = canvas;
    c.save();
    c.clipRect(Offset.zero & size);
    final scale = m.min(size.width / 390, size.height / 760);
    c.translate(size.width * .5, size.height * .5);
    c.scale(scale);
    final vw = size.width / (2 * scale), vh = size.height / (2 * scale);
    c.drawRect(Rect.fromLTRB(-vw, -vh, vw, vh), switch (scene) {
      LaunchScene.dawn => vertical(
        -420,
        368,
        [0x95c7dc, 0xffedcb, 0xffb68b, 0x547285, 0x193f53, 0x0d303f],
        [0, .315, .47, .63, .805, 1],
      ),
      LaunchScene.night => vertical(
        -420,
        417,
        [0x030e2b, 0x0b2653, 0x081736, 0x050e25],
        [0, .44, .69, 1],
      ),
      LaunchScene.ink => vertical(-390, 360, [0xf4ebd9, 0xfff9ea, 0xebe4cf]),
      LaunchScene.friend => vertical(
        -430,
        365,
        [0xffdea6, 0xffecce, 0xffd3a1, 0xffb379],
        [0, .45, .79, 1],
      ),
    });
    switch (scene) {
      case LaunchScene.dawn:
        dawn();
      case LaunchScene.night:
        night();
      case LaunchScene.ink:
        inkscape();
      case LaunchScene.friend:
        friend();
    }
    pulse(
      m.min(vh - 52, 345),
      [0xffdfae, 0x73ebe2, 0x424e47, 0x993c21][variant],
      .93,
    );
    c.restore();
  }

  @override
  bool shouldRepaint(ZhaoxiArt oldDelegate) =>
      scene != oldDelegate.scene || clock != oldDelegate.clock;

  void dawn() {
    final u = ease(0, .69);
    final y = -48 - 92 * u - 4 * t;
    light(0, y, 188, 0xffefb9, .82);
    light(0, y, 91, 0xfff8d8, .97);
    ellipse(0, y, 49, 49, vertical(y - 48, y + 48, [0xfffffa, 0xffffcf]));
    for (int i = 0; i < 11; i++) {
      final x = ((i * 111) % 402) - 203.0 + 6 * t * (i.isEven ? 1 : -1);
      final yy = -110.0 - (i * 39) % 171;
      ellipse(x, yy, 22 + (i * 13) % 60, 1.1 + i % 3, ink(white, .20));
      ellipse(x - 23, yy + 4, 26, 1.1, ink(white, .16));
    }
    for (int j = 0; j < 4; j++) {
      final p = Path()..moveTo(-900, 136);
      final v = 1 - ease(.03 * j, .49 + .06 * j);
      for (int i = -125; i <= 125; i++) {
        final x = i * 7.5;
        final f = x + (j.isOdd ? 1 : -1) * (30 * v + 2 * t);
        final h =
            -72 +
            j * 39 -
            51 * m.min(1, x.abs() / 180) +
            13 * sin(f / 44 + j * 2) +
            8 * sin(f / 18 + j) +
            2 * sin(f / 6) +
            41 * v;
        p.lineTo(x, h);
      }
      p.lineTo(938, 185);
      p.lineTo(-938, 185);
      c.drawPath(
        p,
        vertical(-110 + j * 35, 150, [
          [0xd19983, 0x997f7b, 0x5a7176, 0x224c5b][j],
          0x193f53,
        ]),
      );
    }
    c.drawRect(
      const Rect.fromLTRB(-950, 102, 950, 213),
      ink(white)
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00193f53), Color(0xff193f53)],
        ).createShader(const Rect.fromLTRB(0, 102, 2, 174)),
    );
    birds(-132, -194, .8, 0x415860);
    final rand = m.Random(29);
    for (int j = 0; j < 31; j++) {
      final x = rand.nextDouble() * 346 - 173;
      final fy = (rand.nextDouble() * 138 + 22 * t) % 138;
      final a = sin(pi * fy / 138);
      ellipse(x, 68 - fy, 1.4, 1.4, ink(0xffe7a3, a * .87));
    }
    c.save();
    c.translate(0, 53 - 6 * u + 1.6 * sin(3 * t));
    c.scale(.42 + .58 * ease(0, .45), 1);
    for (final s in [-1.0, 1.0]) {
      c.save();
      c.scale(s, 1);
      c.drawPath(
        Path()
          ..moveTo(0, 12)
          ..quadraticBezierTo(28, -6, 108, 1)
          ..lineTo(79, -45)
          ..lineTo(0, -19),
        ink(0x102e3a),
      );
      c.drawPath(
        Path()
          ..moveTo(0, 8)
          ..quadraticBezierTo(27, -9, 106, -3)
          ..lineTo(76, -48)
          ..lineTo(0, -19),
        ink(0xf4a752),
      );
      for (var j = 0; j < 4; j++) {
        double v = 1 - ease(j * .026, .36 + j * .059);
        final pageX = 101 - j * 3.6;
        final pageY = -7 - j * 5.4 - 32 * v;
        c.drawPath(
          Path()
            ..moveTo(0, 5 - j * 2.0)
            ..cubicTo(22, -10 - j * 7, 59, pageY - 10, pageX, pageY)
            ..lineTo(pageX - 21, pageY - 43)
            ..quadraticBezierTo(30, pageY - 46, 0, -36)
            ..close(),
          grad(
            0,
            -35,
            pageX,
            0,
            [0xd89753, 0xffe5ae, j == 3 ? 0xfff9df : 0xf6c384],
            [0, .24, 1],
          ),
        );
        if (j == 3) {
          for (var k = 0; k < 5; k++) {
            final yy = -38 - k * 3.85;
            c.drawPath(
              Path()
                ..moveTo(13, yy + 3)
                ..quadraticBezierTo(33, yy - 10, 66 - k * 2, yy - 7),
              ink(0xc5864f, .48, .8),
            );
          }
        }
      }
      c.restore();
    }
    for (int j = 0; j < 3; j++) {
      final a = ease(.02 + .075 * j, .56 + .07 * j);
      if (a >= 1 || a <= 0) {
        continue;
      }
      final d = cos(a * pi), lift = sin(a * pi);
      c.drawPath(
        Path()
          ..moveTo(0, -1)
          ..quadraticBezierTo(58 * d, -34 - lift * 81, 86 * d, -23 - lift * 90)
          ..lineTo(65 * d, -66 - lift * 64)
          ..quadraticBezierTo(26 * d, -68 - lift * 76, 0, -36)
          ..close(),
        vertical(-140, -9, [0xffefc2, 0xfffce3, 0xffda96]),
      );
    }
    c.restore();
    for (int k = -8; k <= 8; k++) {
      final h =
          (4 + 21 * m.exp(-k * k / 18) * (1 + .26 * sin(6 * t + k))) *
          ease(.22, .6);
      line(
        k * 6.0,
        -64 - h,
        k * 6.0,
        -64 + h,
        ink(0xfffee1, .99 * ease(.2, .57), 3.1),
      );
    }
    brand(121, 0xfff0d0, size: 34, face: 'SimSun');
  }

  void night() {
    final r = m.Random(607);
    final u = ease(0, .6);
    light(0, -100, 243, 0x0b7da6, .35);
    for (int i = 0; i < 164; i++) {
      final x = r.nextDouble() * 470 - 235;
      final y = r.nextDouble() * 681 - 451 + t * (.8 + i % 3);
      final a = (.19 + .76 * (1 + sin(i * 3 + 3 * t)) * .5);
      if (i % 15 == 1) {
        star(x, y, 2.8 + i % 4, 0xbbf8ff, a);
      } else {
        final rad = r.nextDouble() + .21;
        ellipse(x, y, rad, rad, ink(0xe7f3ff, a * .76));
      }
    }
    final my = -119 + 49 * (1 - u) + 2.5 * sin(t * 2);
    light(0, my, 96, 0x65f4ef, .42);
    c.save();
    c.translate(0, my);
    c.rotate(-.4 * (1 - u) - .08);
    c.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addOval(const Rect.fromLTWH(-42, -42, 84, 84)),
        Path()..addOval(const Rect.fromLTWH(-21, -56, 78, 78)),
      ),
      vertical(-44, 44, [0xfffbd5, 0xc3ffef]),
    );
    c.restore();
    star(21, my - 13, 8.5 + 2 * sin(4 * t), 0xffedb2);
    star(36, my - 33, 3.6, white);
    for (int i = 0; i < 2; i++) {
      final f = ((t * .58 + .15 + i * .47) % 1);
      final x = 233 - f * 457, y = -383 + 196 * f + i * 28;
      final a = sin(f * pi);
      for (int n = 0; n < 24; n++) {
        line(
          x + n * 2,
          y - n * .86,
          x + n * 2 + 2,
          y - n * .86 - .86,
          ink(0xc5ffff, a * (1 - n / 24), 1.12),
        );
      }
      star(x, y, 3, white, a);
    }
    for (final s in [-1.0, 1.0]) {
      c.save();
      c.scale(s, 1);
      final open = .25 + .75 * ease(0, .52);
      for (int i = 0; i < 21; i++) {
        final f = i / 20;
        final k = sin(t * 3.6 + f * 2 + s * .6);
        final p = Path()
          ..moveTo(0, 32 + f * 20)
          ..cubicTo(
            18 + f * 24,
            -45 + 64 * f + k * 9,
            77 * open,
            -30 + f * 45 + k * 10,
            (93 + 31 * f) * open,
            -47 + f * 76 + k * 8,
          );
        final color =
            Color.lerp(col(0x9dffff), col(0x3266f8), f)!.toARGB32() & 0xffffff;
        c.drawPath(p, ink(color, i % 5 == 0 ? .97 : .39, i == 0 ? 2.1 : 1.02));
        if (i % 4 == 0) {
          final metric = p.computeMetrics().first;
          final tip = metric
              .getTangentForOffset(metric.length * ((t * .53 + i * .37) % 1))!
              .position;
          light(tip.dx, tip.dy, 7, 0x39fbff, .85);
          ellipse(tip.dx, tip.dy, 1.44, 1.44, ink(white));
        }
      }
      c.drawPath(
        Path()
          ..moveTo(0, 54)
          ..quadraticBezierTo(34, 27, 122 * open, 37),
        ink(0x78eaff, .88, 2.3),
      );
      c.restore();
    }
    for (var j = -4; j <= 4; j++) {
      final h = 2.4 + (13 + 5 * sin(7 * t + j * 1.55)) * (1 - j.abs() / 5) * u;
      line(j * 6.0, -28 - h, j * 6.0, -28 + h, ink(0x77f8ff, .96, 3.2));
    }
    light(0, 28, 38, 0x57ddec, .39);
    brand(121, 0xf1faff, size: 31);
  }

  // 纸纹只生成一次，用一次绘制替代每帧数千次椭圆绘制。
  static final Path _grain = () {
    final rng = m.Random(710);
    final path = Path();
    for (int i = 0; i < 2300; i++) {
      final x = rng.nextDouble() * 440 - 220;
      final y = rng.nextDouble() * 906 - 453;
      path.addOval(
        Rect.fromCenter(
          center: Offset(x, y),
          width: rng.nextDouble() * 1.6 + .2,
          height: .8,
        ),
      );
    }
    return path;
  }();

  void inkscape() {
    final random = m.Random(710);
    final u = ease(0, .72);
    final sy = -167 + 51 * (1 - u) - 3 * t;
    ellipse(61, sy, 46, 46, vertical(sy - 46, sy + 46, [0xc5482b, 0xf48a58]));
    for (var i = 0; i < 32; i++) {
      double x = random.nextDouble() * 560 - 290,
          y = random.nextDouble() * 168 - 215;
      ellipse(
        x + 12 * t,
        y,
        18 + random.nextDouble() * 52,
        .6 + random.nextDouble() * 2,
        ink(0xfff7e6, .4),
      );
    }
    for (int j = 0; j < 5; j++) {
      final v = ease(.03 * j, .45 + .065 * j);
      final sign = j.isOdd ? -1.0 : 1.0;
      final dx = sign * (73 * (1 - v) + t * 2);
      final color = [0xc7c9b9, 0x9daea4, 0x698e87, 0x436663, 0x274947][j];
      final h0 = -24 + 58.0 * j;
      final p = Path()..moveTo(-806, h0 + 102);
      final visible = (c.getLocalClipBounds().width / 4).ceil() + 2;
      for (int k = -400; k <= 400; k++) {
        final noise = random.nextDouble() * 3;
        if (k.abs() > visible) continue;
        final x = k * 2.0;
        final z = x - dx;
        final peak = 155 * m.exp(-m.pow((z - sign * 185) / 102, 2));
        final y =
            h0 -
            peak +
            13 * sin(z / 23 + 4 * j) +
            8 * sin(z / 11) +
            4 * cos(z / 5.2) +
            2 * cos(z / 1.55) +
            noise;
        p.lineTo(x, y);
      }
      p.lineTo(803, h0 + 98);
      p.close();
      final fog = ink(white)
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [col(color, .95), col(color, .78), col(0xf7f4e5, 0)],
          stops: const [0, .49, 1],
        ).createShader(Rect.fromLTRB(-200, h0 - 143, 200, h0 + 81));
      c.drawPath(p, fog);
      for (int k = 0; k < 10; k++) {
        ellipse(
          sign * (78 + random.nextDouble() * 136) - t * 7,
          h0 - 15 + random.nextDouble() * 40,
          random.nextDouble() * 145 + 12,
          random.nextDouble() * 4,
          ink(0xfff8e6, .29),
        );
      }
    }
    for (int n = 0; n < 77; n++) {
      final x = random.nextDouble() * 416 - 208 + 6 * sin(t * 2 + n);
      final y = 181 + 122 * random.nextDouble();
      line(
        x,
        y,
        x + random.nextDouble() * 26 + 1,
        y,
        ink(0x466a60, .08 + random.nextDouble() * .19, .75),
      );
    }
    c.save();
    c.translate(102 - 36 * u - t * 6, 222 + sin(t * 3));
    for (var i = 1; i < 9; i++) {
      final x = sin(3 * t + i) * 6;
      line(
        x - 26 + i,
        2 + i * 2.1,
        x + 24 - i,
        2 + i * 2.1,
        ink(0x183432, .23 - i * .024, 1.4),
      );
    }
    c.drawPath(
      Path()
        ..moveTo(-31, -6)
        ..quadraticBezierTo(-7, -1, 32, -7)
        ..lineTo(22, 0)
        ..quadraticBezierTo(0, 2, -23, 0)
        ..close(),
      ink(0x192e28),
    );
    c.drawPath(
      Path()
        ..moveTo(-3, -4)
        ..quadraticBezierTo(-3, -22, 15, -16)
        ..quadraticBezierTo(20, -14, 20, -4),
      ink(0x3e5148),
    );
    c.drawPath(
      Path()
        ..moveTo(8, -4)
        ..quadraticBezierTo(9, -19, 14, -15)
        ..quadraticBezierTo(18, -14, 18, -4),
      ink(0x162a24),
    );
    line(-11, -6, -12, -16, ink(0x203330, 4));
    ellipse(-12, -19, 2, 2.6, ink(0x203330));
    c.drawPath(
      Path()
        ..moveTo(-19, -20)
        ..lineTo(-12, -24)
        ..lineTo(-6, -20)
        ..close(),
      ink(0x3a3731),
    );
    line(-8, -22, -31 + 4 * sin(3 * t), 4, ink(0x37352b, 1, 1));
    c.restore();
    birds(72, -65, .79, 0x233b35);
    for (int i = 0; i < 4; i++) {
      final a = ease(.095 * i, .32 + .1 * i);
      word(
        'NMTS'[i],
        -35,
        -167 + i * 54 + 11 * (1 - a),
        48,
        0x142c28,
        face: 'KaiTi',
        bold: true,
        a: a,
      );
    }
    word('牛马听书', -35, 71, 14, 0x142c28,
        face: 'KaiTi', a: ease(.47, .82));
    final a = ease(.47, .71);
    box(0, -38, 20, 40, 3, ink(0xaf3c29, a));
    word('朝', 10, -27, 15, 0xfff2cf, face: 'KaiTi', a: a);
    word('夕', 10, -10, 15, 0xfff2cf, face: 'KaiTi', a: a);
    c.drawPath(_grain, ink(0x744e25, .12));
  }

  void friend() {
    final u = ease(0, .52), v = ease(.05, .59);
    final bounce = sin(u * pi) * 26 + sin(t * 4) * 3;
    light(0, -84, 250, 0xfff8c9, .99);
    for (int n = 0; n < 4; n++) {
      final s = n.isEven ? 1.0 : -1.0;
      final x = (n < 2 ? 126 : 87) * s;
      final y = [-134.0, -97, -187, -167][n];
      star(x * u, y - 11 * sin(t * 4 + n), [14.0, 9, 6, 14][n] * u, 0xf98a28);
    }
    ellipse(0, 49, 77 - bounce * .58, 8, ink(0xbc572e, .135));
    ellipse(0, 49, 53 - bounce * .5, 5, ink(0xb64727, .09));
    c.save();
    c.translate(0, -43 + 25 * (1 - u) - bounce);
    c.rotate((1 - u) * -.28 + .034 * sin(t * 4));
    c.scale(.62 + .38 * u);
    c.save();
    c.translate(0, -65 * (1 - v));
    final arch = Path()
      ..moveTo(-93, 18)
      ..lineTo(-93, -18)
      ..cubicTo(-94, -147, 94, -147, 93, -18)
      ..lineTo(93, 18);
    c.drawPath(arch, ink(0x692e2b, 1, 18));
    c.drawPath(arch, ink(0xdd441c, 1, 14));
    c.drawPath(arch, ink(0xff893a, 1, 10));
    c.drawPath(arch, ink(0xffbc6a, 1, 3));
    c.restore();
    for (final s in [-1.0, 1.0]) {
      c.save();
      c.scale(s, 1);
      c.drawPath(
        Path()
          ..moveTo(-2, -34)
          ..quadraticBezierTo(29, -52, 77, -39)
          ..quadraticBezierTo(85, -37, 85, -25)
          ..lineTo(85, 61)
          ..quadraticBezierTo(85, 72, 75, 70)
          ..quadraticBezierTo(29, 61, 0, 78)
          ..lineTo(-2, -34),
        vertical(41, 80, [0xf77732, 0xc03313]),
      );
      for (var i = 0; i < 4; i++) {
        final pageX = 80.0 - i * 1.45, pageY = 63.0 - i * 4;
        final p = Path()
          ..moveTo(-.4, pageY + 11)
          ..quadraticBezierTo(22, pageY - 10, pageX - 6, pageY - 1)
          ..quadraticBezierTo(pageX, pageY, pageX, pageY - 9)
          ..lineTo(pageX, -40)
          ..quadraticBezierTo(pageX, -50, pageX - 8, -52)
          ..quadraticBezierTo(27, -62, -.4, -39)
          ..close();
        c.drawPath(
          p,
          grad(
            0,
            -50,
            69,
            44,
            i == 3
                ? [0xffd5a0, 0xffffed, 0xfffae4]
                : [0xffda98, 0xe8a24b, 0xffe2a1],
            [0, .38, 1],
          ),
        );
        if (i < 3) {
          c.drawPath(p, ink(0xf1b976, .92, 1.5));
        }
      }
      c.save();
      c.translate(91 + 45 * (1 - v), 7 - 65 * (1 - v));
      c.rotate(-.11);
      box(-19, -36, 29, 81, 13, vertical(-35, 47, [0x783e36, 0x371e21]));
      box(
        -9,
        -31,
        26,
        70,
        12,
        grad(-8, -18, 16, 24, [0xffb44d, 0xfb661c, 0xd93511]),
      );
      box(0, -21, 9, 48, 5, ink(0xff9a4c, .94));
      box(1, -18, 3, 26, 2, ink(0xffdf91));
      c.restore();
      final eye = 1 - .92 * sin(ease(.89, 1.1) * pi);
      ellipse(35, 1, 5.3, 8 * eye, ink(0x4a241b));
      if (eye > .52) {
        ellipse(34, -1, 1.45, 1.8, ink(white));
      }
      ellipse(48, 16, 11, 5.8, ink(0xff8b62, .54));
      c.restore();
    }
    c.drawPath(
      Path()
        ..moveTo(-10, 13)
        ..quadraticBezierTo(0, 27, 10, 13),
      ink(0x4a241b, 1, 3.5),
    );
    c.drawPath(
      Path()
        ..moveTo(43, 46)
        ..lineTo(58, 47)
        ..lineTo(58, 79)
        ..lineTo(50, 72)
        ..lineTo(43, 78)
        ..close(),
      vertical(47, 70, [0xff8b36, 0xf14a28]),
    );
    c.restore();
    for (int i = -2; i <= 2; i++) {
      final h = (4 + 9 * (1 + sin(9 * t + i * 2)) * .5) * u;
      line(
        i * 8.0,
        -185 - h,
        i * 8.0,
        -185 + h,
        ink(0xf06a1a, ease(.40, .70), 4),
      );
    }
    brand(124, 0x6a2e1b, size: 34);
  }
}
