// Signal from the coverage v1 database (supabase/.../signal_coverage.sql).
// ONE CANDIDATE APPROACH, switched off unless the app is built with
//
//     --dart-define=SIGNAL_SOURCE=coverage
//
// It answers from map squares fetched for the trip's routes. A square with
// no data falls back to the provider it wraps (today's mock), so the app
// never shows "no signal" just because nobody has measured there yet.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../backend/backend.dart' show supabaseProvider;
import '../core/models.dart';
import '../core/region.dart';
import 'signal_provider.dart';

const signalSource = String.fromEnvironment('SIGNAL_SOURCE');
bool get coverageEnabled => signalSource == 'coverage';

const _base32 = '0123456789bcdefghjkmnpqrstuvwxyz';

/// Standard geohash, the same squares PostGIS's ST_GeoHash makes.
String geohash(LatLng p, {int length = 6}) {
  var latLo = -90.0, latHi = 90.0, lngLo = -180.0, lngHi = 180.0;
  final out = StringBuffer();
  var bit = 0, ch = 0;
  var even = true;
  while (out.length < length) {
    if (even) {
      final mid = (lngLo + lngHi) / 2;
      if (p.longitude >= mid) {
        ch |= 1 << (4 - bit);
        lngLo = mid;
      } else {
        lngHi = mid;
      }
    } else {
      final mid = (latLo + latHi) / 2;
      if (p.latitude >= mid) {
        ch |= 1 << (4 - bit);
        latLo = mid;
      } else {
        latHi = mid;
      }
    }
    even = !even;
    if (bit < 4) {
      bit++;
    } else {
      out.write(_base32[ch]);
      bit = 0;
      ch = 0;
    }
  }
  return out.toString();
}

/// What one square says for one network family.
class CoverageReading {
  const CoverageReading(this.level, this.confidence);
  final SignalLevel level;
  final double confidence;
}

/// Squares fetched so far: cell -> family -> reading.
class CoverageCache {
  final _cells = <String, Map<String, CoverageReading>>{};
  final _asked = <String>{};

  CoverageReading? at(LatLng p, String family) => _cells[geohash(p)]?[family];

  /// Cells not asked about yet among [points].
  bool isNew(String cell) => !_asked.contains(cell);

  void markAsked(Iterable<String> cells) => _asked.addAll(cells);

  void put(String cell, String family, CoverageReading r) =>
      (_cells[cell] ??= {})[family] = r;

  int get size => _cells.length;
}

/// Readings come back per point index; this turns rows into the cache.
void fillCache(CoverageCache cache, List<LatLng> points, List<dynamic> rows) {
  for (final r in rows.cast<Map>()) {
    final i = (r['idx'] as num).toInt();
    if (i < 0 || i >= points.length) continue;
    cache.put(
      geohash(points[i]),
      r['family'] as String,
      CoverageReading(
        r['level'] as String,
        (r['confidence'] as num).toDouble(),
      ),
    );
  }
}

/// One point per square along [route], squares not asked about yet only.
List<LatLng> newSquaresAlong(List<LatLng> route, CoverageCache cache) {
  const d = Distance();
  final out = <LatLng>[];
  final seen = <String>{};
  void consider(LatLng p) {
    final c = geohash(p);
    if (cache.isNew(c) && seen.add(c)) out.add(p);
  }

  for (var i = 0; i < route.length; i++) {
    consider(route[i]);
    if (i == 0) continue;
    // Squares are ~600 m tall: sample every 300 m so none is skipped.
    final a = route[i - 1], b = route[i];
    final steps = (d(a, b) / 300).floor();
    for (var s = 1; s < steps; s++) {
      final t = s / steps;
      consider(
        LatLng(
          a.latitude + (b.latitude - a.latitude) * t,
          a.longitude + (b.longitude - a.longitude) * t,
        ),
      );
    }
  }
  return out;
}

class CoverageSignalProvider implements SignalProvider {
  CoverageSignalProvider(this.cache, this.fallback);

  final CoverageCache cache;
  final SignalProvider fallback;

  @override
  SignalLevel levelAt(LatLng point, String op) =>
      cache.at(point, op)?.level ?? fallback.levelAt(point, op);

  /// How sure the coverage data is here (0 when it has nothing).
  double confidenceAt(LatLng point, String op) =>
      cache.at(point, op)?.confidence ?? 0;

  @override
  Map<String, SignalLevel> levelsAt(LatLng point) => {
    for (final op in currentRegion().operatorIds) op: levelAt(point, op),
  };

  @override
  List<SignalLevel> alongRoute(JourneyRoute route, String op) {
    final from = fallback.alongRoute(route, op);
    if (route.points.length < 2 || route.segments.isEmpty) return from;
    // Each stretch takes the level at its middle, when we have data there.
    final total = route.segments.fold<double>(0, (a, s) => a + s.km);
    var run = 0.0;
    return [
      for (var i = 0; i < route.segments.length; i++)
        () {
          final mid = (run + route.segments[i].km / 2) / math.max(total, 1e-9);
          run += route.segments[i].km;
          final idx = (mid * (route.points.length - 1)).round();
          return cache.at(route.points[idx], op)?.level ?? from[i];
        }(),
    ];
  }
}

/// Asks the database for squares along routes, a few hundred at a time.
class CoverageFetcher {
  CoverageFetcher(this._rpc, this.cache);

  final Future<dynamic> Function(String fn, Map<String, dynamic> params) _rpc;
  final CoverageCache cache;

  /// Returns true if anything new arrived.
  Future<bool> fetchAlong(List<LatLng> route) async {
    final pts = newSquaresAlong(route, cache);
    if (pts.isEmpty) return false;
    var got = false;
    for (var i = 0; i < pts.length; i += 500) {
      final chunk = pts.sublist(i, math.min(i + 500, pts.length));
      final rows = await _rpc('coverage_along', {
        'route': [
          for (final p in chunk) [p.latitude, p.longitude],
        ],
      });
      cache.markAsked(chunk.map(geohash));
      if (rows is List && rows.isNotEmpty) {
        fillCache(cache, chunk, rows);
        got = true;
      }
    }
    return got;
  }
}

/// Rounds a position to about 100 m before a reading leaves the phone.
LatLng blurForUpload(LatLng p) => LatLng(
  (p.latitude * 1000).roundToDouble() / 1000,
  (p.longitude * 1000).roundToDouble() / 1000,
);

/// Bumped whenever new squares arrive, so screens redraw.
final coverageVersionProvider = NotifierProvider<CoverageVersion, int>(
  CoverageVersion.new,
);

class CoverageVersion extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

final coverageCacheProvider = Provider<CoverageCache>((ref) => CoverageCache());

/// Null unless SIGNAL_SOURCE=coverage and there's a backend.
final coverageFetcherProvider = Provider<CoverageFetcher?>((ref) {
  if (!coverageEnabled) return null;
  final db = ref.watch(supabaseProvider);
  if (db == null) return null;
  return CoverageFetcher(
    (fn, p) => db.rpc(fn, params: p),
    ref.watch(coverageCacheProvider),
  );
});

/// Fetches squares along [routes] and calls [onNew] if anything came in.
/// Errors (no signal, for instance) are ignored: the fallback keeps
/// answering.
Future<void> prefetchCoverage(
  CoverageFetcher fetcher,
  Iterable<List<LatLng>> routes,
  void Function() onNew,
) async {
  var got = false;
  for (final r in routes) {
    try {
      got = await fetcher.fetchAlong(r) || got;
    } on Object {
      // Keep going with what we have.
    }
  }
  if (got) onNew();
}
