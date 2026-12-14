import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/map/offline_map_sheet.dart';
import 'package:signalsafe/features/trips/trips_screen.dart';
import 'package:signalsafe/core/session.dart';

void main() {
  setUp(() => rootBundle.evict('assets/mock/catalog.json'));
  testWidgets('an offline saved journey is listed only once', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: TripsScreen())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Hyderabad to Srisailam – Weekend Trip'), findsOneWidget);
    // The card says how long you'd be without your network, in minutes,
    // not an unexplained "68 signal" score.
    expect(find.textContaining('Offline plan'), findsNothing);
    expect(
      find.textContaining('54m with weak or no Jio signal'),
      findsOneWidget,
    );
    expect(find.text('Prepared offline'), findsNothing);
    // A saved server flag alone does not prove the map exists on this device.
    expect(find.text('Offline'), findsNothing);
    await tester.tap(find.text('Offline maps'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Open a saved trip'), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Hyderabad to Srisailam – Weekend Trip'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Recent searches'), 150);
    expect(find.text('Recent searches'), findsOneWidget);
  });

  testWidgets(
    'downloaded route keeps one primary action and Details in the menu',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          savedTripMapsProvider.overrideWith(
            (ref) async => {tripMapId('gachibowli', 'srisailam', 'nh765')},
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TripsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline maps'));
      await tester.pumpAndSettle();
      expect(find.text('Offline'), findsOneWidget);
      expect(find.text('Start'), findsOneWidget);
      expect(find.text('Details'), findsNothing);
      await tester.tap(find.byTooltip('Trip options'));
      await tester.pumpAndSettle();
      expect(find.text('Details'), findsOneWidget);
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
    },
  );
}
