import 'package:signalsafe/features/map/map_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/features/map/route_signal.dart';
import 'package:signalsafe/features/map/signal_timeline.dart';
import 'package:signalsafe/theme/app_theme.dart';

void main() {
  final segments = List.generate(
    100,
    (i) => RouteSegment(
      label: '',
      km: 1,
      min: 1,
      levels: {
        'jio': i == 20
            ? 'weak'
            : i == 65
            ? 'none'
            : i.isEven
            ? 'moderate'
            : 'good',
      },
    ),
  );
  final trip = JourneyRoute(
    id: 't',
    name: 't',
    via: '',
    distanceKm: 100,
    durationMin: 100,
    connectivityScore: 50,
    recommended: false,
    outlook: '',
    stats: const {},
    points: const [LatLng(17, 78), LatLng(16, 78)],
    segments: segments,
  );
  test('unknown strength cannot become a positive network claim', () {
    expect(missingStrengthKm(trip, 'airtel'), 100);
    expect(lowSignalMinutes(trip, 'airtel'), 0);
    expect(strengthSummary(0, 100), '100.0 km without strength data');
    expect(strengthSummary(0, 0.01), contains('<0.1 km'));
    expect(strengthSummary(1, 99), contains('99.0 km without strength data'));
    expect(strengthSummary(0, 0), 'No weak spots found');
    expect(missingStrengthKm(trip, 'jio'), 0);
  });
  test('low zoom merges detail but preserves both hazards and a continuous foundation', () {
    final pal = SignalPalette.light;
    final overview = signalRouteLines(trip, 'jio', pal, zoom: 6);
    final street = signalRouteLines(trip, 'jio', pal, zoom: 14);
    expect(overview.length, lessThan(street.length));
    expect(overview[0].points.first, trip.points.first);
    expect(overview[0].points.last, trip.points.last);
    expect(overview[0].dashed, isFalse);
    for (final level in ['weak', 'none']) {
      expect(
        overview.where((l) => l.color == routeSignalColor(level, pal)),
        hasLength(1),
      );
    }
    expect(street.length, 101);
  });
  testWidgets('zoom, inspect and jump between weak and no signal', (
    tester,
  ) async {
    double? shown, inspected;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 310,
            child: SignalTimeline(
              segments: segments,
              op: 'jio',
              onInspect: (f) => inspected = f,
              onShowMap: (f) => shown = f,
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pump();
    }

    await tap(find.byTooltip('Previous weak stretch'));
    expect(find.text('TRAI drive tests · No signal'), findsOneWidget);
    expect(inspected, closeTo(.655, .0001));
    await tap(find.byTooltip('Zoom in'));
    expect(find.text('40.5 km'), findsOneWidget);
    await tap(find.text('Next weak stretch'));
    expect(find.text('TRAI drive tests · Weak'), findsOneWidget);
    await tap(find.text('Show on map'));
    expect(shown, closeTo(.205, .0001));
    await tap(find.byTooltip('Zoom out'));
    expect(find.text('Full route'), findsOneWidget);
    final center = tester.getCenter(
      find
          .descendant(
            of: find.byType(SignalTimeline),
            matching: find.byType(CustomPaint),
          )
          .first,
    );
    final a = await tester.startGesture(
      center - const Offset(30, 0),
      pointer: 21,
    );
    final b = await tester.startGesture(
      center + const Offset(30, 0),
      pointer: 22,
    );
    for (final delta in [50.0, 75.0, 100.0]) {
      await a.moveTo(center - Offset(delta, 0));
      await b.moveTo(center + Offset(delta, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pump();
    expect(find.text('Full route'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
