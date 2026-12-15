// The one door the app reads signal through.
//
// How signal gets worked out (rules, tower data, crowdsourced readings, or a
// mix) is still being decided. Screens and the backend only ever ask this
// interface, so whichever approach wins replaces [MockSignalProvider] and
// nothing else has to change.
//
// Rule for new code: never read signal levels straight from the catalog in
// a widget; add a method here instead.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../backend/backend_config.dart' show showTestTools;
import '../core/models.dart';
import '../core/region.dart';
import '../core/session.dart';
import 'coverage_signal_provider.dart';

/// Strength words used everywhere: 'good', 'moderate', 'weak', 'none'.
typedef SignalLevel = String;

abstract interface class SignalProvider {
  /// How strong [op] is at [point] right now.
  SignalLevel levelAt(LatLng point, String op);

  /// Every network's strength at [point], keyed by operator id.
  Map<String, SignalLevel> levelsAt(LatLng point);

  /// Strength on each stretch of [route] for [op], in driving order.
  List<SignalLevel> alongRoute(JourneyRoute route, String op);
}

/// Today's behaviour, from the bundled mock catalog: a point takes the
/// level of the closest stretch of any bundled route; stretches are the
/// route's segments.
class MockSignalProvider implements SignalProvider {
  MockSignalProvider(this._session);

  final Session _session;

  // Temporary route preview for development only. Keep this separate from
  // real measurements, the map renderer and the backend.
  static const previewRoutes = showTestTools;
  SignalLevel previewLevel(int stretch, int count, int carrier) {
    const profiles = [
      'ggggmmwnwmggmmgg',
      'ggmmwwmmgggmnwgg',
      'gmmnggggmwwwmggg',
      'ggwwmgggmnnmggmg',
    ];
    final profile = profiles[carrier % profiles.length];
    final index = (stretch * profile.length ~/ count).clamp(0,profile.length-1);
    return switch (profile[index]) {
      'g' => 'good',
      'm' => 'moderate',
      'w' => 'weak',
      _ => 'none',
    };
  }


  static const _distance = Distance();

  @override
  SignalLevel levelAt(LatLng point, String op) {
    JourneyRoute? bestRoute;
    var bestIndex = 0;
    var bestM = double.infinity;
    for (final r in _session.catalog.routes) {
      for (var i = 0; i < r.points.length; i++) {
        final m = _distance(point, r.points[i]);
        if (m < bestM) {
          bestM = m;
          bestRoute = r;
          bestIndex = i;
        }
      }
    }
    final r = bestRoute;
    if (r == null || r.segments.isEmpty || r.points.length < 2) {
      return _session.route.segments.first.levelFor(op);
    }
    // Where along the route that point sits, matched to the stretch that
    // covers the same share of the route's length.
    final t = bestIndex / (r.points.length - 1);
    final total = r.segments.fold<double>(0, (a, s) => a + s.km);
    var run = 0.0;
    for (final s in r.segments) {
      run += s.km;
      if (total == 0 || run / total >= t) return s.levelFor(op);
    }
    return r.segments.last.levelFor(op);
  }

  @override
  Map<String, SignalLevel> levelsAt(LatLng point) => {
    for (final op in currentRegion().operatorIds) op: levelAt(point, op),
  };

  @override
  List<SignalLevel> alongRoute(JourneyRoute route, String op) => [
    for (final s in route.segments) s.levelFor(op),
  ];
}

/// Null until the session (mock catalog) has loaded.
final signalProvider = Provider<SignalProvider?>((ref) {
  final session = ref.watch(sessionProvider);
  if (session == null) return null;
  final mock = MockSignalProvider(session);
  // Candidate approach, only with --dart-define=SIGNAL_SOURCE=coverage.
  final fetcher = ref.watch(coverageFetcherProvider);
  if (fetcher == null) return mock;
  ref.watch(coverageVersionProvider);
  final bump = ref.read(coverageVersionProvider.notifier).bump;
  unawaited(
    prefetchCoverage(fetcher, [
      for (final r in session.catalog.routes) r.points,
    ], bump),
  );
  return CoverageSignalProvider(ref.read(coverageCacheProvider), mock);
});
