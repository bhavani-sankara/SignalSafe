import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/navigation/drive_camera.dart';
import 'package:signalsafe/features/navigation/navigation_screen.dart';
import 'package:signalsafe/maps/app_map.dart';
import 'package:signalsafe/maps/map_style.dart';
import 'package:signalsafe/theme/app_theme.dart';

class _Gps extends GeolocatorPlatform {
  final fixes = StreamController<Position>.broadcast();
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) =>
      fixes.stream;
  void send(LatLng point, double course, {double accuracy = 4, int age = 0}) {
    fixes.add(
      Position(
        latitude: point.latitude,
        longitude: point.longitude,
        timestamp: DateTime.now().subtract(Duration(seconds: age)),
        accuracy: accuracy,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: course,
        headingAccuracy: 5,
        speed: 15,
        speedAccuracy: 1,
        hasSpeed: true,
        hasHeading: true,
        hasHeadingAccuracy: true,
      ),
    );
  }
}

void main() {
  test(
    'heading crosses north by the short arc and does not spin at a stop',
    () {
      final heading = DriveHeading();
      void fix(double course, double speed) => heading.update(
        point: const LatLng(17, 78),
        speed: speed,
        course: course,
        uncertainty: 5,
        accuracy: 4,
        road: 90,
      );
      fix(355, 12);
      fix(5, 12);
      expect(heading.degrees, closeTo(0, .1));
      fix(170, 0);
      expect(heading.degrees, closeTo(0, .1));
      expect(headingDelta(5, 355), -10);
      fix(90, 13);
      expect(heading.degrees, greaterThan(70));
    },
  );
  test('poor course falls back to road and then displacement', () {
    const start = LatLng(17, 78);
    const east = LatLng(17, 78.002);
    final heading = DriveHeading();
    void fix(LatLng p) => heading.update(
      point: p,
      speed: 10,
      course: 180,
      uncertainty: 75,
      accuracy: 4,
      road: 0,
    );
    fix(start);
    expect(heading.degrees, 0);
    fix(east);
    expect(heading.degrees, closeTo(76.5, 1));
    expect(roadBearing([start, start, east], 0), closeTo(90, .1));
    expect(roadBearing([start, east], 1), isNull);
    heading.loseFix();
    fix(start);
    expect(heading.degrees, lessThan(20));
  });
  test('zoom widens on highways and closes in near a turn', () {
    expect(driveZoom(90, null), lessThan(driveZoom(25, null)));
    expect(driveZoom(90, .08), greaterThan(driveZoom(90, .5)));
  });
  for (final dark in [false, true]) {
    testWidgets('drive controls follow the app theme, dark = $dark', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.of(dark ? Brightness.dark : Brightness.light),
            home: const NavigationScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      AppMap map() => tester.widget<AppMap>(find.byType(AppMap));
      expect(map().look, dark ? MapLook.dark : MapLook.light);
      final camera = map().controller;
      expect(camera.pitch, 52);
      final marker = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == 'Your position',
      );
      expect(tester.getCenter(marker).dy, greaterThan(450));
      expect(tester.getSize(marker), const Size.square(38));
      Transform arrow() => tester.widget<Transform>(
        find.descendant(of: marker, matching: find.byType(Transform)).first,
      );
      expect(arrow().transform.isIdentity(), isTrue);
      final startZoom = camera.zoom!;
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pumpAndSettle();
      expect(camera.zoom!, greaterThan(startZoom));
      expect(find.text('Re-center'), findsNothing);
      map().onUserMove!();
      await tester.pumpAndSettle();
      await camera.moveTo(
        camera.center!,
        startZoom,
        bearing: camera.bearing,
        pitch: camera.pitch,
      );
      map().onSettled!();
      await tester.pumpAndSettle();
      expect(find.text('Re-center'), findsNothing);
      expect(camera.zoom!, closeTo(startZoom, .02));
      await tester.tap(find.byTooltip('Keep north up'));
      await tester.pumpAndSettle();
      expect(camera.bearing, 0);
      expect(camera.pitch, 0);
      expect(arrow().transform.isIdentity(), isFalse);
      await tester.tap(find.byTooltip('Follow driving direction'));
      await tester.pumpAndSettle();
      expect(camera.pitch, 52);
      expect(camera.bearing, isNot(0));
      await tester.tap(find.byTooltip('Show full route'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Re-center'));
      await tester.pumpAndSettle();
      expect(camera.pitch, 52);
      map().onUserMove!();
      await tester.pumpAndSettle();
      expect(find.text('Re-center'), findsOneWidget);
      await tester.tap(find.text('Re-center'));
      await tester.pumpAndSettle();
      for (final size in [
        const Size(320, 568),
        const Size(740, 360),
        const Size(412, 915),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Expand route details'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Collapse route details'));
        await tester.pumpAndSettle();
      }
    });
  }
  testWidgets('live camera holds on bad GPS, resumes and follows course', (
    tester,
  ) async {
    final gps = _Gps();
    final old = GeolocatorPlatform.instance;
    GeolocatorPlatform.instance = gps;
    addTearDown(() async {
      GeolocatorPlatform.instance = old;
      await gps.fixes.close();
    });
    final container = ProviderContainer(
      overrides: [
        backendEnabledProvider.overrideWithValue(true),
        placesAndRoutesProvider.overrideWithValue(
          PlacesAndRoutes(
            (name, body) async => {
              'routes': [
                {
                  'distanceKm': 165.0,
                  'durationMin': 193,
                  'points': [
                    [17.7, 78.4],
                    [17.7, 78.41],
                    [16.07, 78.86],
                  ],
                  'steps': [
                    {'text': 'Head east on the new route', 'distanceKm': 165.0},
                  ],
                },
              ],
            },
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.of(Brightness.light),
          home: const NavigationScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final camera = tester.widget<AppMap>(find.byType(AppMap)).controller;
    final points = container.read(sessionProvider)!.route.points;
    final point = points[points.length ~/ 2];
    gps.send(point, 92);
    await tester.pumpAndSettle();
    expect(camera.center, point);
    expect(camera.bearing, 92);
    gps.send(points.first, 178, accuracy: 120);
    await tester.pumpAndSettle();
    expect(camera.center, point);
    expect(camera.bearing, 92);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    gps.send(points.last, 185);
    await tester.pumpAndSettle();
    expect(camera.center, points.last);
    expect(camera.bearing, greaterThan(160));
    // Three off-route fixes over six seconds trigger a fresh route.
    const detour = LatLng(17.7, 78.4);
    for (final age in [8, 4, 0]) {
      gps.send(detour, 90, age: age);
      await tester.pumpAndSettle();
    }
    expect(container.read(sessionProvider)!.route.points.first, detour);
    expect(camera.center, detour);
    expect(camera.bearing, closeTo(90, .1));
    expect(camera.pitch, 52);
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(camera.center, detour);
    expect(find.text('Waiting for GPS'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
