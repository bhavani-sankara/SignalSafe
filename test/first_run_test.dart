import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/router/app_router.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/assistant/assistant_screen.dart';
import 'package:signalsafe/features/map/map_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Back closes a tab, then the route on the Map branch', (tester) async {
    // The map's location halo keeps scheduling frames while visible.
    Future<void> advanceTransition() async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final router = container.read(routerProvider);
    addTearDown(router.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await advanceTransition();
    container.read(sessionProvider.notifier).update((s) => s.copyWith(destinationId: 'srisailam'));
    container.read(directionsRequestProvider.notifier).open();
    await advanceTransition();
    router.go('/profile');
    await advanceTransition();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/profile');
    await tester.binding.handlePopRoute();
    await advanceTransition();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/map');
    expect(find.byTooltip('Swap start and destination'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await advanceTransition();
    expect(find.text('Where to?'), findsOneWidget);
  });

  testWidgets('fresh installs and old intro bookmarks open the map', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final router = container.read(routerProvider);
    addTearDown(router.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump();
    expect(find.byType(MapScreen), findsOneWidget);
    router.go('/welcome');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(router.routerDelegate.currentConfiguration.uri.path, '/map');
    expect(find.byType(MapScreen), findsOneWidget);
  });

  testWidgets('no trip until a destination is picked, and ideas follow', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    final first = container.read(sessionProvider)!;

    // First launch: no trip, so nothing mentions the bundled demo trip.
    expect(first.hasTrip, isFalse);
    final ideas = signalCheckIdeas(first);
    expect(ideas.join(' '), isNot(contains('Srisailam')));
    expect(ideas.join(' '), isNot(contains('Gachibowli')));
    expect(ideas.first, contains('right here'));

    // Unrelated changes don't make a trip.
    expect(first.copyWith(darkMode: true).hasTrip, isFalse);

    // Picking a destination does.
    final planned = first.copyWith(destinationId: 'srisailam');
    expect(planned.hasTrip, isTrue);
    expect(signalCheckIdeas(planned).first, contains('Srisailam'));
  });

  testWidgets('an unknown network is "my network", never an assumed name', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    final s = container.read(sessionProvider)!;
    final unknown = signalCheckIdeas(s, networkKnown: false).join(' ');
    expect(unknown, contains('my network'));
    expect(unknown, isNot(contains('Jio')));
    final known = signalCheckIdeas(s.copyWith(preferredOperator: 'airtel'));
    expect(known.join(' '), contains('Airtel'));
  });
}
