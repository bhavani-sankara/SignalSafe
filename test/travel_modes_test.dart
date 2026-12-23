import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/lookup_cache.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/map/map_screen.dart';
import 'package:signalsafe/features/map/map_widgets.dart';
import 'package:signalsafe/features/map/map_sheets.dart';
import 'package:signalsafe/maps/app_map.dart';
import 'package:signalsafe/features/map/travel_modes.dart';
import 'package:signalsafe/theme/app_theme.dart';

Map<String, dynamic> routeReply(String mode) => {
  'mode': mode,
  'routes': [
    {
      'distanceKm': 175,
      'durationMin': mode == 'scooter' ? 252 : 195,
      'points': [
        [17.44, 78.35],
        [16.85, 78.5],
        [16.07, 78.87],
      ],
      'steps': [
        {'text': 'Continue on NH 765', 'distanceKm': 175},
      ],
    },
  ],
};

void main() {
  const start = LatLng(17.44, 78.35);
  const end = LatLng(16.07, 78.87);

  test('unconfirmed or mismatched routes cannot enter the cache', () async {
    var count = 0;
    final api = PlacesAndRoutes((_, body) async {
      expect(body['mode'], 'motorcycle');
      expect(body['alternatives'], isFalse);
      count++;
      if (count == 1) return routeReply('car')..remove('mode');
      return routeReply(count == 2 ? 'bicycle' : 'motorcycle');
    }, routes: LookupCache());
    const options = TripOptions(mode: RoadMode.motorcycle);
    for (var i = 0; i < 2; i++) {
      await expectLater(
        api.route(start, end, options: options),
        throwsA(isA<ModeUnavailable>()),
      );
    }
    final route = (await api.route(start, end, options: options)).single;
    expect(route.options.mode, RoadMode.motorcycle);
    expect(count, 3);
    await api.route(
      start,
      end,
      options: route.options.withStops([]),
      fresh: true,
    );
    expect(count, 4);
    expect(TripOptions.fromJson({}).mode, RoadMode.car);
  });

  test(
    'transit never accepts a road response or a walk-only itinerary',
    () async {
      for (final data in [
        routeReply('car'),
        {
          'mode': 'transit',
          'itinerary': {
            'durationMin': 10,
            'steps': [
              {'text': 'Walk to the stop', 'ride': false},
            ],
          },
        },
      ]) {
        final api = PlacesAndRoutes((_, body) async => data);
        expect(await api.transit(start, end), isNull);
      }
    },
  );

  test(
    'share links distinguish motorized travel, bicycle and transit',
    () async {
      final catalog = await loadCatalog();
      final from = catalog.place('gachibowli');
      final to = catalog.place('srisailam');
      for (final entry in <RoadMode?, String>{
        RoadMode.car: 'driving',
        RoadMode.motorcycle: 'two-wheeler',
        RoadMode.scooter: 'two-wheeler',
        RoadMode.bicycle: 'bicycling',
        null: 'transit',
      }.entries) {
        final options = entry.key == null
            ? null
            : TripOptions(mode: entry.key!, stops: [catalog.place('hitech')]);
        final uri = mapsDirections(from, to, options);
        expect(uri.queryParameters['travelmode'], entry.value);
        expect(uri.queryParameters.containsKey('waypoints'), entry.key != null);
      }
    },
  );

  testWidgets(
    'switch modes, discard late responses and preserve the selected route during transit',
    (tester) async {
      const heading = MethodChannel('signalsafe/heading');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(heading, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(heading, null));
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final slow = Completer<void>();
      final requests = <String>[];
      final api = PlacesAndRoutes((_, body) async {
        final mode = body['mode'] as String;
        requests.add(mode);
        if (mode == 'bicycle') await slow.future;
        if (mode == 'car' && requests.where((m) => m == 'car').length == 1) {
          throw TimeoutException('busy');
        }
        if (mode == 'transit') {
          return {
            'mode': mode,
            'itinerary': {
              'durationMin': 45,
              'estimated': true,
              'steps': [
                {'ride': false, 'text': 'Walk to the stop'},
                {'ride': true, 'text': 'Take bus 10'},
              ],
            },
          };
        }
        return routeReply(mode);
      });
      final c = ProviderContainer(
        overrides: [placesAndRoutesProvider.overrideWithValue(api)],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await c.read(catalogProvider.future);
        // Use actual label widths instead of Flutter's fixed-width test font.
        final loader = FontLoader(dmSans);
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
          loader.addFont(
            rootBundle.load('assets/fonts/dm_sans/DMSans-$weight.ttf'),
          );
        }
        await loader.load();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.of(Brightness.light),
            home: const Scaffold(
              body: MapScreen(initialMode: MapMode.directions),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      for (final mode in ['Car', 'Motorbike', 'Scooter', 'Bicycle', 'Bus']) {
        expect(find.text(mode).hitTestable(), findsOneWidget);
      }
      final header = find.byType(DirectionsHeader);
      Finder inHeader(Finder child) =>
          find.descendant(of: header, matching: child);
      final arrival = inHeader(find.textContaining('arrive around'));
      expect(arrival, findsOneWidget);
      expect(inHeader(find.text('Drive')), findsOneWidget);
      final actions = inHeader(find.byType(IconButton));
      expect(actions, findsNWidgets(2));
      for (final size in tester.elementList(actions).map((e) => e.size!)) {
        expect(size.shortestSide, greaterThanOrEqualTo(48));
      }
      final card = tester.getRect(find.byType(FromToCard));
      final sheet = tester.getRect(find.byType(DirectionsHeader));
      final modes = tester.getRect(find.byType(TravelModes));
      expect(card.height, lessThanOrEqualTo(100));
      expect(sheet.contains(modes.center), isTrue);
      expect(tester.getBottomLeft(arrival).dy, lessThanOrEqualTo(modes.top));
      expect(modes.top, greaterThan(780 * .65));
      final centers = ['Car', 'Motorbike', 'Scooter', 'Bicycle', 'Bus']
          .map((label) => tester.getCenter(inHeader(find.text(label))).dx)
          .toList();
      for (var i = 1; i < centers.length; i++) {
        expect(centers[i] - centers[i - 1], closeTo(modes.width / 5, 0.5));
      }
      expect(
        tester.getBottomLeft(find.byType(FromToCard)).dy,
        lessThan(tester.getTopLeft(find.byTooltip('Map layers')).dy),
      );
      Future<void> choose(IconData icon) async {
        final glyph = find
            .descendant(
              of: find.byType(TravelModes),
              matching: find.byIcon(icon),
            )
            .hitTestable();
        expect(tester.getSize(glyph), const Size.square(18));
        final target = find.ancestor(of: glyph, matching: find.byType(InkWell));
        expect(tester.getSize(target).shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(glyph);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 500));
      }

      await choose(Icons.directions_bike_rounded);
      // The signal chart also has a Start axis label.
      final startAction = find.descendant(
        of: find.byType(DirectionsFooter),
        matching: find.text('Start'),
      );
      expect(startAction, findsNothing);
      expect(find.text('Cancel route change').hitTestable(), findsOneWidget);
      expect(inHeader(find.text('Finding route…')), findsOneWidget);
      expect(arrival, findsNothing);
      await choose(Icons.moped_rounded);
      slow.complete();
      await tester.pump();
      expect(c.read(sessionProvider)!.travelMode, RoadMode.scooter);
      expect(c.read(sessionProvider)!.route.durationMin, 252);
      await choose(Icons.two_wheeler_rounded);
      final route = c.read(sessionProvider)!.route;
      expect(
        JourneyRoute.fromJson(route.toJson()).options.mode,
        RoadMode.motorcycle,
      );
      expect(arrival, findsOneWidget);
      expect(inHeader(find.text('3h 15m')), findsOneWidget);
      expect(inHeader(find.textContaining('(175 km)')), findsOneWidget);
      final duration = tester.getRect(inHeader(find.text('3h 15m')));
      expect(duration.top, greaterThanOrEqualTo(modes.bottom + 12));
      expect(duration.left, closeTo(sheet.left + 20, 0.5));
      // A separate time bubble belongs on the map, outside the sheet.
      expect(
        find.descendant(
          of: find.byType(DirectionsBody),
          matching: find.text('3h 15m'),
        ),
        findsNothing,
      );
      final camera = tester.widget<AppMap>(find.byType(AppMap)).controller;
      final line = route.points
          .map((point) => camera.toScreen(point)!)
          .toList();
      for (final point in line) {
        expect(point.dy, inInclusiveRange(card.bottom, sheet.top - 22));
        expect(point.dx, inInclusiveRange(0, 360));
      }
      expect((line.first - line.last).distance, greaterThan(310));
      await choose(Icons.directions_car_rounded);
      expect(c.read(sessionProvider)!.route, same(route));
      expect(find.textContaining('Car route unavailable'), findsOneWidget);
      expect(startAction, findsOneWidget);
      await choose(Icons.directions_bus_rounded);
      expect(
        find.textContaining('Estimated from mapped transit lines'),
        findsOneWidget,
      );
      expect(find.text('Take bus 10'), findsOneWidget);
      expect(find.text('Check transit in Google Maps'), findsOneWidget);
      expect(c.read(sessionProvider)!.route, same(route));
      expect(requests, ['bicycle', 'scooter', 'motorcycle', 'car', 'transit']);
      Navigator.of(tester.element(find.text('Take bus 10'))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await choose(Icons.directions_car_rounded);
      expect(c.read(sessionProvider)!.travelMode, RoadMode.car);
      await choose(Icons.directions_bike_rounded);
      expect(c.read(sessionProvider)!.travelMode, RoadMode.bicycle);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
