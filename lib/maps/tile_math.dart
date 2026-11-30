import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// One square of the web map at zoom [z]. Zoom 0 is the whole world in one
/// tile; every zoom level splits each tile into four. At zoom 14 a tile is
/// about 2.4 km wide at the equator (less towards the poles).
typedef TileKey = ({int z, int x, int y});

/// The furthest north or south a web map goes (the Mercator cut-off).
const maxMapLatitude = 85.05112878;

/// Column of the tile holding [longitude] at zoom [z].
int tileX(double longitude, int z) {
  final n = 1 << z;
  final x = ((longitude + 180) / 360 * n).floor();
  // Wrap round the antimeridian (180° is the same line as -180°).
  return ((x % n) + n) % n;
}

/// Row of the tile holding [latitude] at zoom [z]. Row 0 is the top (north).
int tileY(double latitude, int z) {
  final n = 1 << z;
  final lat = latitude.clamp(-maxMapLatitude, maxMapLatitude) * math.pi / 180;
  final y =
      ((1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * n)
          .floor();
  return y.clamp(0, n - 1);
}

/// The tile holding [point] at zoom [z].
TileKey tileAt(LatLng point, int z) =>
    (z: z, x: tileX(point.longitude, z), y: tileY(point.latitude, z));

/// Every tile from [minZoom] to [maxZoom] that lies within [corridorKm] of the
/// [route] line. This is what a phone needs to show the map along a trip with
/// no signal: the road itself plus a band either side for context and detours.
///
/// The result is sorted by zoom, then row, then column.
List<TileKey> corridorTiles(
  List<LatLng> route, {
  double corridorKm = 5,
  int minZoom = 0,
  int maxZoom = 14,
}) {
  if (route.isEmpty) return const [];
  assert(minZoom >= 0 && maxZoom <= 20 && minZoom <= maxZoom);
  final km = corridorKm.clamp(0.1, 100.0);

  // Points along the route, never more than about half the corridor apart, so
  // the boxes drawn round them overlap and leave no gaps.
  final stepKm = math.max(0.2, km / 2);
  final samples = densify(route, stepKm * 1000);

  final seen = <TileKey>{};
  for (var z = minZoom; z <= maxZoom; z++) {
    final n = 1 << z;
    for (final p in samples) {
      final dLat = km / 111.32;
      final cosLat = math.cos(p.latitude * math.pi / 180).abs();
      final dLng = cosLat < 0.01 ? 180.0 : km / (111.32 * cosLat);
      final top = tileY(p.latitude + dLat, z);
      final bottom = tileY(p.latitude - dLat, z);
      final spanX = math.min(
        n,
        _columnsBetween(p.longitude - dLng, p.longitude + dLng, z),
      );
      final left = tileX(p.longitude - dLng, z);
      for (var y = top; y <= bottom; y++) {
        for (var i = 0; i < spanX; i++) {
          seen.add((z: z, x: (left + i) % n, y: y));
        }
      }
    }
  }
  final tiles = seen.toList()
    ..sort((a, b) {
      if (a.z != b.z) return a.z.compareTo(b.z);
      if (a.y != b.y) return a.y.compareTo(b.y);
      return a.x.compareTo(b.x);
    });
  return tiles;
}

int _columnsBetween(double west, double east, int z) {
  final n = 1 << z;
  final a = ((west + 180) / 360 * n).floor();
  final b = ((east + 180) / 360 * n).floor();
  return b - a + 1;
}

/// The [line] with extra points added so no two neighbours are more than
/// [maxGapMeters] apart. Straight-line interpolation is fine at this scale.
List<LatLng> densify(List<LatLng> line, double maxGapMeters) {
  if (line.length < 2) return List.of(line);
  const distance = Distance();
  final out = <LatLng>[line.first];
  for (var i = 1; i < line.length; i++) {
    final a = line[i - 1];
    final b = line[i];
    final gap = distance(a, b);
    final steps = math.max(1, (gap / maxGapMeters).ceil());
    var dLng = b.longitude - a.longitude;
    // Take the short way round across the antimeridian.
    if (dLng > 180) dLng -= 360;
    if (dLng < -180) dLng += 360;
    for (var s = 1; s <= steps; s++) {
      final t = s / steps;
      var lng = a.longitude + dLng * t;
      if (lng > 180) lng -= 360;
      if (lng < -180) lng += 360;
      out.add(LatLng(a.latitude + (b.latitude - a.latitude) * t, lng));
    }
  }
  return out;
}
