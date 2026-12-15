import 'dart:io';

import 'package:signalsafe/maps/offline_maps.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/map/offline_map_sheet.dart';
import 'package:signalsafe/features/trips/trips_screen.dart';
import 'package:signalsafe/core/session.dart';

SavedMap pack(String id) => SavedMap(
  id: id,
  name: 'Hyderabad to Srisailam',
  file: File('unused'),
  sizeBytes: 2048,
  savedAt: null,
  tileCount: 1,
);

void main() {
  setUp(() => rootBundle.evict('assets/mock/catalog.json'));
  testWidgets('an offline saved journey is listed only once', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [savedMapsProvider.overrideWith((ref) async => [])],
        child: const MaterialApp(home: TripsScreen()),
      ),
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
    expect(find.textContaining('Open Directions'), findsOneWidget);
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
          savedMapsProvider.overrideWith(
            (ref) async => [
              pack(tripMapId('gachibowli', 'srisailam', 'nh765')),
            ],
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
      expect(find.textContaining('2 KB'), findsOneWidget);
      expect(find.text('Hyderabad to Srisailam'), findsNothing);
      expect(find.text('Start'), findsOneWidget);
      expect(find.text('Details'), findsNothing);
      await tester.tap(find.byTooltip('Trip options'));
      await tester.pumpAndSettle();
      expect(find.text('Details'), findsOneWidget);
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
    },
  );

  testWidgets('device maps remain visible without any saved trips', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        savedMapsProvider.overrideWith(
          (ref) async => [pack('direct_download')],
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
    container
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(trips: []));
    await tester.pumpAndSettle();
    expect(find.text('Hyderabad to Srisailam'), findsOneWidget);
    expect(find.text('No saved trips yet'), findsNothing);
    await tester.tap(find.text('Offline maps'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 KB'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete map'));
    await tester.pumpAndSettle();
    expect(find.text('Delete downloaded map?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Hyderabad to Srisailam'), findsOneWidget);
  });
}
