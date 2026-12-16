import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/features/map/trip_editor.dart';
import 'package:signalsafe/features/navigation/route_progress.dart';

Place place(String name, double lat) => Place(
  id: name, name: name, category: 'town', subtitle: '', point: LatLng(lat, 78),
);

void main() {
  final start = place('Start', 16);
  final end = place('End', 19);
  final options = TripOptions(
    stops: [place('One', 17), place('Two', 18)],
    avoid: {'highways', 'ferries'},
    fastest: true,
  );

  test('server confirms stops, order and avoidance survive saved trips', () async {
    final api = PlacesAndRoutes((name, body) async {
      expect(body['alternatives'], false);
      expect(body['avoid'], ['ferries', 'highways']);
      expect(body['stops'], [{'lat': 17, 'lng': 78}, {'lat': 18, 'lng': 78}]);
      return {
        'routeOptionsVersion': 1,
        'snapped': [{'lat': 17.001, 'lng': 78}, {'lat': 18, 'lng': 78}],
        'routes': [{
          'distanceKm': 333, 'durationMin': 330,
          'points': [[16,78], [17,78], [18,78], [19,78]],
        }],
      };
    });
    final planned = await api.route(start.point, end.point, options: options);
    final route = journeysFromPlanned(planned, signal: null, operators: ['jio']).single;
    final saved = JourneyRoute.fromJson(route.copyWith().toJson());
    expect(saved.options.stops.first.point.latitude, 17.001);
    expect(saved.options.fastest, isTrue);
    expect(saved.options.avoid, options.avoid);
    final remaining = saved.options.withStops(saved.options.stops.skip(1));
    expect(remaining.stops.single.name, 'Two');
    expect(remaining.avoid, options.avoid);
    expect(JourneyRoute.fromJson(saved.toJson()..remove('options')).options.stops, isEmpty);
  });

  test('a legacy server cannot silently discard options', () async {
    final api = PlacesAndRoutes((_, _) async => {'routes': []});
    await expectLater(api.route(start.point, end.point, options: options), throwsStateError);
  });

  test('arrival needs sustained accurate fixes near the route end', () {
    final gate = ArrivalGate();
    bool fix(int seconds, {double accuracy = 8, double remaining = 15, bool onRoute = true}) =>
        gate.reached(time: DateTime.utc(2026).add(Duration(seconds: seconds)),
            remainingMeters: remaining, endMeters: 12, accuracy: accuracy, onRoute: onRoute);
    expect(fix(0, remaining: 1000), isFalse);
    expect(fix(1), isFalse);
    expect(fix(3, accuracy: 40), isFalse);
    expect(fix(5, onRoute: false), isFalse);
    expect(fix(6), isFalse);
    expect(fix(26), isFalse);
    expect(fix(28), isTrue);
  });

  testWidgets('editor reorders and removes stops without mutating original', (tester) async {
    TripOptions? result;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(onPressed: () async {
        result = await Navigator.of(context).push<TripOptions>(MaterialPageRoute(
          builder: (_) => TripEditor(options: options, start: start, end: end),
        ));
      }, child: const Text('Edit'))))));
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move down'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove stop').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Avoid tolls'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply route options'));
    await tester.pumpAndSettle();
    expect(result!.stops.single.name, 'One');
    expect(result!.avoid, contains('tollways'));
    expect(options.stops.length, 2);
    expect(options.avoid, isNot(contains('tollways')));
  });
}
