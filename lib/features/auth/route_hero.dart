import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// The sign-in hero: a night-blue map with contour lines, a winding road
/// coloured by signal strength (with a dashed dead zone), towers sending out
/// rings, and a car driving the route. It loops slowly and draws itself in
/// the first time.
class RouteHero extends StatefulWidget {
  const RouteHero({super.key});

  @override
  State<RouteHero> createState() => _RouteHeroState();
}

class _RouteHeroState extends State<RouteHero> with TickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..forward();
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat();

  @override
  void dispose() {
    _intro.dispose();
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([_intro, _loop]),
          builder: (context, _) => CustomPaint(
            size: Size.infinite,
            painter: _HeroPainter(
              draw: Curves.easeInOutCubic.transform(_intro.value),
              t: _loop.value,
              dark: dark,
            ),
          ),
        ),
      ),
    );
  }
}

/// Where along the road (0..1) each signal stretch starts and ends.
const _stretches = <(double, double, String)>[
  (0.00, 0.30, 'good'),
  (0.30, 0.44, 'moderate'),
  (0.44, 0.62, 'none'),
  (0.62, 0.72, 'moderate'),
  (0.72, 1.00, 'good'),
];

const _good = Color(0xFF5BD69B);
const _moderate = Color(0xFFFFC266);

String _levelAt(double f) {
  for (final (a, b, level) in _stretches) {
    if (f >= a && f <= b) return level;
  }
  return 'good';
}

class _HeroPainter extends CustomPainter {
  _HeroPainter({required this.draw, required this.t, required this.dark});

  final double draw;
  final double t;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final rect = Offset.zero & size;

    // Sky: deep signal blue, darker at the top.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, 0),
          Offset(w * 0.3, h),
          dark
              ? const [Color(0xFF07112A), Color(0xFF0E2558)]
              : const [Color(0xFF0B2A72), Color(0xFF2563EB)],
        ),
    );

    // A soft glow behind the destination.
    canvas.drawCircle(
      Offset(w * 0.86, h * 0.2),
      w * 0.55,
      Paint()
        ..shader = ui.Gradient.radial(Offset(w * 0.86, h * 0.2), w * 0.55, [
          Colors.white.withValues(alpha: 0.16),
          Colors.transparent,
        ]),
    );

    // Contour lines, like a terrain map.
    final contour = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: 0.07);
    for (var i = 0; i < 9; i++) {
      final y0 = h * (0.08 + i * 0.12);
      final p = Path()..moveTo(-10, y0);
      for (var x = 0.0; x <= w + 20; x += 20) {
        p.lineTo(
          x,
          y0 +
              math.sin(x / w * math.pi * 2 + i * 0.9) * h * 0.035 +
              math.cos(x / w * math.pi * 3.3 + i) * h * 0.015,
        );
      }
      canvas.drawPath(p, contour);
    }

    // The road: bottom-left to top-right, with two bends.
    // Stays in the upper band so it never crosses the headline below.
    final road = Path()
      ..moveTo(w * -0.05, h * 0.40)
      ..cubicTo(w * 0.20, h * 0.42, w * 0.25, h * 0.23, w * 0.48, h * 0.25)
      ..cubicTo(w * 0.70, h * 0.27, w * 0.66, h * 0.17, w * 0.86, h * 0.20);
    final metric = road.computeMetrics().first;
    final len = metric.length;

    // Road bed.
    canvas.drawPath(
      metric.extractPath(0, len * draw),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 14
        ..color = Colors.white.withValues(alpha: 0.10),
    );

    // Signal colours on top of the bed.
    for (final (a, b, level) in _stretches) {
      final end = math.min(b, draw);
      if (end <= a) continue;
      final seg = metric.extractPath(len * a, len * end);
      if (level == 'none') {
        _dashed(canvas, metric, len * a, len * end);
        continue;
      }
      canvas.drawPath(
        seg,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 5
          ..color = level == 'good' ? _good : _moderate,
      );
    }

    // Towers beside the road, each pulsing.
    const towers = [(0.16, -1.0), (0.80, 1.0)];
    for (var i = 0; i < towers.length; i++) {
      final (at, side) = towers[i];
      if (at > draw) continue;
      final tan = metric.getTangentForOffset(len * at)!;
      final n = Offset(-tan.vector.dy, tan.vector.dx) * side;
      final c = tan.position + n * 26;
      for (var k = 0; k < 2; k++) {
        final phase = (t * 3 + i * 0.33 + k * 0.5) % 1.0;
        canvas.drawCircle(
          c,
          6 + phase * 26,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = _good.withValues(alpha: (1 - phase) * 0.55),
        );
      }
      _tower(canvas, c);
    }

    // Destination pin.
    if (draw >= 1) {
      final d = Offset(w * 0.86, h * 0.2);
      canvas.drawCircle(d, 11, Paint()..color = Colors.white);
      canvas.drawCircle(d, 5, Paint()..color = const Color(0xFF2563EB));
    }

    // The car, once the road is drawn.
    if (draw >= 1) {
      final f = (t * 1.0) % 1.0;
      final pos = metric.getTangentForOffset(len * f)!.position;
      final level = _levelAt(f);
      final glow = switch (level) {
        'good' => _good,
        'moderate' => _moderate,
        _ => const Color(0xFFB0BEC5),
      };
      canvas.drawCircle(
        pos,
        16,
        Paint()
          ..shader = ui.Gradient.radial(pos, 16, [
            glow.withValues(alpha: 0.6),
            glow.withValues(alpha: 0),
          ]),
      );
      canvas.drawCircle(pos, 7, Paint()..color = Colors.white);
      canvas.drawCircle(pos, 3.5, Paint()..color = glow);
    }
  }

  void _dashed(Canvas canvas, ui.PathMetric m, double from, double to) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4
      ..color = Colors.white.withValues(alpha: 0.45);
    for (var d = from; d < to; d += 12) {
      canvas.drawPath(m.extractPath(d, math.min(d + 5, to)), paint);
    }
  }

  /// A mast: a white dot with radio waves on both sides.
  void _tower(Canvas canvas, Offset c) {
    canvas.drawCircle(c, 4.5, Paint()..color = Colors.white);
    final wave = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: 0.9);
    for (final r in [9.0, 14.0]) {
      final box = Rect.fromCircle(center: c, radius: r);
      canvas.drawArc(box, -0.6, 1.2, false, wave);
      canvas.drawArc(box, math.pi - 0.6, 1.2, false, wave);
    }
  }

  @override
  bool shouldRepaint(_HeroPainter old) =>
      old.draw != draw || old.t != t || old.dark != dark;
}
