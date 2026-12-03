import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'models.dart';

const distance = Distance();

LatLng pointAlong(List<LatLng> points, double t) {
  if (points.isEmpty) return const LatLng(0, 0);
  if (points.length == 1) return points.first;
  final clamped = t.clamp(0.0, 1.0);
  final scaled = clamped * (points.length - 1);
  final index = scaled.floor().clamp(0, points.length - 2);
  final local = scaled - index;
  final a = points[index];
  final b = points[index + 1];
  return LatLng(
    a.latitude + (b.latitude - a.latitude) * local,
    a.longitude + (b.longitude - a.longitude) * local,
  );
}

List<List<LatLng>> splitByWeight(List<LatLng> points, List<double> weights) {
  if (points.length < 2 || weights.isEmpty) return [points];
  final total = weights.fold<double>(0, (sum, w) => sum + w);
  if (total <= 0) return [points];
  final slices = <List<LatLng>>[];
  var start = 0;
  for (var i = 0; i < weights.length; i++) {
    final isLast = i == weights.length - 1;
    var end = isLast
        ? points.length - 1
        : (start + (weights[i] / total) * (points.length - 1)).round();
    end = end.clamp(start + 1, points.length - 1);
    slices.add(points.sublist(start, end + 1));
    start = end;
  }
  return slices;
}

int segmentIndex(JourneyRoute route, double progress) {
  if (route.segments.isEmpty) return 0;
  return (progress * route.segments.length).floor().clamp(
    0,
    route.segments.length - 1,
  );
}

RouteSegment? nextGap(JourneyRoute route, String operator, double progress) {
  final start = segmentIndex(route, progress);
  for (var i = start; i < route.segments.length; i++) {
    final level = route.segments[i].levelFor(operator);
    if (level == 'none' || level == 'weak') return route.segments[i];
  }
  return null;
}

Place? nextRecovery(List<Place> places, LatLng here, LatLng destination) {
  final recoveries = places.where((p) => p.category == 'recovery').toList();
  if (recoveries.isEmpty) return null;
  final remaining = distance(here, destination);
  final ahead = recoveries.where((p) {
    return distance(p.point, destination) < remaining - 400;
  }).toList();
  final pool = ahead.isEmpty ? recoveries : ahead;
  pool.sort(
    (a, b) => distance(here, a.point).compareTo(distance(here, b.point)),
  );
  return pool.first;
}

String agoLabel(int minutes) {
  if (minutes < 60) return '$minutes min ago';
  final hours = minutes ~/ 60;
  if (hours < 24) return '${hours}h ago';
  return '${hours ~/ 24}d ago';
}

/// "Near Mannanur" for a point: the closest named place in the catalog.
/// Stands in for reverse geocoding until the backend does it.
String nearLabel(List<Place> places, LatLng p) {
  if (places.isEmpty) return 'Nearby';
  Place best = places.first;
  var bestM = double.infinity;
  for (final place in places) {
    // "Near Your location" says nothing: name a real place.
    if (place.category == 'origin' && place.name == 'Your location') continue;
    final m = distance(place.point, p);
    if (m < bestM) {
      bestM = m;
      best = place;
    }
  }
  final name = best.name
      .split(',')
      .first
      .replaceAll(RegExp(r' recovery$'), '')
      .trim();
  return 'Near $name';
}

/// Where each route's time bubble should sit: the point along it that is
/// farthest from every other route, so bubbles land where routes split
/// apart instead of stacking on top of each other. [east] says which side of
/// the line points away from the other routes, so the bubble can sit there.
List<({LatLng point, bool east})> bubbleAnchors(List<List<LatLng>> routes) {
  final out = <({LatLng point, bool east})>[];
  for (var i = 0; i < routes.length; i++) {
    final r = routes[i];
    if (r.isEmpty) {
      out.add((point: const LatLng(0, 0), east: true));
      continue;
    }
    final others = [
      for (var j = 0; j < routes.length; j++)
        if (j != i)
          for (var k = 0; k <= 40; k++) pointAlong(routes[j], k / 40),
    ];
    if (others.isEmpty) {
      out.add((point: pointAlong(r, 0.5), east: true));
      continue;
    }
    var best = pointAlong(r, 0.5);
    var bestD = -1.0;
    var nearest = others.first;
    // Middle stretch only: the ends of every route meet at the same places.
    for (var f = 0.25; f <= 0.751; f += 0.025) {
      final p = pointAlong(r, f);
      var d = double.infinity;
      var q = others.first;
      for (final o in others) {
        final dx =
            (o.longitude - p.longitude) * math.cos(p.latitude * math.pi / 180);
        final dy = o.latitude - p.latitude;
        final dd = dx * dx + dy * dy;
        if (dd < d) {
          d = dd;
          q = o;
        }
      }
      // Earlier bubbles count as obstacles too.
      for (final b in out) {
        final dx =
            (b.point.longitude - p.longitude) *
            math.cos(p.latitude * math.pi / 180);
        final dy = b.point.latitude - p.latitude;
        d = math.min(d, (dx * dx + dy * dy) * 0.5);
      }
      if (d > bestD) {
        bestD = d;
        best = p;
        nearest = q;
      }
    }
    out.add((point: best, east: best.longitude >= nearest.longitude));
  }
  return out;
}
