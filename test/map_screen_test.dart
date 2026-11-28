import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/assistant/assistant_screen.dart';
import 'package:signalsafe/features/map/map_screen.dart';
import 'package:signalsafe/theme/app_theme.dart';
import 'package:signalsafe/widgets/spring_sheet.dart';

Future<ProviderContainer> _pumpMap(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 915);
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
              builder: (c, s) => AssistantScreen(
                initialQuestion: s.uri.queryParameters['q'],
              ),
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
  testWidgets('community report map markers expose accessible targets', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pumpMap(tester);

    final polygons = tester.widget<PolygonLayer>(find.byType(PolygonLayer));
    expect(polygons.polygons, isNotEmpty);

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
    // No extra directions button: "Where to?" does that job.
    expect(find.byTooltip('Directions'), findsNothing);
    expect(find.byType(SpringSheet), findsOneWidget);
    // Opens tucked at the bottom: only the "Signal near you" strip shows,
    // with a one-line readout for every network and no trip content.
    expect(
      tester.getTopLeft(find.text('Signal near you')).dy,
      greaterThan(750),
    );
    expect(find.textContaining('Airtel strong'), findsOneWidget);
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

  testWidgets('directions runs the staged reveal and shows network scores', (
    tester,
  ) async {
    final container = await _pumpMap(tester);
    // Open the sheet, then ask Signal Check for the trip.
    await tester.fling(
      find.text('Signal near you'),
      const Offset(0, -300),
      1500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.tap(find.textContaining('to Srisailam?'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('best-signal route'), findsOneWidget);
    await tester.tap(find.text('Show the route'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Skeleton first, the from/to card replaces the search pill.
    expect(find.text('Finding the best-signal route…'), findsOneWidget);
    expect(find.byTooltip('Swap start and destination'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Finding the best-signal route…'), findsNothing);
    expect(find.text('Drive'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Avoid blackspots'), findsOneWidget);
    // Networks only: no "All" tab in directions.
    expect(find.text('All'), findsNothing);
    expect(find.text('Airtel'), findsWidgets);

    // Network tabs switch the operator.
    await tester.tap(find.text('Airtel').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(sessionProvider)?.operatorFilter, 'airtel');
    await tester.tap(find.text('Jio').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(sessionProvider)?.operatorFilter, 'jio');

    // Back returns to explore.
    await tester.tap(find.byTooltip('Back'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Where to?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a quick flick up takes the sheet to full and hides search', (
    tester,
  ) async {
    await _pumpMap(tester);
    final sheet = tester.state(find.byType(SpringSheet));
    expect(sheet, isNotNull);
    // Peek → half → full, one flick per detent.
    await tester.fling(
      find.text('Signal near you'),
      const Offset(0, -300),
      1500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Gachibowli to Srisailam?'), findsOneWidget);
    expect(find.text('Signal right here'), findsOneWidget);
    expect(find.text('Your trip'), findsNothing);
    await tester.fling(
      find.text('Gachibowli to Srisailam?'),
      const Offset(0, -300),
      1500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Signal near you'), findsOneWidget);
    expect(find.byTooltip('Show map'), findsOneWidget);
    // Search chrome has faded out and no longer takes taps.
    final opacity = tester.widget<Opacity>(
      find.ancestor(of: find.text('Where to?'), matching: find.byType(Opacity)).first,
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
      find.text('Signal right here'),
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
}
