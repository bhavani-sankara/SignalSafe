import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';

import '../core/models.dart';
import '../core/region.dart';
import 'signal_provider.dart';
import 'published_predictions.dart';
import 'route_demand.dart';
import 'route_evidence.dart';
import 'regional_signal.dart';

/// Offline TRAI observations plus separately identified regional estimates.
class HistoricalSignal implements SignalProvider {
  HistoricalSignal(this.data, {this.forecasts, this.evidence, this.regional});
  final RouteEvidence? evidence;
  final RegionalSignal? regional;
  PublishedPredictions? forecasts;
  final _feed = PredictionFeed();
  bool _cloudEnabled = false;
  ByteData data;
  static const _updates = MethodChannel('signalsafe/history');

  final regions = <int, ByteData>{};
  bool _syncing = false;
  static int region(int grid) =>
      grid ~/ 16000 ~/ 888 * 100 + (grid % 16000 + 28000) ~/ 848;

  void _merge(Object? value) {
    if (value is! Map) return;
    for (final e in value.entries) {
      final id = int.tryParse(e.key.toString());
      final bytes = e.value;
      if (id == null ||
          bytes is! Uint8List ||
          bytes.length < 20 ||
          (bytes.length - 4) % 16 != 0)
        continue;
      final buffer = ByteData.sublistView(bytes);
      if (buffer.getUint32(0) == 0x49445431) regions[id] = buffer;
    }
  }

  Future<void> prepare(Iterable<List<LatLng>> routes) async {
    if (!_cloudEnabled) return _prepareRegions(routes);
    final areas = <int>{};
    for (final path in routes) {
      for (final p in path) {
        final tile = RouteDemand.tile(p);
        if (tile != null) areas.add(RouteEvidence.area(tile));
      }
    }
    await Future.wait([
      if (evidence != null)
        evidence!
            .prepare(areas)
            .timeout(const Duration(seconds: 2), onTimeout: () {}),
      _prepareRegions(routes),
      _feed.refresh().timeout(const Duration(seconds: 2), onTimeout: () {}),
    ]);
    forecasts = _feed.current;
  }

  Set<int> missingAreas(Iterable<List<LatLng>> routes) {
    final gaps = <int>{};
    for (final points in routes) {
      for (final part in portions(points)) {
        final tile = RouteDemand.tile(part.point);
        if (tile == null || gaps.contains(tile)) continue;
        if (operators.any(
          (op) => const {
            'unknown',
            'claimed',
          }.contains(lookup(part.grid, op, null, null, part.point, null, false)),
        ))
          gaps.add(tile);
      }
    }
    return gaps;
  }

  Future<void> _prepareRegions(Iterable<List<LatLng>> routes) async {
    if (!_syncing) return;
    final ids = <int>{};
    for (final points in routes) {
      for (final p in portions(points)) {
        if (p.grid >= 0) ids.add(region(p.grid));
      }
    }
    if (ids.isEmpty) return;
    try {
      final cached = await _updates
          .invokeMethod<Map>('regions', ids.toList())
          .timeout(const Duration(seconds: 2));
      _merge(cached);
      // A slow connection must never prevent routing with offline data.
      if (cached != null) {
        for (var i = 0; i < 15 && !ids.every(regions.containsKey); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    } on TimeoutException catch (_) {
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }

  Future<void> startSync({bool cloud = false}) async {
    if (cloud) {
      _cloudEnabled = true;
      unawaited(_feed.refresh());
    }
    void accept(Object? bytes) {
      if (bytes is! Uint8List ||
          bytes.length < 20 ||
          (bytes.length - 4) % _size != 0)
        return;
      final next = ByteData.sublistView(bytes);
      if (next.getUint32(0) == 0x49445431) data = next;
    }

    _updates.setMethodCallHandler((call) async {
      if (call.method == 'regions') _merge(call.arguments);
      if (call.method == 'changed') accept(call.arguments);
    });
    try {
      accept(await _updates.invokeMethod<Uint8List>('start'));
      _syncing = true;
    } on PlatformException {
      // Keep the bundled snapshot if local storage is unavailable.
    } on MissingPluginException {
      // Platforms without the Android worker use the bundled snapshot.
    }
  }

  static const operators = ['airtel', 'bsnl', 'jio', 'vi'];
  static const _size = 16;
  static Future<HistoricalSignal> load() async {
    final evidence = await RouteEvidence.load();
    final regional = await RegionalSignal.load();
    try {
      final data = await rootBundle.load('assets/history/india.bin');
      if (data.getUint32(0) == 0x49445431 &&
          (data.lengthInBytes - 4) % _size == 0) {
        return HistoricalSignal(data, evidence: evidence, regional: regional);
      }
    } catch (_) {
      // Regional predictions remain usable without the raw snapshot.
    }
    return HistoricalSignal(ByteData(0), evidence: evidence, regional: regional);
  }

  static int cell(LatLng p) {
    if (p.latitude < 5 ||
        p.latitude >= 38 ||
        p.longitude < 67 ||
        p.longitude >= 98)
      return -1;
    return (p.latitude * 444).floor() * 16000 +
        (p.longitude * 424).floor() -
        28000;
  }

  int _offset(ByteData data, int key) {
    var lo = 0, hi = (data.lengthInBytes - 4) ~/ _size - 1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      final off = 4 + mid * _size;
      final n = data.getUint32(off, Endian.little);
      if (n == key) return off;
      if (n < key) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return -1;
  }

  /// Use the strongest measured technology median at this location.
  /// No dBm threshold establishes lack of service.
  String lookup(
    int grid,
    String op, [
    Map<String, int>? counts,
    Map<String, int>? estimates,
    LatLng? point,
    Set<String>? udt,
    bool allowRegional = true,
  ]) {
    final index = operators.indexOf(op);
    if (index < 0 || grid < 0) return 'unknown';
    int? best, predicted;
    var accuracy = 0;
    final local = regions[region(grid)];
    for (int tech = 0; tech < 2; tech++) {
      final key = grid * 8 + 2 * index + tech;
      var source = data;
      var off = _offset(source, key);
      if (local != null) {
        final pos = _offset(local, key);
        if (pos >= 0) {
          final n = local.getUint32(pos + 6, Endian.little);
          if (n == 0) {
            final v = local.getInt16(pos + 4, Endian.little);
            final score = local.getUint16(pos + 10, Endian.little);
            if (score >= 80 &&
                score <= 100 &&
                (predicted == null || v > predicted)) {
              predicted = v;
              accuracy = score;
            }
          } else if (off < 0 || n >= source.getUint32(off + 6, Endian.little)) {
            source = local;
            off = pos;
          }
        }
      }
      if (off < 0) continue;
      final value = source.getInt16(off + 4, Endian.little);
      best = best == null ? value : math.max(best, value);
      if (counts != null) {
        final type = tech == 0 ? '4G' : '5G';
        counts[type] =
            (counts[type] ?? 0) + source.getUint32(off + 6, Endian.little);
        counts['first'] = math.min(
          counts['first'] ?? 65535,
          source.getUint16(off + 10, Endian.little),
        );
        counts['last'] = math.max(
          counts['last'] ?? 0,
          source.getUint16(off + 12, Endian.little),
        );
      }
    }
    final extra = best == null && point != null
        ? evidence?.at(point, index)
        : null;
    if (extra != null && extra.udt != 0) {
      udt?.add(op);
      return RouteEvidence.word(extra.udt);
    }
    if (best == null && predicted != null) {
      estimates?[op] = accuracy;
      best = predicted;
    }
    if (best == null && point != null) {
      final forecast = forecasts?.at(point, op);
      if (forecast != null) {
        estimates?[op] = 0; // Road feed has no per-point accuracy score.
        return forecast;
      }
      if (extra != null && extra.terrain != 0) {
        estimates?[op] = 0;
        return RouteEvidence.word(extra.terrain);
      }
      if (allowRegional && regional != null) {
        estimates?[op] = RouteSegment.regionalEstimate;
        return regional!.predict(grid, index);
      }
      if (extra?.claimed == true) return 'claimed';
    }
    return best == null
        ? 'unknown'
        : best >= -950
        ? 'good'
        : best >= -1100
        ? 'moderate'
        : 'weak';
  }

  @override
  String levelAt(LatLng point, String op) {
    if (op != 'all') return lookup(cell(point), op, null, null, point);
    final estimates = <String, int>{};
    final values = {
      for (final o in currentRegion().operatorIds)
        o: lookup(cell(point), o, null, estimates, point),
    };
    final measured = values.entries.where(
      (e) =>
          !estimates.containsKey(e.key) &&
          !const {'unknown', 'claimed'}.contains(e.value),
    );
    final levels = measured.isEmpty
        ? values.values
        : measured.map((e) => e.value);
    return [
      'good',
      'moderate',
      'weak',
      'claimed',
    ].firstWhere(levels.contains, orElse: () => 'unknown');
  }

  @override
  Map<String, String> levelsAt(LatLng point) => {
    for (final op in currentRegion().operatorIds)
      op: lookup(cell(point), op, null, null, point),
  };

  @override
  List<String> alongRoute(JourneyRoute route, String op) => [
    for (final segment in route.segments) segment.levels[op] ?? 'unknown',
  ];

  /// Cut each road edge at every grid boundary. Never stretch a single
  /// observation across an entire section of a long road.
  Iterable<({int grid, double metres, LatLng point})> portions(
    List<LatLng> points,
  ) sync* {
    const distance = Distance();
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final length = distance(a, b);
      if (length <= 0) continue;
      final cuts = <double>[0, 1];
      void split(double x, double y) {
        for (var j = math.min(x, y).floor() + 1; j < math.max(x, y); j++) {
          cuts.add((j - x) / (y - x));
        }
      }

      split(a.latitude * 444, b.latitude * 444);
      split(a.longitude * 424, b.longitude * 424);
      if (forecasts?.isEmpty == false || evidence?.available == true) {
        final step = evidence?.available == true ? 35 : 75;
        for (var m = step; m < length; m += step) {
          cuts.add(m / length);
        }
      }
      cuts.sort();
      for (var j = 1; j < cuts.length; j++) {
        final gap = cuts[j] - cuts[j - 1];
        if (gap < 1e-10) continue;
        final t = (cuts[j] + cuts[j - 1]) / 2;
        final p = LatLng(
          a.latitude + t * (b.latitude - a.latitude),
          a.longitude + t * (b.longitude - a.longitude),
        );
        yield (point: p, grid: cell(p), metres: length * gap);
      }
    }
  }
}

String historySummary(
  JourneyRoute route,
  String op, {
  bool includeDistances = true,
}) {
  final stats = route.stats[op] ?? const <String, int>{};
  final km = (stats['measuredMetres'] ?? 0) / 1000;
  final f = stats['4G'] ?? 0, n = stats['5G'] ?? 0;
  final estimated = (stats['estimatedMetres'] ?? 0) / 1000;
  final claims = (stats['claimedMetres'] ?? 0) / 1000;
  final crowd = (stats['udtMetres'] ?? 0) / 1000;
  final extra = [
    if (crowd > 0)
      '${crowd.toStringAsFixed(1)} km from TRAI user measurements (UDT)',
    if (claims > 0)
      'Grey means signal strength is unknown. The operator reports coverage on ${claims.toStringAsFixed(1)} km of the grey sections.',
  ].join('\n');
  final distances =
      '${km.toStringAsFixed(1)} km measured · ${estimated.toStringAsFixed(1)} km ML estimated · ${math.max(0, route.distanceKm - km - estimated - claims).toStringAsFixed(1)} km unknown';
  if (f + n == 0 && extra.isNotEmpty)
    return includeDistances ? '$extra\n$distances' : extra;
  if (!includeDistances && f + n == 0)
    return estimated > 0
        ? 'Predictions only. No drive tests on this stretch.'
        : 'No readings or predictions yet. Service may still be available.';
  if (f + n == 0)
    return estimated > 0
        ? distances
        : 'No historical readings here. Signal is unknown.';
  String day(int n) => DateTime.fromMillisecondsSinceEpoch(
    n * 86400000,
    isUtc: true,
  ).toIso8601String().substring(0, 10);
  final first = day(stats['first']!), last = day(stats['last']!);
  final when = first == last ? last : '$first to $last';
  return 'TRAI drive tests · $when\n4G samples $f · 5G samples $n${extra.isEmpty ? '' : '\n$extra'}${includeDistances ? "\n$distances" : ""}';
}
