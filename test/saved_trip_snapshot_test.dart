import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/mappers.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/backend/rows.dart';
import 'package:signalsafe/core/geo.dart';
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/features/map/map_sheets.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:signalsafe/features/trips/trips_screen.dart';

// A saved trip has to keep showing the route that was saved. The catalog
// only holds the latest search, so before this a saved card (and Start)
// quietly followed whatever you searched next.

Catalog _catalog() => Catalog.fromJson(
  jsonDecode(File('assets/mock/catalog.json').readAsStringSync())
      as Map<String, dynamic>,
);

final _from = Place(
  id: 'osm:111',
  name: 'Charminar, Hyderabad',
  category: 'landmark',
  point: const LatLng(17.3616, 78.4747),
  subtitle: 'Hyderabad',
);
final _to = Place(
  id: 'osm:222',
  name: 'Warangal Fort',
  category: 'landmark',
  point: const LatLng(17.9577, 79.6136),
  subtitle: 'Warangal',
);

JourneyRoute _route(String id, double km, int min) => JourneyRoute(
  id: id,
  name: 'Via NH163',
  via: '',
  distanceKm: km,
  durationMin: min,
  connectivityScore: 80,
  recommended: true,
  outlook: '',
  points: [_from.point, const LatLng(17.6, 79.0), _to.point],
  segments: [
    RouteSegment(
      label: 'a',
      km: km / 2,
      min: min ~/ 2,
      levels: const {'all': 'good'},
    ),
    RouteSegment(
      label: 'b',
      km: km / 2,
      min: min ~/ 2,
      levels: const {'all': 'weak'},
    ),
  ],
  stats: const {
    'all': {'good': 50, 'moderate': 0, 'weak': 50, 'none': 0},
  },
);

SavedTrip _trip() => SavedTrip(
  id: 't9',
  name: 'Fort day out',
  routeId: 'live-abc-0',
  originId: _from.id,
  destinationId: _to.id,
  offlinePrepared: false,
  kind: 'saved',
  origin: _from,
  destination: _to,
  route: _route('live-abc-0', 148, 170),
);

void main() {
  test('every search gets its own route ids', () {
    final a = journeysFromPlanned(const [], signal: null, searchId: 'a');
    expect(a, isEmpty);
    expect(
      journeysFromPlanned(
        [
          PlannedRoute(
            distanceKm: 148,
            durationMin: 170,
            points: [_from.point, _to.point],
            steps: const [],
          ),
        ],
        signal: null,
        searchId: 'x1',
      ).single.id,
      'live-x1-0',
    );
  });

  test('a trip keeps its own places and route on the phone', () {
    final back = tripFromJson(
      jsonDecode(jsonEncode(tripToJson(_trip()))) as Map<String, dynamic>,
    );
    expect(back.origin!.name, 'Charminar, Hyderabad');
    expect(back.destination!.point, _to.point);
    expect(back.route!.distanceKm, 148);
    expect(back.route!.points.length, 3);
    expect(back.route!.segments.last.levelFor('jio'), 'weak');
  });

  test('a trip comes back from the account with its own route', () {
    final catalog = _catalog();
    // The catalog knows neither place: they came from a search.
    expect(catalog.placeOrNull(_from.id), isNull);

    final row = tripToRow(_trip(), catalog)!;
    expect((row.routeSnapshot!['line'] as List).first, [78.4747, 17.3616]);
    final insert = row.toInsert();
    final back = tripFromRow(
      TripRow.fromRow({
        'id': '6f1c2a5e-0000-4000-8000-000000000001',
        ...insert,
        'origin_lat': 17.3616,
        'origin_lng': 78.4747,
        'destination_lat': 17.9577,
        'destination_lng': 79.6136,
      }),
      catalog,
    )!;
    expect(back.originIn(catalog)!.name, 'Charminar, Hyderabad');
    expect(back.destinationIn(catalog)!.name, 'Warangal Fort');
    expect(back.routeIn(catalog)!.distanceKm, 148);
    expect(back.routeIn(catalog)!.points.first, _from.point);
  });

  test('an old row with unknown places still comes back', () {
    final catalog = _catalog();
    final back = tripFromRow(
      TripRow(
        id: '6f1c2a5e-0000-4000-8000-000000000002',
        name: 'Old trip',
        kind: 'saved',
        originName: 'Somewhere',
        origin: const LatLng(10, 10),
        destinationName: 'Elsewhere',
        destination: const LatLng(11, 11),
        routeId: 'live-0',
      ),
      catalog,
    )!;
    expect(back.originIn(catalog)!.name, 'Somewhere');
    // No route copy, and never "the first route in the catalog".
    expect(back.routeIn(catalog), isNull);
  });

  test('a saved place from a search survives a restart', () {
    final catalog = _catalog();
    final chip = {
      'id': _from.id,
      'label': 'Charminar',
      'name': _from.name,
      'lat': '${_from.point.latitude}',
      'lng': '${_from.point.longitude}',
    };
    // Saving it works even though the bundled catalog doesn't know it.
    final row = savedPlaceToRow(chip, catalog)!;
    expect(row.name, 'Charminar, Hyderabad');

    // Loading it back gives a chip that carries its own spot, and the
    // catalog adds it, so tapping it can route there.
    final back = savedPlaceFromRow(
      SavedPlaceRow(
        id: 'p1',
        listType: row.listType,
        name: row.name,
        point: row.point,
        customName: row.customName,
      ),
      catalog,
    )!;
    expect(back['label'], 'Charminar');
    final withIt = catalog.withSavedPlaces([back]);
    expect(withIt.place(back['id']!).point, _from.point);
  });

  test('a trip that kept no copy of its places is not sent', () {
    final old = SavedTrip(
      id: 't1',
      name: 'Old',
      routeId: 'live-0',
      originId: 'osm:1',
      destinationId: 'osm:2',
      offlinePrepared: false,
      kind: 'saved',
    );
    expect(tripToRow(old, _catalog()), isNull);
  });

  test('long routes are thinned to a sensible size', () {
    final line = [for (var i = 0; i <= 20000; i++) LatLng(17 + i * 0.0001, 78)];
    final thin = thinLine(line);
    expect(thin.length, lessThanOrEqualTo(1001));
    expect(thin.first, line.first);
    expect(thin.last, line.last);
  });

  testWidgets('bookmark follows the saved route and its endpoints', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    final trip = _trip();
    final saved = container
        .read(sessionProvider)!
        .copyWith(
          trips: [trip],
          originId: trip.originId,
          destinationId: trip.destinationId,
          selectedRouteId: trip.routeId,
        );
    Future<void> show(Session s) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DirectionsFooter(
            saved: s.isRouteSaved,
            onStart: () {},
            onCheck: () {},
            onShare: () {},
            onSave: () {},
            onOffline: () {},
          ),
        ),
      ),
    );
    await show(saved);
    expect(find.byIcon(PhosphorIconsFill.bookmarkSimple), findsOneWidget);
    expect(find.byTooltip('Saved'), findsOneWidget);
    for (final other in [
      saved.copyWith(selectedRouteId: 'alternate'),
      saved.copyWith(originId: 'elsewhere'),
      saved.copyWith(destinationId: 'elsewhere'),
      saved.copyWith(trips: []),
    ]) {
      await show(other);
      expect(find.byIcon(PhosphorIconsRegular.bookmarkSimple), findsOneWidget);
      expect(find.byTooltip('Save'), findsOneWidget);
    }
  });

  testWidgets('the card shows the saved route, not the latest search', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    container
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(trips: [_trip()]));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: TripsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('148 km'), findsWidgets);
    expect(find.text('Charminar'), findsOneWidget);
    expect(find.text('Warangal Fort'), findsOneWidget);

    // Search somewhere else: the card doesn't change.
    container
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            catalog: s.catalog.withLive(routes: [_route('live-zzz-0', 9, 15)]),
            selectedRouteId: 'live-zzz-0',
          ),
        );
    await tester.pumpAndSettle();
    expect(find.textContaining('148 km'), findsWidgets);
    expect(find.textContaining('9 km'), findsNothing);
    // And no map tiles in the card any more.
    expect(find.byType(Image), findsNothing);
  });
}
