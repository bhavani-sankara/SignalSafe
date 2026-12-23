import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show FunctionsFetchException, FunctionsHttpException;
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/backend.dart' show backendEnabledProvider;
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/core/location.dart';
import 'package:signalsafe/core/geo.dart' show splitByWeight;
import 'package:signalsafe/features/map/route_signal.dart';
import 'package:signalsafe/theme/app_theme.dart';
import 'package:signalsafe/core/models.dart' show JourneyRoute, RoadMode;
import 'package:signalsafe/features/map/route_details.dart' show routeSteps;
import 'package:signalsafe/features/navigation/route_progress.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/map/live_routes.dart';
import 'package:signalsafe/features/map/search_screen.dart';
import 'package:signalsafe/signal/signal_provider.dart';

class FakeSignal implements SignalProvider {
  /// No signal south of 16.5°N, good north of it.
  @override
  String levelAt(LatLng p, String op) =>
      p.latitude < 16.5 ? 'none' : (op == 'vi' ? 'weak' : 'good');
  @override
  Map<String, String> levelsAt(LatLng p) => {};
  @override
  List<String> alongRoute(r, op) => [];
}

PlannedRoute line(
  double fromLat,
  double toLat, {
  int n = 21,
  String road = 'NH765',
}) => PlannedRoute(
  distanceKm: (fromLat - toLat).abs() * 111,
  durationMin: 120,
  points: [
    for (var i = 0; i < n; i++)
      LatLng(fromLat + (toLat - fromLat) * i / (n - 1), 78.5),
  ],
  steps: [
    RouteStep('Head south on Outer Ring Road', 10),
    RouteStep('Turn right onto $road', 100),
    RouteStep('Arrive at destination', 0),
  ],
);

void main() {
  test(
    'instructions survive saved snapshots and use distance, not coverage bins',
    () {
      final r = journeyFromPlanned(
        line(17, 16),
        id: 'live-1',
        signal: FakeSignal(),
      );
      final saved = JourneyRoute.fromJson(r.copyWith().toJson());
      expect(
        routeSteps(saved, 'jio', 'Home').map((s) => s.text),
        line(17, 16).steps.map((s) => s.text),
      );
      expect(upcomingTurn(saved, 0).index, 0);
      expect(upcomingTurn(saved, 5 / 111).km, closeTo(5, .01));
      expect(upcomingTurn(saved, 11 / 111).index, 2);
      expect(
        JourneyRoute.fromJson(saved.toJson()..remove('maneuvers')).maneuvers,
        isEmpty,
      );
    },
  );

  test('foreground position uses distance along uneven geometry and measures deviation', () {
    const points = [LatLng(17, 78), LatLng(17.001, 78), LatLng(17.010, 78)];
    final fix = RouteProgress.locate(points, const LatLng(17.005, 78.001))!;
    expect(fix.fraction, closeTo(.5, .001));
    expect(fix.offsetMeters, inInclusiveRange(105, 108));
    expect(fix.pointFraction, greaterThan(.7));
    expect(
      RouteProgress.locate([points.first, points.first], points.first),
      isNull,
    );
  });

  test('a short drive keeps its total time and distance across segments', () {
    final trip = journeyFromPlanned(
      PlannedRoute(
        distanceKm: 1.4,
        durationMin: 2,
        points: line(17, 16.99).points,
        steps: const [],
      ),
      id: 'short',
      signal: FakeSignal(),
    );
    expect(
      trip.segments.fold<double>(0, (km, s) => km + s.km),
      closeTo(1.4, .00001),
    );
    expect(trip.segments.fold<int>(0, (min, s) => min + s.min), 2);
  });

  test('road names come from the longest stretches', () {
    expect(
      mainRoads([
        const RouteStep('Turn left onto SH 20', 5),
        const RouteStep('Continue on NH765', 80),
        const RouteStep('Keep right onto SH 20', 30),
        const RouteStep('Arrive', 0),
      ]),
      ['NH765', 'SH 20'],
    );
  });

  test('a line is split into even stretches that share end points', () {
    final pts = [for (var i = 0; i <= 100; i++) LatLng(17 - i * 0.01, 78)];
    final parts = stretches(pts, count: 4);
    expect(parts, hasLength(4));
    expect(parts.first.first, pts.first);
    expect(parts.last.last, pts.last);
    for (var i = 1; i < parts.length; i++) {
      expect(parts[i].first, parts[i - 1].last);
    }
  });

  test('coverage boundaries use distance even on unevenly sampled roads', () {
    final slices = splitByWeight(
      const [LatLng(0, 0), LatLng(0, .01), LatLng(0, 1)],
      [1, 2, 1],
    );
    expect(slices, hasLength(3));
    expect(slices.first.last.longitude, closeTo(.25, .001));
    expect(slices[1].last.longitude, closeTo(.75, .001));
    expect(slices[1].first, slices.first.last);
    expect(slices.last.last, const LatLng(0, 1));
  });

  test(
    'operator changes recolour the route and measured outages stay solid',
    () {
      final route = journeyFromPlanned(
        line(17.4, 16),
        id: 'test',
        signal: FakeSignal(),
        operators: ['jio', 'vi'],
      );
      for (final palette in [SignalPalette.light, SignalPalette.dark]) {
        final good = signalRouteLines(route, 'jio', palette);
        final weak = signalRouteLines(route, 'vi', palette);
        expect(good[1].color, routeSignalColor('good', palette));
        expect(weak[1].color, routeSignalColor('weak', palette));
        expect(weak[1].dashed, isFalse);
        expect(good.last.dashed, isFalse);
        expect(good.last.color, routeSignalColor('none', palette));
        expect(
          signalRouteLines(route, 'missing', palette)[1].color,
          routeSignalColor('unknown', palette),
        );
        expect(good.first.points.last, route.points.last);
        expect(
          signalRouteLines(
            route,
            'jio',
            palette,
            progress: .5,
          ).first.points.last,
          isNot(route.points.last),
        );
      }
    },
  );

  test(
    'sample data stays stable across searches and varies by network',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(catalogProvider.future);
      final signal = container.read(signalProvider);
      JourneyRoute create(String id) =>
          journeyFromPlanned(line(17.4, 16, n: 2), id: id, signal: signal);
      final route = create('one');
      final other = create('two');
      final jio = route.segments.map((s) => s.levelFor('jio')).toList();
      expect(jio.toSet(), {'good', 'moderate', 'weak', 'none'});
      expect(other.segments.map((s) => s.levelFor('jio')), orderedEquals(jio));
      expect(
        route.segments.map((s) => s.levelFor('airtel')),
        isNot(orderedEquals(jio)),
      );
    },
  );

  test('real routes get signal per stretch from the signal provider', () {
    final routes = journeysFromPlanned(
      [line(17.4, 16.0), line(17.4, 16.9, road: 'SH 20')],
      signal: FakeSignal(),
      operators: const ['jio', 'vi'],
    );
    final long = routes[0];
    final short = routes[1];
    expect(long.name, 'Via NH765');
    expect(long.via, 'Outer Ring Road');
    expect(long.segments, hasLength(8));
    expect(long.segments.first.levelFor('jio'), 'good');
    expect(long.segments.first.levelFor('vi'), 'weak');
    expect(long.segments.first.levelFor('all'), 'good');
    expect(long.segments.last.levelFor('all'), 'none');
    for (final s in routes) {
      final pct = s.stats['all']!.values.fold<int>(0, (a, b) => a + b);
      expect(pct, inInclusiveRange(98, 102));
      expect(
        s.segments.fold<double>(0, (a, x) => a + x.km),
        closeTo(s.distanceKm, 0.5),
      );
    }
    expect(long.outlook, contains('no signal'));
    expect(short.outlook, contains('whole way'));
    // The fully covered route is the recommended one.
    expect(short.recommended, isTrue);
    expect(long.recommended, isFalse);
  });

  group('search screen online', () {
    late List<String> calls;
    late Completer<void> routeGate;
    Object? routeError;

    Future<ProviderContainer> open(WidgetTester tester) async {
      calls = [];
      routeGate = Completer<void>()..complete();
      final api = PlacesAndRoutes((name, body) async {
        calls.add(name);
        if (name == 'search') {
          return {
            'places': [
              {
                'id': 'node/42',
                'name': 'Mallela Theertham',
                'subtitle': 'Waterfall · Nagarkurnool, Telangana',
                'category': 'tourism',
                'lat': 16.31,
                'lng': 78.69,
              },
            ],
            'source': 'Geoapify',
          };
        }
        await routeGate.future;
        if (routeError != null) throw routeError!;
        return {
          'mode': body['mode'],
          'routes': [
            {
              'distanceKm': 152.4,
              'durationMin': 210,
              'points': [
                [17.44, 78.35],
                [16.9, 78.5],
                [16.31, 78.69],
              ],
              'steps': [
                {'text': 'Turn right onto NH765', 'distanceKm': 140},
              ],
            },
          ],
        };
      });
      final container = ProviderContainer(
        overrides: [
          placesAndRoutesProvider.overrideWithValue(api),
          // Location allowed, phone in Gachibowli.
          locationPlatformProvider.overrideWithValue(_Here()),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (c, s) => const Scaffold(body: Text('map')),
          ),
          GoRoute(path: '/search', builder: (c, s) => const SearchScreen()),
        ],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      router.push('/search');
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('finds places anywhere and opens real roads to them', (
      tester,
    ) async {
      routeError = null;
      final container = await open(tester);
      await tester.enterText(find.byType(TextField), 'mallela');
      await tester.pump();
      expect(find.text('Searching…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(calls, ['search']);
      expect(find.text('Mallela Theertham'), findsOneWidget);
      // The free plans require crediting the search service and OSM.
      expect(
        find.text('Search by Geoapify · © OpenStreetMap contributors'),
        findsOneWidget,
      );

      await tester.tap(find.text('Mallela Theertham'));
      await tester.pumpAndSettle();
      expect(calls, ['search', 'route']);
      expect(find.text('map'), findsOneWidget);

      final s = container.read(sessionProvider)!;
      expect(s.destination.name, 'Mallela Theertham');
      expect(s.catalog.routes.single.id, startsWith('live-'));
      expect(s.route.name, 'Via NH765');
      expect(s.route.distanceKm, 152.4);
      expect(s.recents.first, 'Mallela Theertham');
    });

    testWidgets('a rider can request bicycle directions directly in search', (tester) async {
      routeError = null;
      final container = await open(tester);
      await tester.tap(find.text('Bicycle'));
      await tester.enterText(find.byType(TextField), 'mallela');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mallela Theertham'));
      await tester.pumpAndSettle();
      expect(calls, ['search', 'route']);
      expect(container.read(sessionProvider)!.travelMode, RoadMode.bicycle);
    });

    testWidgets('Back discards an in-flight route during search exit', (
      tester,
    ) async {
      routeError = null;
      final container = await open(tester);
      final before = container.read(sessionProvider)!;
      routeGate = Completer<void>();
      await tester.enterText(find.byType(TextField), 'mallela');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mallela Theertham'));
      await tester.pump();
      expect(calls, ['search', 'route']);
      await tester.binding.handlePopRoute();
      routeGate.complete();
      await tester.pumpAndSettle();
      expect(find.text('map'), findsOneWidget);
      final after = container.read(sessionProvider)!;
      expect(after.destinationId, before.destinationId);
      expect(after.catalog.routes, before.catalog.routes);
      expect(after.recents, before.recents);
    });

    for (final (why, error, says) in [
      (
        'no internet',
        const FunctionsFetchException() as Object,
        'You\'re offline. Connect to the internet to get routes to Mallela Theertham.',
      ),
      (
        'server error',
        const FunctionsHttpException(status: 502) as Object,
        'Couldn\'t load routes to Mallela Theertham right now. Try again in a moment.',
      ),
    ]) {
      testWidgets('$why for routes: stays on search and says so', (
        tester,
      ) async {
        routeError = error;
        final container = await open(tester);
        final before = container.read(sessionProvider)!;
        await tester.enterText(find.byType(TextField), 'mallela');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mallela Theertham'));
        await tester.pumpAndSettle();
        expect(find.text(says), findsOneWidget);
        expect(find.byType(SearchScreen), findsOneWidget);
        final s = container.read(sessionProvider)!;
        expect(s.destinationId, before.destinationId);
        expect(
          s.catalog.routes.map((r) => r.id),
          before.catalog.routes.map((r) => r.id),
        );
      });
    }
  });

  _searchWithoutGps();
}

void _searchWithoutGps() {
  testWidgets(
    'before a GPS fix: ranks near the map on screen, shows no made-up km',
    (tester) async {
      final asked = <Map<String, dynamic>>[];
      final api = PlacesAndRoutes((name, body) async {
        asked.add(body);
        return {
          'places': [
            {
              'id': 'node/7',
              'name': 'India Gate',
              'subtitle': 'New Delhi, Delhi, India',
              'category': 'amenity',
              'lat': 28.6129,
              'lng': 77.2295,
            },
          ],
          'source': 'Geoapify',
        };
      });
      const delhi = LatLng(28.61, 77.21);
      final container = ProviderContainer(
        overrides: [
          backendEnabledProvider.overrideWithValue(true),
          placesAndRoutesProvider.overrideWithValue(api),
          // Location not allowed: no fix, so the session still sits on the
          // bundled catalog's Gachibowli spot.
          locationPlatformProvider.overrideWithValue(_NoGps()),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      container.read(searchAreaProvider.notifier).set(delhi);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SearchScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'india gate');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(asked.single['lat'], delhi.latitude);
      expect(asked.single['lng'], delhi.longitude);
      // Not "1,100 km" from a demo spot the person has never been to.
      expect(find.text('New Delhi, Delhi, India'), findsOneWidget);
      expect(find.textContaining('km'), findsNothing);
    },
  );
}

class _NoGps implements LocationPlatform {
  @override
  Future<bool> servicesOn() async => true;
  @override
  Future<LocationAccess> check() async => LocationAccess.denied;
  @override
  Future<LocationAccess> request() async => LocationAccess.denied;
  @override
  Future<LatLng?> lastKnown() async => null;
  @override
  Future<LatLng?> current({Duration timeLimit = Duration.zero}) async => null;
  @override
  Future<bool> openAppSettings() async => true;
  @override
  Future<bool> openLocationSettings() async => true;
}

class _Here implements LocationPlatform {
  static const point = LatLng(17.4401, 78.3489);
  @override
  Future<bool> servicesOn() async => true;
  @override
  Future<LocationAccess> check() async => LocationAccess.granted;
  @override
  Future<LocationAccess> request() async => LocationAccess.granted;
  @override
  Future<LatLng?> lastKnown() async => point;
  @override
  Future<LatLng?> current({Duration timeLimit = Duration.zero}) async => point;
  @override
  Future<bool> openAppSettings() async => true;
  @override
  Future<bool> openLocationSettings() async => true;
}
