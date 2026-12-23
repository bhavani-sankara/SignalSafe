import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/signal/history.dart';
import 'package:signalsafe/signal/route_evidence.dart';

void main() {
  test('Unregistered OSM roads use the normal offline route lookup', () {
    const dir = 'data/india/nationwide';
    final roads =
        jsonDecode(File('$dir/roads.json').readAsStringSync())['routes']
            as List;
    final trial = Platform.environment['SIGNALSAFE_HEX_TRIAL'] == '1';
    final evidence = RouteEvidence()
      ..install(
        File(trial ? 'build/hex-test.bin' : 'assets/history/evidence.bin')
            .readAsBytesSync(),
      );
    final history = HistoricalSignal(
      ByteData.sublistView(File('assets/history/india.bin').readAsBytesSync()),
      evidence: evidence,
    );
    expect(roads.length, greaterThanOrEqualTo(200));
    expect(history.data.getUint32(0), 0x49445431);
    expect(evidence.available, isTrue);
    final output = <Map<String, dynamic>>[];
    const distance = Distance();
    for (final road in roads) {
      final points = [
        for (final p in road['points'])
          LatLng(p[1].toDouble(), p[0].toDouble()),
      ];
      double metres = 0;
      for (int i = 1; i < points.length; i++) {
        metres += distance(points[i - 1], points[i]);
      }
      expect(metres, greaterThan(0));
      final route = journeyFromPlanned(
        PlannedRoute(
          distanceKm: metres / 1000,
          durationMin: (metres / 800).ceil(),
          points: points,
          steps: [],
        ),
        id: 'osm-${road['way']}',
        signal: history,
        operators: HistoricalSignal.operators,
      );
      final result = <String, dynamic>{
        'way': road['way'],
        'kind': road['kind'],
        'start': road['points'][0],
      };
      for (final op in ['all', ...HistoricalSignal.operators]) {
        final s = route.stats[op]!;
        final unknown = route.segments
            .where((p) => p.levelFor(op) == 'unknown')
            .fold<double>(0, (a, p) => a + p.km * 1000);
        final parts = [
          s['measuredMetres']!,
          s['estimatedMetres']!,
          s['claimedMetres']!,
          unknown.round(),
        ];
        expect(parts.reduce((a, b) => a + b), closeTo(metres, 2));
        result[op] = parts;
      }
      output.add(result);
    }
    File(trial ? 'build/hex-results.json' : '$dir/replay.tmp')
        .writeAsStringSync(jsonEncode(output));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
