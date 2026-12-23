import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/features/map/route_signal.dart';
import 'package:signalsafe/maps/app_map.dart';
import 'package:signalsafe/signal/history.dart';
import 'package:signalsafe/signal/route_evidence.dart';
import 'package:signalsafe/signal/route_demand.dart';
import 'package:signalsafe/theme/app_theme.dart';
import 'package:signalsafe/core/models.dart';

const p = LatLng(17.385, 78.4867);
final tile = RouteDemand.tile(p)!;
Uint8List bundle({
  int mask = 7,
  int version = 1,
  bool region = false,
  bool hex = false,
}) {
  final raw = Uint8List(65536 + (hex ? 36 : 18))..fillRange(0, 65536, mask);
  final view = ByteData.sublistView(raw);
  for (final i in [65536, hex ? 65563 : 65545]) {
    view.setUint32(i, 1738500);
    view.setUint32(i + 4, 7848670);
    view.setUint8(i + 8, i == 65536 ? 1 : 16 + 4 + 3);
  }
  if (hex)
    raw.setAll(
      65545,
      Uint8List.fromList([
        -34,
        62,
        36,
        64,
        71,
        1,
        0,
        0,
        254,
        34,
        -61,
        -36,
        -63,
        -71,
        -1,
        0,
        0,
        255,
      ]),
    );
  final data = GZipEncoder().encode(raw);
  final start = region ? 20 : 16;
  final out = ByteData(start + 12 + data.length)
    ..setUint64(0, version)
    ..setUint32(8, 0x45564431);
  if (region) out.setUint32(12, RouteEvidence.area(tile));
  out.setUint32(start - 4, 1);
  out.setUint32(start, tile);
  out.setUint32(start + 4, start + 12);
  out.setUint32(start + 8, data.length);
  return out.buffer.asUint8List()..setAll(start + 12, data);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'offline regional model fills claims and gaps after local evidence',
    () async {
      final model = (await HistoricalSignal.load()).regional;
      expect(model, isNotNull);
      final h = HistoricalSignal(
        ByteData(0),
        regional: model,
        evidence: RouteEvidence()..install(bundle()),
      );
      const path = [p, LatLng(17.3852, 78.4867)];
      final trip = journeyFromPlanned(
        PlannedRoute(
          points: path,
          steps: const [],
          distanceKm: .022,
          durationMin: 1,
        ),
        id: 'regional',
        signal: h,
        operators: HistoricalSignal.operators,
      );
      expect(h.missingAreas([path]), contains(tile));
      expect(trip.stats['airtel']!['measuredMetres'], 22);
      expect(trip.segments.first.estimateAccuracy['bsnl'], 0);
      expect(trip.segments.first.estimateAccuracy['all'], isNull);
      for (final op in ['jio', 'vi']) {
        expect(trip.stats[op]!['estimatedMetres'], 22);
        expect(trip.stats[op]!['measuredMetres'], 0);
        expect(
          trip.segments.first.estimateAccuracy[op],
          RouteSegment.regionalEstimate,
        );
        final lines = signalRouteLines(trip, op, SignalPalette.light, zoom: 14);
        expect(lines.last.dashed, isTrue);
        expect(
          lines.map((l) => l.color),
          isNot(contains(routeSignalColor('unknown', SignalPalette.light))),
        );
      }
      expect(h.levelAt(const LatLng(0, 0), 'jio'), 'unknown');
    },
  );
  test('UDT follows the measured polygon, legacy packages retain 45 m', () {
    final e = RouteEvidence()..install(bundle());
    const inside = LatLng(17.38555, 78.4867);
    expect(e.at(inside, 0).udt, 0);
    e.install(bundle(hex: true));
    expect(e.at(inside, 0).udt, 1);
    expect(e.at(const LatLng(17.38555, 78.4872), 0).udt, 0);
    expect(e.at(const LatLng(17.385, 78.4874), 0).udt, 0);
    expect(e.at(inside, 1).terrain, 3);
  });
  test('UDT measurements win over predictions and carrier claims, IDT wins over UDT', () {
    final e = RouteEvidence()..install(bundle());
    final h = HistoricalSignal(ByteData(0), evidence: e);
    expect(h.levelAt(p, 'airtel'), 'weak');
    expect(h.levelAt(p, 'bsnl'), 'good');
    expect(h.levelAt(p, 'jio'), 'claimed');
    expect(h.levelAt(p, 'vi'), 'unknown');
    expect(h.levelAt(const LatLng(17.3866, 78.4867), 'airtel'), 'claimed');
    h.data = ByteData(20)
      ..setUint32(4, HistoricalSignal.cell(p) * 8, Endian.little)
      ..setInt16(8, -850, Endian.little)
      ..setUint32(10, 3, Endian.little);
    expect(h.levelAt(p, 'airtel'), 'good');
  });
  test('new package replaces previous flags and wrong areas fail closed', () {
    final e = RouteEvidence()..install(bundle());
    final area = RouteEvidence.area(tile);
    expect(
      () => e.install(bundle(version: 2, region: true), region: area + 1),
      throwsFormatException,
    );
    e.install(bundle(version: 3, region: true, mask: 0), region: area);
    e.install(bundle(version: 2, region: true), region: area);
    expect(e.at(p, 2).claimed, isFalse);
  });
  test(
    'claims stay distinct through persistence, map rendering and gap queue',
    () {
      final e = RouteEvidence()..install(bundle(mask: 15));
      final h = HistoricalSignal(ByteData(0), evidence: e);
      const path = [p, LatLng(17.3852, 78.4867)];
      final trip = journeyFromPlanned(
        PlannedRoute(
          points: path,
          steps: const [],
          distanceKm: .022,
          durationMin: 1,
        ),
        id: 'test',
        signal: h,
        operators: HistoricalSignal.operators,
      );
      expect(trip.stats['jio']!['measuredMetres'], 0);
      expect(trip.stats['jio']!['claimedMetres'], 22);
      expect(trip.stats['airtel']!['udtMetres'], 22);
      expect(trip.stats['bsnl']!['estimatedMetres'], 22);
      expect(trip.segments.single.levelFor('all'), 'weak');
      expect(
        RouteSegment.fromJson(trip.segments.single.toJson()).udt,
        contains('airtel'),
      );
      expect(h.missingAreas([path]), contains(tile));
      final lines = signalRouteLines(trip, 'jio', SignalPalette.light);
      for (final palette in [SignalPalette.light, SignalPalette.dark]) {
        expect(
          signalRouteLines(trip, 'jio', palette).last.color,
          routeSignalColor('unknown', palette),
        );
        expect(palette.level('claimed'), palette.level('unknown'));
      }
      expect(lines.last.dashed, isFalse);
      expect(
        MapLine.batches([lines.first, ...List.filled(500, lines.last)]).length,
        2,
      );
    },
  );
}
