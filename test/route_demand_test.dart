import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/features/map/coverage_key.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/features/map/route_signal.dart';
import 'package:signalsafe/signal/history.dart';
import 'package:signalsafe/signal/published_predictions.dart';
import 'package:signalsafe/signal/route_demand.dart';
import 'package:signalsafe/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('grid lookup is local and independent of route direction', () {
    expect(RouteDemand.tile(const LatLng(0, 0)), isNull);
    const path = [LatLng(17.38, 78.48), LatLng(16.4, 78.8)];
    final tiles = path.map(RouteDemand.tile).toSet();
    expect(tiles, hasLength(2));
    expect(tiles, isNot(contains(null)));
    expect(path.reversed.map(RouteDemand.tile).toSet(), tiles);
  });
  testWidgets(
    'road forecasts fill gaps, never replace samples, and key fits small screens',
    (tester) async {
      const p = LatLng(17.381, 78.481);
      final d = ByteData(20)
        ..setUint32(0, 0x49445431)
        ..setUint32(4, HistoricalSignal.cell(p) * 8, Endian.little)
        ..setInt16(8, -1150, Endian.little)
        ..setUint32(10, 3, Endian.little);
      final h = HistoricalSignal(
        d,
        forecasts: PublishedPredictions.parse(
          jsonEncode({
            'schema': 1,
            'made': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            'points': [
              [1738100, 7848100, 'airtel', '5G', -800],
              [1738600, 7848100, 'airtel', '5G', -860],
            ],
          }),
        ),
      );
      expect(h.levelAt(p, 'airtel'), 'weak');
      const path = [p, LatLng(17.382, 78.481)];
      expect(h.missingAreas([path, path.reversed.toList()]), {
        RouteDemand.tile(p),
      });
      expect(
        h.missingAreas([
          const [LatLng(0, 0), LatLng(0.001, 0)],
        ]),
        isEmpty,
      );
      final trip = journeyFromPlanned(
        PlannedRoute(
          distanceKm: 2.2,
          durationMin: 4,
          points: const [LatLng(17.37, 78.481), LatLng(17.39, 78.481)],
          steps: const [],
        ),
        id: 'fixture',
        signal: h,
        operators: ['airtel'],
      );
      final stats = trip.stats['airtel']!;
      for (final key in ['unknown', 'measuredMetres', 'estimatedMetres']) {
        expect(stats[key], greaterThan(0));
      }
      final lines = signalRouteLines(
        trip,
        'airtel',
        SignalPalette.light,
      ).skip(1).toList();
      expect(
        lines.map((l) => l.dashed),
        trip.segments.map((s) => s.estimateAccuracy.containsKey('airtel')),
      );
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(1.35)),
                child: SizedBox(
                  width: 280,
                  child: CoverageKey(route: trip, op: 'airtel'),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        for (final label in [
          'Good',
          'Fair',
          'Weak',
          'Measured',
          'Predicted',
          'Unknown',
        ]) {
          expect(find.text(label), findsWidgets);
        }
      }
    },
  );
}
