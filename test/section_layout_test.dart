import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/community/community_screen.dart';
import 'package:signalsafe/features/profile/profile_screen.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';
import 'package:signalsafe/features/trips/trips_screen.dart';
import 'package:signalsafe/theme/app_theme.dart';

void main() {
  // A cached asset future belongs to the previous test's fake clock.
  setUp(() => rootBundle.evict('assets/mock/catalog.json'));

  for (final screen in const [
    TripsScreen(),
    SafetyScreen(),
    CommunityScreen(),
    ProfileScreen(),
  ]) {
    testWidgets('${screen.runtimeType} fits a small phone in dark mode', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(catalogProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: AppTheme.of(Brightness.dark), home: screen),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView).first, const Offset(0, -480));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
