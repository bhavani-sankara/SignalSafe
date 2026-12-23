import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/navigation/navigation_screen.dart';
import 'package:signalsafe/theme/app_theme.dart';

void main() {
  for (final live in [false, true]) {
    testWidgets('only live navigation owns a recorder session (live=$live)', (
      tester,
    ) async {
      const channel = MethodChannel('signalsafe/community');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final container = ProviderContainer(
        overrides: [
          backendEnabledProvider.overrideWithValue(live),
          catalogProvider.overrideWith((ref) async => Catalog.fromJson(
            jsonDecode(File('assets/mock/catalog.json').readAsStringSync())
                as Map<String, dynamic>,
          )),
        ],
      );
      addTearDown(container.dispose);
      await container.read(catalogProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.of(Brightness.light),
            home: const NavigationScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(calls.map((call) => call.method), live ? ['begin', 'finish'] : []);
      if (live) expect(calls.first.arguments, calls.last.arguments);
    });
  }

  testWidgets('navigation shows guidance, connectivity, and dock actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(catalogProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.of(Brightness.light),
          home: const NavigationScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Head south on the Outer Ring Road'), findsOneWidget);
    expect(find.text('Then'), findsOneWidget);
    expect(find.text('All networks: Good'), findsOneWidget);
    expect(find.text('Toward Srisailam'), findsNothing);
    expect(find.text('Mannanur – Dornala forest'), findsOneWidget);
    // Simulated driving is a test tool (debug and demo builds only).
    expect(find.text('Simulate drive'), findsOneWidget);
    expect(find.byTooltip('End navigation'), findsOneWidget);

    container.read(sessionProvider.notifier).update((s) => s.copyWith(
      notify: s.notify.copyWith(lossRestore: false, blackspots: false),
    ));
    await tester.pump();
    expect(find.text('All networks: Good'), findsNothing);
    container.read(sessionProvider.notifier).update((s) => s.copyWith(
      notify: s.notify.copyWith(lossRestore: true, blackspots: true),
    ));
    await tester.pump();

    await tester.tap(find.byTooltip('Expand route details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Route connectivity'), findsOneWidget);

    await tester.tap(find.text('Simulate drive'));
    await tester.pump();
    expect(find.text('Pause simulation'), findsOneWidget);
    await tester.tap(find.text('Pause simulation'));
    await tester.pump();
  });
}
