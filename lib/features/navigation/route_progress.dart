import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../../core/models.dart';

/// Project a foreground fix onto the route. Distance along the line and
/// position in the point array differ when bends have denser geometry.
class RouteProgress {
  const RouteProgress(this.fraction, this.pointFraction, this.offsetMeters);

  final double fraction;
  final double pointFraction;
  final double offsetMeters;

  static RouteProgress? locate(List<LatLng> points, LatLng fix) {
    const metersPerDegree = 111195.0;
    final horizontal = math.cos(fix.latitudeInRad) * metersPerDegree;
    var best = double.infinity;
    var covered = 0.0;
    var along = 0.0;
    var position = 0.0;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final x = (a.longitude - fix.longitude) * horizontal;
      final y = (a.latitude - fix.latitude) * metersPerDegree;
      final dx = (b.longitude - a.longitude) * horizontal;
      final dy = (b.latitude - a.latitude) * metersPerDegree;
      final squared = dx * dx + dy * dy;
      if (squared == 0) continue;
      final t = (-(x * dx + y * dy) / squared).clamp(0.0, 1.0);
      final px = x + t * dx, py = y + t * dy;
      final error = px * px + py * py;
      final length = math.sqrt(squared);
      if (error < best) {
        best = error;
        along = covered + t * length;
        position = (i - 1 + t) / (points.length - 1);
      }
      covered += length;
    }
    if (covered == 0) return null;
    return RouteProgress(along / covered, position, math.sqrt(best));
  }
}

/// Require two distinct, recent on-route fixes near the end. A parallel
/// road, an early pass by the destination or a single jump cannot end Drive.
class ArrivalGate {
  DateTime? _first;
  void reset() => _first = null;

  bool reached({required DateTime time, required double remainingMeters,
      required double endMeters, required double accuracy, required bool onRoute}) {
    if (!onRoute || accuracy > 25 || remainingMeters > 35 || endMeters > 35) {
      reset();
      return false;
    }
    final elapsed = time.difference(_first ?? time);
    if (_first == null || elapsed.isNegative || elapsed.inSeconds > 15) {
      _first = time;
      return false;
    }
    return elapsed >= const Duration(seconds: 2);
  }
}

/// Each step describes the maneuver at its start and distance until the
/// following maneuver. Never use the number of signal samples as a turn index.
({int index, double km}) upcomingTurn(JourneyRoute route, double progress) {
  final steps = route.maneuvers;
  final driven = progress * route.distanceKm;
  if (steps.isEmpty || driven < .015) return (index: 0, km: 0.0);
  var km = 0.0;
  for (var i = 0; i < steps.length - 1; i++) {
    km += steps[i].km;
    if (km > driven) return (index: i + 1, km: km - driven);
  }
  return (index: steps.length - 1, km: 0.0);
}
