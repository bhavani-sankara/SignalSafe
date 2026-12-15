import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';

/// Signed shortest turn, including across north.
double headingDelta(double from, double to) => (to - from + 180) % 360 - 180;

/// Look ahead in metres, not vertices. A road may have several samples
/// within a metre on a bend and none for kilometres on a straight.
double? roadBearing(List<LatLng> points, double fraction) {
  if (points.length < 2) return null;
  final start = pointAlong(points, fraction);
  final index = (fraction * (points.length - 1)).floor();
  LatLng? end;
  for (var i = index + 1; i < points.length; i++) {
    final metres = distance(start, points[i]);
    if (metres > 1) end = points[i];
    if (metres >= 15) break;
  }
  if (end == null) return null;
  return distance.bearing(start, end) % 360;
}

/// Course over ground is useful while moving. A stationary phone can
/// report arbitrary headings, including zero when no course is available.
class DriveHeading {
  double? degrees;
  LatLng? _anchor;

  void loseFix() => _anchor = null;

  void update({
    required LatLng point,
    required double speed,
    required double course,
    required double uncertainty,
    required double accuracy,
    required double? road,
  }) {
    final previous = _anchor;
    final displaced =
        previous != null &&
        distance(previous, point) >= math.max(7, accuracy * 1.4);
    if (previous == null || displaced) _anchor = point;
    final moving = speed.isFinite && speed >= 0 ? speed >= 1.5 : displaced;
    if (!moving && degrees != null) return;
    final usable =
        moving &&
        course.isFinite &&
        course >= 0 &&
        course < 360 &&
        uncertainty.isFinite &&
        uncertainty > 0 &&
        uncertainty <= 35;
    final target = usable
        ? course
        : displaced && moving
        ? distance.bearing(previous, point) % 360
        : road;
    if (target == null) return;
    final old = degrees;
    if (old == null) {
      degrees = target;
      return;
    }
    final delta = headingDelta(old, target);
    if (delta.abs() < 2) return;
    // Keep small GPS fluctuations quiet, but catch real turns promptly.
    degrees = (old + delta * (delta.abs() > 30 ? .85 : .5)) % 360;
  }
}

double driveZoom(int? speedKmh, double? turnKm) {
  final speed = (speedKmh ?? 25).clamp(0, 110);
  final cruising = 17.0 - speed * .022;
  if (turnKm == null || turnKm <= 0) return cruising;
  final approach = (1 - turnKm / .45).clamp(0.0, 1.0);
  return cruising + (17.6 - cruising) * approach;
}
