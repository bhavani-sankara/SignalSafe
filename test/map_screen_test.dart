import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/assistant/assistant_screen.dart';
import 'package:signalsafe/features/map/map_screen.dart';
import 'package:signalsafe/maps/app_map.dart';
import 'package:signalsafe/theme/app_theme.dart';
import 'package:signalsafe/widgets/spring_sheet.dart';

Future<ProviderContainer> _pumpMap(
  WidgetTester tester, {
  Size size = const Size(412, 915),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.runAsync(() => container.read(catalogProvider.future));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: AppTheme.of(Brightness.light),
        routerConfig: GoRouter(
          routes: [
            GoRoute(path: '/', builder: (c, s) => const MapScreen()),
            GoRoute(
              path: '/assistant',
              builder: (c, s) =>
                  AssistantScreen(initialQuestion: s.uri.queryParameters['q']),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  return container;
}

void main() {
  testWidgets('My location moves closer and respects a closer manual zoom', (tester) async {
    await _pumpMap(tester);
    final camera = tester.widget<AppMap>(find.byType(AppMap)).controller;
    await tester.tap(find.byTooltip('My location'));
    await tester.pump();
    expect(camera.zoom, 16.5);
    await camera.moveTo(const LatLng(17, 78), 18);
    await tester.tap(find.byTooltip('My location'));
    await tester.pump();
    expect(camera.zoom, 18);
  });

  testWidgets('Opening directions frames the selected route above the sheet', (tester) async {
    final c = await _pumpMap(tester);
    c.read(sessionProvider.notifier).update((s) => s.copyWith(destinationId: 'srisailam'));
    c.read(directionsRequestProvider.notifier).open();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    final session = c.read(sessionProvider)!;
    final camera = tester.widget<AppMap>(find.byType(AppMap)).controller;
    final sheet = tester.widget<SpringSheet>(find.byType(SpringSheet)).controller;
    final visible = Rect.fromLTRB(19, 105, 393, 915 - sheet.height);
    for (final p in [session.origin.point, ...session.route.points, session.destination.point]) {
      expect(visible.contains(camera.toScreen(p)!), isTrue, reason: 'Point outside route preview: $p');
    }
    expect(camera.toScreen(session.destination.point)!.dy, greaterThan(145));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Sheet follows the drag until the user moves the map', (tester) async {
    final c = await _pumpMap(tester);
    c.read(sessionProvider.notifier).update((s) => s.copyWith(destinationId: 'srisailam'));
    c.read(directionsRequestProvider.notifier).open();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 600));
    final app = tester.widget<AppMap>(find.byType(AppMap));
    final camera = app.controller;
    final sheet = tester.widget<SpringSheet>(find.byType(SpringSheet)).controller;
    final halfZoom = camera.zoom!;
    final halfCenter = camera.center!;
    final drag = await tester.startGesture(Offset(205, 915 - sheet.height + 12));
    await drag.moveBy(const Offset(0, -30));
    await tester.pump();
    await drag.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(camera.zoom!, lessThan(halfZoom));
    final duringDrag = camera.zoom!;
    await drag.moveBy(const Offset(0, -45));
    await tester.pump();
    expect(camera.zoom!, lessThan(duringDrag));
    await drag.up();
    Future<void> snap(SheetDetent target) async {
      sheet.snapTo(target);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
    }
    await snap(SheetDetent.full);
    expect(camera.zoom!, greaterThan(halfZoom - 1.5));
    await snap(SheetDetent.peek);
    expect(camera.zoom!, greaterThanOrEqualTo(halfZoom));
    expect(camera.center, isNot(halfCenter));
    await snap(SheetDetent.half);
    expect(camera.zoom!, closeTo(halfZoom, .01));
    app.onUserMove!();
    const selected = LatLng(17.41, 78.5);
    await camera.moveTo(selected, 16);
    await snap(SheetDetent.peek);
    await snap(SheetDetent.full);
    expect(camera.center, selected);
    expect(camera.zoom, 16);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Back closes directions and restores the previous camera', (tester) async {
    final c = await _pumpMap(tester);
    final camera = tester.widget<AppMap>(find.byType(AppMap)).controller;
    const before = LatLng(17.42, 78.42);
    await camera.moveTo(before, 17);
    c.read(sessionProvider.notifier).update((s) => s.copyWith(destinationId: 'srisailam'));
    c.read(directionsRequestProvider.notifier).open();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.byTooltip('Swap start and destination'), findsOneWidget);
    await tester.binding.handlePopRoute();
    // Explore has a repeating location halo. Advance the return transition.
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.byTooltip('Swap start and destination'), findsNothing);
    expect(find.text('Where to?'), findsOneWidget);
    expect(camera.center, before);
    expect(camera.zoom, 17);
  });

  testWidgets('community report map markers expose accessible targets', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pumpMap(tester);

    final map = tester.widget<AppMap>(find.byType(AppMap));
    expect(map.areas, isNotEmpty);

    // Reports near the start of the trip are on screen in explore mode.
    final marker = find.bySemanticsLabel(RegExp('signal report, Jio'));
    expect(marker, findsWidgets);
    expect(tester.getRect(marker.first).size, const Size(48, 48));
    expect(find.byTooltip('Map layers'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('explore opens on the search pill and an around-you sheet', (
    tester,
  ) async {
    await _pumpMap(tester);
    expect(find.text('Where to?'), findsOneWidget);
    expect(find.byTooltip('Directions'), findsOneWidget);
    expect(find.byType(SpringSheet), findsOneWidget);
    // Opens tucked at the bottom: only the title strip shows, about your
    // own network, with no carrier-by-carrier comparison.
    expect(
      tester.getTopLeft(find.text('Check a route before you go')).dy,
      greaterThan(750),
    );
    expect(find.text('See where Jio drops on the way'), findsOneWidget);
    expect(find.textContaining('Airtel'), findsNothing);
    expect(find.text('Gachibowli'), findsNothing);
    expect(find.text('Continue your trip'), findsNothing);
    // The assistant chip leads the chip row, like Google's "Ask Maps", and
    // opens the Signal Check chat, where you can type anything.
    await tester.tap(find.bySemanticsLabel(RegExp('^Signal Check')));
    await tester.pumpAndSettle();
    expect(find.text('Ask about signal…'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'nearest hospital');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Closest hospitals'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'directions runs the staged reveal and talks about your network',
    (tester) async {
      final container = await _pumpMap(tester);
      // Pick a destination (as search would), then ask Signal Check about it.
      container
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(destinationId: 'srisailam'));
      await tester.pump();
      await tester.fling(
        find.text('Check a route before you go'),
        const Offset(0, -300),
        1500,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.textContaining('way to Srisailam?'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('selected route'), findsOneWidget);
      await tester.tap(find.text('Show the route'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // The routes are already loaded: the sheet shows them straight away,
      // no pretend "finding" placeholder, and the from/to card replaces the
      // search pill.
      expect(find.text('Finding the best-signal route…'), findsNothing);
      expect(find.byTooltip('Swap start and destination'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Drive · arrive around'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1600));
      // The chart's offscreen axis label also reads 'Start'.
      expect(find.text('Start').hitTestable(), findsOneWidget);
      // The sheet is about your network: no carrier tabs, no scores.
      expect(container.read(sessionProvider)?.operatorFilter, 'jio');
      expect(find.text('Airtel'), findsNothing);
      expect(find.textContaining('with weak or no Jio signal'), findsOneWidget);

      // Back returns to explore.
      await tester.tap(find.byTooltip('Back'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Where to?'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a quick flick up takes the sheet to full and hides search', (
    tester,
  ) async {
    // A shorter phone, so the sheet's list is long enough to glide.
    await _pumpMap(tester, size: const Size(412, 700));
    final sheet = tester.state(find.byType(SpringSheet));
    expect(sheet, isNotNull);
    // Peek → half → full, one flick per detent.
    await tester.fling(
      find.text('Check a route before you go'),
      const Offset(0, -300),
      1500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    // First run: no trip yet, so the ideas are about where you are and
    // never the bundled demo trip.
    expect(find.text('How\'s my signal right here?'), findsOneWidget);
    expect(find.textContaining('Srisailam'), findsNothing);
    expect(find.text('Your trip'), findsNothing);
    await tester.fling(
      find.text('How\'s my signal right here?'),
      const Offset(0, -300),
      1500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Check a route before you go'), findsOneWidget);
    expect(find.byTooltip('Show map'), findsOneWidget);
    // Search chrome has faded out and no longer takes taps.
    final opacity = tester.widget<Opacity>(
      find
          .ancestor(of: find.text('Where to?'), matching: find.byType(Opacity))
          .first,
    );
    expect(opacity.opacity, 0);

    // At full, a flick scrolls the content and keeps gliding the same way
    // after the finger lifts (it used to fling back to the top).
    final scrollables = find.byType(Scrollable);
    ScrollPosition? body;
    for (var i = 0; i < scrollables.evaluate().length; i++) {
      final p = tester.state<ScrollableState>(scrollables.at(i)).position;
      if (p.axis == Axis.vertical && p.maxScrollExtent > 0) body = p;
    }
    expect(body, isNotNull);
    // The flick that opened the sheet carries on into the list, so start
    // this check from the top.
    body!.jumpTo(0);
    await tester.pump();
    await tester.fling(
      find.text('Help points nearby'),
      const Offset(0, -120),
      2000,
    );
    final atRelease = body.pixels;
    expect(atRelease, greaterThan(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(body.pixels, greaterThan(atRelease));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('tapping a place the map draws opens it, with a red pin', (
    tester,
  ) async {
    final container = await _pumpMap(tester);
    final map = tester.widget<AppMap>(find.byType(AppMap));
    final center = map.controller.center!;
    final pharmacy = LatLng(center.latitude - 0.03, center.longitude + 0.05);
    final town = LatLng(center.latitude - 0.05, center.longitude + 0.09);
    AppMap.debugStandInFeatures = [
      MapFeature(
        name: 'Apollo Pharmacy',
        kind: 'pharmacy',
        point: pharmacy,
        isPlaceName: false,
      ),
      MapFeature(
        name: 'Kondapur',
        kind: 'suburb',
        point: town,
        isPlaceName: true,
      ),
    ];
    addTearDown(() => AppMap.debugStandInFeatures = const []);

    await tester.tapAt(map.controller.toScreen(pharmacy)!);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Apollo Pharmacy'), findsWidgets);
    // Says what it is and where, from the names on the map: no lookup.
    expect(find.textContaining('Pharmacy'), findsWidgets);
    expect(find.text('Near Kondapur'), findsOneWidget);
    expect(
      find.byKey(ValueKey('picked-${pharmacy.latitude},${pharmacy.longitude}')),
      findsOneWidget,
    );

    // Google-style actions, no photos/ratings/directory.
    expect(find.text('Directions'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(find.byTooltip('Share'), findsOneWidget);
    expect(find.byTooltip('Save'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);
    // One spot's signal isn't shown: what matters is along the route.
    expect(find.textContaining('signal here'), findsNothing);

    // Directions (offline here) plans the trip to it.
    await tester.tap(find.text('Directions'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final s = container.read(sessionProvider)!;
    expect(s.destination.name, 'Apollo Pharmacy');
    expect(s.destination.point, pharmacy);
    expect(find.byTooltip('Swap start and destination'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long-press drops a pin with coordinates', (tester) async {
    await _pumpMap(tester);
    final map = tester.widget<AppMap>(find.byType(AppMap));
    final center = map.controller.center!;
    final spot = map.controller.toScreen(
      LatLng(center.latitude - 0.04, center.longitude - 0.06),
    )!;
    await tester.longPressAt(spot);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Dropped pin'), findsWidgets);
    expect(find.byTooltip('Copy coordinates'), findsOneWidget);
    expect(find.text('Directions'), findsOneWidget);

    // Closing the sheet takes the pin away again.
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Dropped pin'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('picked-'),
      ),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
