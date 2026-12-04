import 'package:latlong2/latlong.dart';

// Camera glides live in AppMapController (lib/maps/app_map.dart): MapLibre
// animates the camera natively, so there's no per-frame tween here anymore.

/// The first [t] (0–1) of a polyline, measured by point count with the last
/// point interpolated, so a route can "draw itself" along the road.
List<LatLng> trimPolyline(List<LatLng> points, double t) {
  if (t >= 1 || points.length < 2) return points;
  if (t <= 0) return [points.first, points.first];
  final scaled = t * (points.length - 1);
  final i = scaled.floor();
  final f = scaled - i;
  final a = points[i];
  final b = points[(i + 1).clamp(0, points.length - 1)];
  return [
    ...points.take(i + 1),
    LatLng(
      a.latitude + (b.latitude - a.latitude) * f,
      a.longitude + (b.longitude - a.longitude) * f,
    ),
  ];
}
