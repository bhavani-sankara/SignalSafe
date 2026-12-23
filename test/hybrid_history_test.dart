import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/signal/history.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/backend/places_and_routes.dart';

const p = LatLng(17.381, 78.481);
final grid = HistoricalSignal.cell(p);
ByteData row(int layer, int value, int samples) {
  final b = ByteData(20)..setUint32(0, 0x49445431);
  b.setUint32(4, grid * 8 + layer, Endian.little);
  b.setInt16(8, value, Endian.little);
  b.setUint32(10, samples, Endian.little);
  b.setUint16(14, samples == 0 ? 86 : 20000, Endian.little);
  b.setUint16(16, samples == 0 ? 0 : 20000, Endian.little);
  return b;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only the required region is requested and cached estimates survive route serialization', () async {
    const channel = MethodChannel('signalsafe/history');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final id = HistoricalSignal.region(grid);
    expect(id, 839);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') return null;
      expect(call.arguments, [839]);
      return {'839': row(0, -900, 0).buffer.asUint8List()};
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });
    final h = HistoricalSignal(row(4, -1160, 9));
    await h.startSync();
    const points = [LatLng(17.37, 78.481), LatLng(17.39, 78.481)];
    await h.prepare([points]);
    final trip = journeyFromPlanned(
      PlannedRoute(
        distanceKm: 2.2,
        durationMin: 4,
        points: points,
        steps: const [],
      ),
      id: 'test',
      signal: h,
      operators: ['airtel', 'jio'],
    );
    final segment = trip.segments.singleWhere(
      (s) => s.estimateAccuracy.containsKey('airtel'),
    );
    expect(segment.levelFor('airtel'), 'good');
    expect(segment.levelFor('all'), 'weak');
    expect(segment.estimateAccuracy.containsKey('all'), false);
    expect(
      RouteSegment.fromJson(segment.toJson()).estimateAccuracy['airtel'],
      86,
    );
    expect(trip.stats['airtel']!['measuredMetres'], 0);
    expect(
      trip.stats['airtel']!['estimatedMetres'],
      inInclusiveRange(240, 260),
    );
    expect(trip.stats['all']!['estimatedMetres'], 0);
    expect(trip.stats['all']!['4G'], 9);
    expect(historySummary(trip, 'airtel'), contains('ML estimated'));
  });
  test('measured 4G beats an estimated 5G and replacement readings retire estimates', () {
    final h = HistoricalSignal(row(0, -1110, 4));
    final id = HistoricalSignal.region(grid);
    h.regions[id] = row(1, -780, 0);
    final flags = <String, int>{};
    expect(h.lookup(grid, 'airtel', null, flags), 'weak');
    expect(flags, isEmpty);
    h.data = ByteData(0);
    expect(h.lookup(grid, 'airtel', null, flags), 'good');
    expect(flags['airtel'], 86);
    h.regions[id] = row(1, -1020, 6);
    flags.clear();
    expect(h.lookup(grid, 'airtel', null, flags), 'moderate');
    expect(flags, isEmpty);
    expect(h.lookup(grid, 'bsnl'), 'unknown');
  });
}
