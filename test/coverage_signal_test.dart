import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/signal/coverage_signal_provider.dart';
import 'package:signalsafe/signal/signal_provider.dart';

class Always implements SignalProvider {
  Always(this.level);
  final String level;
  @override
  String levelAt(LatLng p, String op) => level;
  @override
  Map<String, String> levelsAt(LatLng p) => {};
  @override
  List<String> alongRoute(JourneyRoute r, String op) => [
    for (final _ in r.segments) level,
  ];
}

JourneyRoute route(List<LatLng> pts, List<double> kms) => JourneyRoute(
  id: 'r',
  name: 'r',
  via: '',
  distanceKm: kms.fold(0, (a, b) => a + b),
  durationMin: 60,
  connectivityScore: 50,
  recommended: false,
  outlook: '',
  points: pts,
  segments: [
    for (final k in kms)
      RouteSegment(label: '', km: k, min: 10, levels: const {'all': 'good'}),
  ],
  stats: const {},
);

void main() {
  test('geohash matches the standard (and PostGIS) squares', () {
    expect(
      geohash(const LatLng(57.64911, 10.40744), length: 11),
      'u4pruydqqvj',
    );
    expect(geohash(const LatLng(16.0726, 78.8681)), hasLength(6));
    expect(geohash(const LatLng(-33.8568, 151.2153), length: 5), 'r3gx2');
  });

  test('known squares answer; unknown ones fall back, never "none"', () {
    final cache = CoverageCache();
    const a = LatLng(15.2, 78.3);
    fillCache(
      cache,
      const [a],
      [
        {
          'idx': 0,
          'family': 'jio',
          'level': 'weak',
          'score': 0.3,
          'confidence': 0.9,
        },
        {
          'idx': 7,
          'family': 'jio',
          'level': 'good',
          'score': 1,
          'confidence': 1,
        },
      ],
    );
    final p = CoverageSignalProvider(cache, Always('moderate'));
    expect(p.levelAt(a, 'jio'), 'weak');
    expect(p.confidenceAt(a, 'jio'), 0.9);
    expect(p.levelAt(a, 'airtel'), 'moderate');
    expect(p.levelAt(const LatLng(10, 10), 'jio'), 'moderate');
    expect(p.confidenceAt(const LatLng(10, 10), 'jio'), 0);
  });

  test('route stretches take the level at their middle when known', () {
    final cache = CoverageCache();
    final pts = [for (var i = 0; i <= 10; i++) LatLng(16 + i * 0.05, 78.5)];
    fillCache(
      cache,
      [pts[8]],
      [
        {
          'idx': 0,
          'family': 'jio',
          'level': 'none',
          'score': 0,
          'confidence': 0.7,
        },
      ],
    );
    final p = CoverageSignalProvider(cache, Always('good'));
    // Two equal stretches: middles at 25% (point 2-3) and 75% (point 8).
    expect(p.alongRoute(route(pts, [30, 30]), 'jio'), ['good', 'none']);
  });

  test('every square along a road is asked about once', () async {
    final cache = CoverageCache();
    final road = [const LatLng(16.0, 78.5), const LatLng(16.2, 78.5)];
    final pts = newSquaresAlong(road, cache);
    final cells = pts.map(geohash).toSet();
    expect(cells.length, pts.length);
    // ~22 km north-south over ~0.6 km squares.
    expect(cells.length, inInclusiveRange(30, 45));

    final calls = <int>[];
    final fetcher = CoverageFetcher((fn, params) async {
      final route = params['route'] as List;
      calls.add(route.length);
      return [
        {
          'idx': 0,
          'family': 'jio',
          'level': 'good',
          'score': 0.9,
          'confidence': 0.5,
        },
      ];
    }, cache);
    expect(await fetcher.fetchAlong(road), isTrue);
    expect(await fetcher.fetchAlong(road), isFalse);
    expect(calls, hasLength(1));
    expect(cache.at(road.first, 'jio')?.level, 'good');
  });

  test('a fetch that fails changes nothing and is retried later', () async {
    final cache = CoverageCache();
    var fail = true;
    var bumped = 0;
    final fetcher = CoverageFetcher((fn, params) async {
      if (fail) throw Exception('no signal');
      return const [];
    }, cache);
    final road = [const LatLng(16.0, 78.5), const LatLng(16.01, 78.5)];
    await prefetchCoverage(fetcher, [road], () => bumped++);
    expect(bumped, 0);
    expect(newSquaresAlong(road, cache), isNotEmpty);
    fail = false;
    await prefetchCoverage(fetcher, [road], () => bumped++);
    expect(newSquaresAlong(road, cache), isEmpty);
  });

  test('readings are blurred to about 100 m before upload', () {
    final b = blurForUpload(const LatLng(16.072649, 78.868149));
    expect(b.latitude, 16.073);
    expect(b.longitude, 78.868);
  });

  test('off unless built with SIGNAL_SOURCE=coverage', () {
    expect(coverageEnabled, isFalse);
  });
}
