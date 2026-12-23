import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';
import '../../core/models.dart';
import '../../maps/app_map.dart';
import '../../theme/app_theme.dart';
import '../../widgets/map_motion.dart';

Color routeSignalColor(String level, SignalPalette palette) {
  final dark = palette == SignalPalette.dark;
  return switch (level) {
    // Operator claims alone leave strength unknown, so use the grey fallback.
    'good' => dark ? const Color(0xFF50CF91) : const Color(0xFF13864E),
    'moderate' => dark ? const Color(0xFFFFD861) : const Color(0xFFEDB500),
    'weak' => dark ? const Color(0xFFFF9945) : const Color(0xFFF36B13),
    'none' => dark ? const Color(0xFFFF636A) : const Color(0xFFD32635),
    _ => dark ? const Color(0xFFADB6C2) : const Color(0xFF747F90),
  };
}

/// Directions and Drive share the same operator, geometry and line style.
List<MapLine> signalRouteLines(
  JourneyRoute route,
  String operator,
  SignalPalette palette, {
  double progress = 1,
  double? zoom,
}) {
  if (route.points.length < 2 || progress <= 0) return [];
  final parts = <({double km, String level, bool predicted})>[];
  // MapLibre uses 512 logical pixels per tile. At overview scales, choose
  // the dominant style by road distance in roughly 7-pixel windows.
  final kmPerPixel =
      40075 *
      math.cos(route.points.first.latitude * math.pi / 180) /
      (512 * math.pow(2, zoom ?? 20));
  final window = zoom == null || zoom >= 12 ? 0.0 : 7 * kmPerPixel;
  final weights = <(String, bool), double>{};
  var length = 0.0;
  void flush() {
    if (weights.isEmpty) return;
    final style = weights.entries
        .reduce((a, b) => a.value >= b.value ? a : b)
        .key;
    final merge =
        zoom != null &&
        parts.isNotEmpty &&
        parts.last.level == style.$1 &&
        parts.last.predicted == style.$2;
    final km = length + (merge ? parts.removeLast().km : 0);
    parts.add((km: km, level: style.$1, predicted: style.$2));
    weights.clear();
    length = 0;
  }

  for (final segment in route.segments) {
    if (segment.km <= 0) continue;
    final level = segment.levels[operator] ?? 'unknown';
    final style = (level, segment.estimateAccuracy.containsKey(operator));
    // Never merge measured and predicted stretches at overview zoom.
    if (weights.isNotEmpty && weights.keys.first.$2 != style.$2) flush();
    // Preserve exact hazard boundaries, even for a very short outage.
    final isolate = level == 'weak' || level == 'none' || segment.km >= window;
    if (isolate) flush();
    weights[style] = (weights[style] ?? 0) + segment.km;
    length += segment.km;
    if (isolate || length >= window) flush();
  }
  flush();
  if (parts.isEmpty) parts.add((km: 1, level: 'unknown', predicted: false));
  final slices = splitByWeight(route.points, [for (final p in parts) p.km]);
  final casing = <LatLng>[];
  final lines = <MapLine>[];
  final hazards = <MapLine>[];
  var remaining = parts.fold<double>(0, (n, p) => n + p.km) * progress;
  for (var i = 0; i < slices.length && remaining > 0; i++) {
    final part = parts[i];
    final points = progress >= 1 || remaining >= part.km
        ? slices[i]
        : trimPolyline(slices[i], remaining / part.km);
    remaining -= part.km;
    casing.addAll(i == 0 ? points : points.skip(1));
    final alert = part.level == 'weak' || part.level == 'none';
    final line = MapLine(
      points: points,
      color: routeSignalColor(part.level, palette),
      width: 7,
      dashed: part.predicted,
    );
    if (alert && zoom != null) {
      hazards.add(line);
    } else {
      lines.add(line);
    }
  }
  return [
    MapLine(points: casing, color: palette.surface, width: 10),
    ...lines,
    ...hazards,
  ];
}
