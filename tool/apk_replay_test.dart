import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/features/map/route_signal.dart';
import 'package:signalsafe/theme/app_theme.dart';
import 'package:signalsafe/signal/history.dart';
import 'package:signalsafe/signal/route_evidence.dart';

void main() {
  test('Packaged offline routes preserve distance, sources and map styles', () {
    final dir = Directory('build/apk-replay');
    final e = RouteEvidence()
      ..install(File('${dir.path}/evidence.bin').readAsBytesSync());
    final h = HistoricalSignal(
      ByteData.sublistView(File('${dir.path}/india.bin').readAsBytesSync()),
      evidence: e,
    );
    expect(h.data.getUint32(0), 0x49445431);
    expect(e.available, isTrue);
    final results = <String, dynamic>{};
    final paths =
        jsonDecode(File('${dir.path}/routes.json').readAsStringSync()) as Map;
    expect(paths, isNotEmpty);
    for (final key in paths.keys) {
      final raw = jsonDecode(File(paths[key]).readAsStringSync())['routes'][0];
      final p = PlannedRoute(
        distanceKm: raw['distance'] / 1000,
        durationMin: (raw['duration'] / 60).round(),
        points: [
          for (final pt in raw['geometry']['coordinates']) LatLng(pt[1], pt[0]),
        ],
        steps: [],
      );
      final route = journeyFromPlanned(
        p,
        id: key,
        signal: h,
        operators: HistoricalSignal.operators,
      );
      expect(
        route.segments.fold<double>(0, (a, s) => a + s.km),
        closeTo(route.distanceKm, .001),
      );
      final rows = <String, dynamic>{};
      for (final op in ['all', ...HistoricalSignal.operators]) {
        final stats = route.stats[op]!;
        final lines = signalRouteLines(route, op, SignalPalette.light);
        expect(lines.length, route.segments.length + 1);
        double unknown = 0, weak = 0;
        for (final (i, s) in route.segments.indexed) {
          final level = s.levelFor(op);
          expect(
            lines[i + 1].color,
            routeSignalColor(level, SignalPalette.light),
          );
          expect(lines[i + 1].dashed, s.estimateAccuracy.containsKey(op));
          if (level == 'unknown') unknown += s.km;
          if (level == 'weak') weak += s.km;
        }
        final m = stats['measuredMetres']!,
            est = stats['estimatedMetres']!,
            c = stats['claimedMetres']!;
        expect(
          m + est + c + unknown * 1000,
          closeTo(route.distanceKm * 1000, 2),
        );
        rows[op] = {
          'measured': m,
          'estimated': est,
          'map': c,
          'unknown': (unknown * 1000).round(),
          'weak': (weak * 1000).round(),
        };
      }
      results[key] = rows;
    }
    File('${dir.path}/results.json').writeAsStringSync(jsonEncode(results));
  });
}
