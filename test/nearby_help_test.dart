import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/backend/help_points.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/core/location.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/map/map_screen.dart';
import 'package:signalsafe/features/map/nearby_towers.dart';
import 'package:signalsafe/maps/app_map.dart';
import 'package:signalsafe/maps/cell_towers.dart';
import 'package:signalsafe/theme/app_theme.dart';

const here = LatLng(17.386, 78.486);
const target = LatLng(17.388, 78.49);

const towerPoint = LatLng(17.389, 78.49);

class _TowerLookup extends CellTowerLookup {
  int calls = 0;
  @override
  Future<List<CellTower>> nearby(LatLng point) async {
    expect(point, here);
    if (++calls == 1) throw StateError('unavailable');
    return const [
      CellTower('2', LatLng(17.40, 78.49), 'Far mast', null),
      CellTower('1', towerPoint, 'Near mast', 'Operator A'),
    ];
  }
}

class _Points implements HelpPointsRepository {
  final calls = <List<String>?>[];
  bool fail = false;
  @override
  Future<List<HelpPointRow>> nearest(
    LatLng point, {
    List<String>? kinds,
    double maxKm = 25,
    int maxRows = 10,
  }) async {
    expect(point, here);
    expect(maxKm, 60);
    calls.add(kinds);
    if (fail) throw Exception('connection failed');
    return [
      HelpPointRow(
        id: 'osm:node/42',
        kind: kinds!.first,
        name: 'Nearby facility',
        subtitle: '',
        point: target,
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Gps implements LocationPlatform {
  bool granted = true;
  @override
  Future<bool> servicesOn() async => true;
  @override
  Future<LocationAccess> check() async =>
      granted ? LocationAccess.granted : LocationAccess.denied;
  @override
  Future<LatLng?> lastKnown() async => null;
  @override
  Future<LatLng?> current({Duration timeLimit = Duration.zero}) async => here;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'Towers uses GPS, retries, ranks pins and clears on deselection',
    (tester) async {
      await tester.runAsync(
        () =>
            (FontLoader('DM Sans')..addFont(
                  rootBundle.load('assets/fonts/dm_sans/DMSans-SemiBold.ttf'),
                ))
                .load(),
      );
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = _Points();
      final gps = _Gps()..granted = false;
      final lookup = _TowerLookup();
      final container = ProviderContainer(
        overrides: [
          locationPlatformProvider.overrideWithValue(gps),
          helpPointsRepositoryProvider.overrideWithValue(repo),
          towerLookupProvider.overrideWithValue(lookup),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      container.read(userLocationProvider.notifier).markAsked();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.of(Brightness.light),
            home: const MediaQuery(
              data: MediaQueryData(
                size: Size(360, 800),
                disableAnimations: true,
              ),
              child: MapScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, isEmpty);

      final towers = find.text('Towers');
      expect(
        tester.getTopRight(find.text('Hospitals')).dx,
        lessThan(tester.getTopLeft(towers).dx),
      );
      expect(tester.getTopRight(towers).dx, lessThanOrEqualTo(350));
      await tester.tap(towers);
      await tester.pumpAndSettle();
      expect(find.text('Locate me'), findsOneWidget);
      expect(lookup.calls, 0);
      gps.granted = true;
      await container.read(userLocationProvider.notifier).refresh();
      await tester.pumpAndSettle();
      expect(find.text('Cell tower data unavailable.'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Towers nearby'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Near mast')).dy,
        lessThan(tester.getTopLeft(find.text('Far mast')).dy),
      );
      bool hasPin() => tester
          .widget<AppMap>(find.byType(AppMap))
          .markers
          .any((m) => m.point == towerPoint);
      expect(hasPin(), isTrue);
      expect(repo.calls, isEmpty);
      await tester.tap(towers);
      await tester.pumpAndSettle();
      expect(find.text('Towers nearby'), findsNothing);
      expect(hasPin(), isFalse);
    },
  );

  test(
    'every category asks for road ranking, with real RPC fallback on failure',
    () async {
      final repo = _Points();
      final keys = <String>[];
      final container = ProviderContainer(
        overrides: [
          helpPointsRepositoryProvider.overrideWithValue(repo),
          placesAndRoutesProvider.overrideWithValue(
            PlacesAndRoutes((name, body) async {
              expect(name, 'nearest-help');
              expect(body['lat'], here.latitude);
              expect(body['lng'], here.longitude);
              keys.add((body['kinds'] as List).single);
              throw Exception('routing unavailable');
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      for (final kind in helpKinds) {
        final result = await container.read(
          nearbyHelpProvider((here: here, category: kind)).future,
        );
        expect(result.single.place.category, kind);
        expect(result.single.roadKm, isNull);
        expect(repo.calls.last, [kind]);
      }
      expect(keys, ['hospital', 'police', 'fuel', 'mechanic', 'pharmacy']);
      repo.fail = true;
      await expectLater(
        container.read(nearbyHelpProvider((here: here, category: null)).future),
        throwsException,
      );
    },
  );

  testWidgets(
    'GPS, chips, map, nearby list and directions use the same real POI',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = _Points();
      final gps = _Gps()..granted = false;
      final routes = <Map<String, dynamic>>[];
      final container = ProviderContainer(
        overrides: [
          backendEnabledProvider.overrideWithValue(true),
          locationPlatformProvider.overrideWithValue(gps),
          helpPointsRepositoryProvider.overrideWithValue(repo),
          placesAndRoutesProvider.overrideWithValue(
            PlacesAndRoutes((name, body) async {
              if (name == 'nearest-help') {
                final kind = (body['kinds'] as List).single;
                return {
                  'help': [
                    if (kind == 'police')
                      {
                        'id': 'osm:node/82',
                        'kind': kind,
                        'name': 'Central Police',
                        'lat': target.latitude,
                        'lng': target.longitude,
                        'distance_m': 500,
                        'roadKm': 1.4,
                        'driveMin': 6,
                      },
                  ],
                };
              }
              if (name != 'route') return {};
              routes.add(body);
              return {
                'routes': [
                  {
                    'points': [
                      for (final end in ['from', 'to'])
                        [body[end]['lat'], body[end]['lng']],
                    ],
                    'distanceKm': 1.4,
                    'durationMin': 6,
                    'steps': [],
                  },
                ],
              };
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      container.read(userLocationProvider.notifier).markAsked();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.of(Brightness.light),
            home: const MediaQuery(
              data: MediaQueryData(
                size: Size(412, 915),
                disableAnimations: true,
              ),
              child: MapScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.calls, isEmpty);
      await tester.tap(find.text('Hospitals'));
      await tester.pumpAndSettle();
      expect(find.text('Locate me'), findsOneWidget);
      gps.granted = true;
      await container.read(userLocationProvider.notifier).refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('No matching places'), findsOneWidget);
      await tester.tap(find.text('Hospitals'));
      await tester.pumpAndSettle();
      expect(repo.calls.single, helpKinds);
      await tester.ensureVisible(find.text('Police'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Police'));
      await tester.pumpAndSettle();
      expect(find.text('Central Police'), findsOneWidget);
      expect(find.text('1.4 km'), findsOneWidget);
      final map = tester.widget<AppMap>(find.byType(AppMap));
      expect(map.markers.any((m) => m.point == target), isTrue);
      await tester.tap(find.byTooltip('Map layers'));
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNWidgets(5));
      await tester.tap(find.text('Help points'));
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNothing);
      expect(
        tester
            .widget<AppMap>(find.byType(AppMap))
            .markers
            .any((m) => m.point == target),
        isFalse,
      );
      await tester.tap(find.text('Help points'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Police'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(ChoiceChip).first)).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Central Police'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Directions'));
      await tester.pumpAndSettle();
      final session = container.read(sessionProvider)!;
      expect(session.destination.point, target);
      expect(session.route.points.last, target);
      expect(routes.last['to'], {
        'lat': target.latitude,
        'lng': target.longitude,
      });
      await tester.tap(find.byTooltip('Swap start and destination'));
      await tester.pumpAndSettle();
      final reversed = container.read(sessionProvider)!;
      expect(routes.last['from'], routes.first['to']);
      expect(routes.last['to'], routes.first['from']);
      expect(reversed.origin.point, target);
      expect(reversed.destination.point, here);
      expect(reversed.route.points.first, target);
      expect(reversed.route.points.last, here);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
