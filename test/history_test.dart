import 'dart:typed_data';
import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/signal/history.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('offline cache overrides the bundle and invalid data leaves it intact', () async {
    const channel = MethodChannel('signalsafe/history');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });
    final h = HistoricalSignal(ByteData(0));
    final bytes = Uint8List(20)..setAll(0, 'IDT1'.codeUnits);
    messenger.setMockMethodCallHandler(channel, (call) async => bytes);
    await h.startSync();
    expect(h.data.lengthInBytes, 20);
    final cached = h.data;
    messenger.setMockMethodCallHandler(channel, (call) async => Uint8List(20));
    await h.startSync();
    expect(h.data, same(cached));
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    await h.startSync();
    expect(h.data, same(cached));
  });
  test('snapshot contains observations for Indian operators', () async {
    final h = await HistoricalSignal.load();
    expect(h.data.lengthInBytes, greaterThan(4));
    final key = h.data.getUint32(4, Endian.little);
    final stats = <String, int>{};
    expect(
      h.lookup(key ~/ 8, HistoricalSignal.operators[key % 8 ~/ 2], stats),
      isNot('unknown'),
    );
    expect(stats['last'], greaterThanOrEqualTo(stats['first']!));
    expect(h.lookup(-1, 'airtel'), 'unknown');
  });
  test('a single weak grid is not expanded across unmeasured road', () {
    const p = LatLng(17.381, 78.481);
    final data = ByteData(20);
    data.setUint32(4, HistoricalSignal.cell(p) * 8, Endian.little);
    data.setInt16(8, -1180, Endian.little);
    data.setUint32(10, 7, Endian.little);
    data.setUint16(14, 20050, Endian.little);
    data.setUint16(16, 20055, Endian.little);
    final h = HistoricalSignal(data);
    final r = journeyFromPlanned(
      PlannedRoute(
        distanceKm: 11.1,
        durationMin: 17,
        points: const [LatLng(17.33, 78.481), LatLng(17.43, 78.481)],
        steps: const [],
      ),
      id: 'road',
      signal: h,
      operators: ['airtel', 'jio'],
    );
    expect(r.segments.map((s) => s.levelFor('all')), [
      'unknown',
      'weak',
      'unknown',
    ]);
    expect(r.stats['airtel']!['measuredMetres'], inInclusiveRange(245, 255));
    expect(r.stats['jio']!['unknown'], 100);
    expect(r.stats['airtel']!['4G'], 7);
    expect(r.stats['all']!['none'], 0);
    expect(historySummary(r, 'airtel'), contains('4G samples 7'));
  });
}
