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
}) {
  if (route.points.length < 2 || progress <= 0) return [];
  final slices = splitByWeight(route.points, [
    for (final s in route.segments) s.km,
  ]);
  final casing = <LatLng>[];
  final lines = <MapLine>[];
  for (var i = 0; i < slices.length; i++) {
    final visible = progress * slices.length - i;
    if (visible <= 0) break;
    final points = trimPolyline(slices[i], visible);
    final level = route.segments.isEmpty
        ? null
        : route.segments[i].levels[operator];
    casing.addAll(i == 0 ? points : points.skip(1));
    lines.add(
      MapLine(
        points: points,
        color: routeSignalColor(level ?? 'unknown', palette),
        width: 7,
        dashed: level == 'none',
      ),
    );
  }
  return [MapLine(points: casing, color: palette.surface, width: 10), ...lines];
}
