import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../theme/app_theme.dart';
import 'route_signal.dart';

typedef _Span = ({double start, double end, String level, String source});

bool _predicted(String source) =>
    source == 'Predicted' || source == 'Regional prediction';

List<_Span> _spans(List<RouteSegment> segments, String op) {
  final result = <_Span>[];
  var at = 0.0;
  for (final s in segments) {
    if (s.km <= 0) continue;
    final level = s.levels[op] ?? 'unknown';
    final source = switch (level) {
      'claimed' => 'Operator map',
      'unknown' => 'No data',
      _ =>
        s.estimateAccuracy[op] == RouteSegment.regionalEstimate
            ? 'Regional prediction'
            : s.estimateAccuracy.containsKey(op)
            ? 'Predicted'
            : s.udt.contains(op)
            ? 'TRAI user tests'
            : 'TRAI drive tests',
    };
    final merge =
        result.isNotEmpty &&
        result.last.level == level &&
        result.last.source == source;
    final start = merge ? result.removeLast().start : at;
    at += s.km;
    result.add((start: start, end: at, level: level, source: source));
  }
  return result;
}

class SignalTimeline extends StatefulWidget {
  const SignalTimeline({
    super.key,
    required this.segments,
    required this.op,
    this.onInspect,
    this.onShowMap,
  });
  final ValueChanged<double>? onInspect, onShowMap;
  final List<RouteSegment> segments;
  final String op;
  @override
  State<SignalTimeline> createState() => _SignalTimelineState();
}

class _SignalTimelineState extends State<SignalTimeline> {
  late List<_Span> spans = _spans(widget.segments, widget.op);
  double fraction = 0;
  double start = 0, extent = 1, initialExtent = 1, anchor = 0;
  bool pinching = false;

  void zoom(double width, double focus, double position) {
    setState(() {
      extent = width.clamp(1 / 128, 1.0);
      start = (focus - extent * position).clamp(0.0, 1 - extent);
      fraction = fraction.clamp(start, start + extent);
    });
    widget.onInspect?.call(fraction);
  }

  void move(double value) {
    setState(() {
      fraction = value.clamp(0.0, 1.0);
      if (fraction < start || fraction > start + extent) {
        start = (fraction - extent / 2).clamp(0.0, 1 - extent);
      }
    });
    widget.onInspect?.call(fraction);
  }

  @override
  void didUpdateWidget(SignalTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segments != widget.segments || oldWidget.op != widget.op) {
      spans = _spans(widget.segments, widget.op);
      if (oldWidget.segments != widget.segments) {
        fraction = start = 0;
        extent = 1;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (spans.isEmpty) return const SizedBox.shrink();
    final total = spans.last.end;
    final at = fraction * total;
    final current = spans.firstWhere(
      (s) => s.end > at,
      orElse: () => spans.last,
    );
    final weak = <_Span>[];
    for (final s in spans) {
      if (s.level != 'weak' && s.level != 'none') continue;
      final begin = weak.isNotEmpty && weak.last.end == s.start
          ? weak.removeLast().start
          : s.start;
      weak.add((start: begin, end: s.end, level: s.level, source: s.source));
    }
    final weakKm = weak.fold<double>(0, (v, s) => v + s.end - s.start);
    final pal = context.palette;
    final word = switch (current.level) {
      'good' => 'Good',
      'moderate' => 'Fair',
      'weak' => 'Weak',
      'none' => 'No signal',
      _ => 'Strength unknown',
    };
    final caption = '${current.source} · $word';

    String km(double d) => d > 0 && d < .1 ? '<0.1' : d.toStringAsFixed(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          children: [
            Text(
              caption,
              style: TextStyle(color: pal.text, fontWeight: FontWeight.w600),
            ),
            Text('${km(at)} km', style: TextStyle(color: pal.muted)),
          ],
        ),
        LayoutBuilder(
          builder: (context, box) => Semantics(
            label: 'Signal along the route, ${km(at)} km, $caption',
            onIncrease: () => move(current.end / total + .00000001),
            onDecrease: () => move(current.start / total - .00000001),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,

              onTapUp: (e) =>
                  move(start + extent * e.localPosition.dx / box.maxWidth),
              onScaleStart: (e) {
                initialExtent = extent;
                anchor = start + extent * e.localFocalPoint.dx / box.maxWidth;
                pinching = e.pointerCount > 1;
              },
              onScaleUpdate: (e) {
                final pos = (e.localFocalPoint.dx / box.maxWidth).clamp(
                  0.0,
                  1.0,
                );
                if (e.pointerCount > 1) {
                  pinching = true;
                  zoom(initialExtent / e.scale, anchor, pos);
                } else if (!pinching) {
                  move(start + extent * pos);
                }
              },
              child: CustomPaint(
                size: Size(box.maxWidth, 120),
                painter: _Profile(
                  spans,
                  pal,
                  fraction,
                  start,
                  extent,
                  current.level,
                ),
              ),
            ),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '${km(start * total)} km',
              style: TextStyle(color: pal.muted, fontSize: 12),
            ),
            Flexible(
              child: Text(
                'Drag to inspect',
                style: TextStyle(color: pal.muted, fontSize: 12),
              ),
            ),
            Text(
              '${km((start + extent) * total)} km',
              style: TextStyle(color: pal.muted, fontSize: 12),
            ),
          ],
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (widget.onShowMap != null)
              TextButton.icon(
                onPressed: () => widget.onShowMap!(fraction),
                icon: const Icon(Icons.place_outlined, size: 18),
                label: const Text('Show on map'),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Zoom out',
                  onPressed: extent >= 1
                      ? null
                      : () => zoom(extent * 2, fraction, .5),
                  icon: const Icon(Icons.remove),
                ),
                TextButton(
                  onPressed: extent >= 1 ? null : () => zoom(1, fraction, .5),
                  child: Text(
                    extent >= 1
                        ? 'Full route'
                        : '${(1 / extent).toStringAsFixed(1)}×',
                  ),
                ),
                IconButton(
                  tooltip: 'Zoom in',
                  onPressed: extent <= 1 / 128
                      ? null
                      : () => zoom(extent / 2, fraction, .5),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ],
        ),
        if (weak.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Dots mark short weak spots or outages. Zoom in for detail.',
              style: TextStyle(color: pal.muted, fontSize: 12),
            ),
          ),
        if (weak.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${km(weakKm)} km weak or no signal',
                style: TextStyle(color: pal.text),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Previous weak stretch',
                    onPressed: () {
                      final prev = weak.lastWhere(
                        (s) => s.end <= at,
                        orElse: () => weak.last,
                      );
                      move((prev.start + prev.end) / 2 / total);
                    },
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  Flexible(
                    child: TextButton.icon(
                      onPressed: () {
                        final next = weak.firstWhere(
                          (s) => s.start > at,
                          orElse: () => weak.first,
                        );
                        move((next.start + next.end) / 2 / total);
                      },
                      icon: const Icon(Icons.skip_next_rounded),
                      label: const Text('Next weak stretch'),
                    ),
                  ),
                ],
              ),
            ],
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              'No weak signal identified in the available strength data.',
              style: TextStyle(color: pal.muted),
            ),
          ),
      ],
    );
  }
}

class _Profile extends CustomPainter {
  const _Profile(
    this.spans,
    this.pal,
    this.fraction,
    this.start,
    this.extent,
    this.selected,
  );
  final List<_Span> spans;
  final SignalPalette pal;
  final double fraction, start, extent;
  final String selected;

  // Categorical heights only. Operator-only and missing data use a separate
  // baseline, never an interpolated signal value.
  double height(String level) => switch (level) {
    'good' => 14,
    'moderate' => 39,
    'weak' => 64,
    'none' => 89,
    _ => 109,
  };

  @override
  void paint(Canvas canvas, Size size) {
    final total = spans.last.end;
    final scale = size.width / (total * extent);
    final left = start * total;
    final right = left + extent * total;
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (final y in [14.0, 39.0, 64.0, 89.0]) {
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        paint
          ..color = pal.muted.withValues(alpha: .15)
          ..strokeWidth = 1,
      );
    }
    // Distance-weighted overview, with a separate baseline for unknown
    // strength. The cursor and hazard navigation always use the raw spans.
    final dots = <(double, String)>[];
    final samples =
        <({double x, double end, String level, bool dashed, double y})>[];
    final count = (size.width / 8).ceil();
    // Split at every resolvable source boundary. Do not connect a measured
    // curve across an operator-only stretch or a separate prediction.
    final cuts = <double>{0, size.width};
    for (var i = 1; i < count; i++) {
      cuts.add(size.width * i / count);
    }
    for (final span in spans) {
      if (span.end <= left || span.start >= right) continue;
      if ((span.end - span.start) * scale < 1) continue;
      if (_predicted(span.source) || height(span.level) > 90) {
        cuts.add(((span.start - left) * scale).clamp(0.0, size.width));
        cuts.add(((span.end - left) * scale).clamp(0.0, size.width));
      }
    }
    final edges = cuts.toList()..sort();
    var index = 0;
    for (var i = 1; i < edges.length; i++) {
      final x = edges[i - 1], stop = edges[i];
      final from = left + x / scale, to = math.min(right, left + stop / scale);
      while (index < spans.length && spans[index].end <= from) {
        index++;
      }
      double strength = 0, scored = 0, predicted = 0, unscored = 0;
      double? hazard;
      String? danger;
      for (var j = index; j < spans.length && spans[j].start < to; j++) {
        final s = spans[j];
        final a = math.max(s.start, from), b = math.min(s.end, to);
        final dx = b - a;
        if (s.level == 'claimed' || s.level == 'unknown') {
          unscored += dx;
          continue;
        }
        scored += dx;
        strength += height(s.level) * dx;
        if (_predicted(s.source)) predicted += dx;
        if (s.level == 'none' || (s.level == 'weak' && danger == null)) {
          danger = s.level;
          hazard = ((a + b) / 2 - left) * scale;
        }
      }
      final gap = scored <= unscored;
      final y = gap ? 109.0 : strength / scored;
      final level = gap
          ? 'unknown'
          : y < 26.5
          ? 'good'
          : y < 51.5
          ? 'moderate'
          : y < 76.5
          ? 'weak'
          : 'none';
      if (danger != null && danger != level) dots.add((hazard!, danger));
      samples.add((
        x: x,
        end: stop,
        level: level,
        dashed: predicted > scored / 2,
        y: y,
      ));
    }
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      final y = s.y;
      final color = routeSignalColor(s.level, pal);
      if (y > 90) {
        canvas.drawLine(
          Offset(s.x, y),
          Offset(s.end, y),
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = color,
        );
        continue;
      }
      double edge(int j) => j < 0 || j >= samples.length || samples[j].y > 90
          ? y
          : (samples[j].y + y) / 2;
      final bend = math.min(4.0, (s.end - s.x) / 2);
      final path = Path()
        ..moveTo(s.x, edge(i - 1))
        ..quadraticBezierTo(s.x + bend * .5, y, s.x + bend, y)
        ..lineTo(s.end - bend, y)
        ..quadraticBezierTo(s.end - bend * .5, y, s.end, edge(i + 1));
      final fill = Path.from(path)
        ..lineTo(s.end, 98)
        ..lineTo(s.x, 98)
        ..close();
      canvas.drawPath(
        fill,
        paint
          ..style = PaintingStyle.fill
          ..color = pal.route.withValues(alpha: .07),
      );
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..color = color;
      if (s.dashed) {
        for (final metric in path.computeMetrics()) {
          for (double a = 0; a < metric.length; a += 8) {
            canvas.drawPath(
              metric.extractPath(a, math.min(a + 4, metric.length)),
              paint,
            );
          }
        }
      } else {
        canvas.drawPath(path, paint);
      }
    }
    paint.style = PaintingStyle.fill;
    for (final (x, level) in dots) {
      canvas.drawCircle(
        Offset(x, height(level)),
        2,
        paint..color = routeSignalColor(level, pal),
      );
    }
    final x = ((fraction - start) / extent * size.width).clamp(0.0, size.width);
    canvas.drawLine(
      Offset(x, 5),
      Offset(x, 115),
      paint
        ..color = pal.text
        ..strokeWidth = 1.4,
    );
    final marker = Offset(x, height(selected));
    canvas.drawCircle(marker, 6, paint..color = pal.surface);
    canvas.drawCircle(
      marker,
      4,
      paint..color = routeSignalColor(selected, pal),
    );
  }

  @override
  bool shouldRepaint(_Profile old) =>
      old.spans != spans ||
      old.pal != pal ||
      old.fraction != fraction ||
      old.start != start ||
      old.extent != extent;
}
