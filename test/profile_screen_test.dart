import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/profile/profile_screen.dart';

void main() {
  testWidgets('dark theme switch is available and updates its selected state', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ProfileScreen()),
      ),
    );
    await tester.pumpAndSettle();

    Switch switchFor(String label) => tester.widget<Switch>(
      find.descendant(
        of: find.ancestor(
          of: find.text(label),
          matching: find.byType(MergeSemantics),
        ),
        matching: find.byType(Switch),
      ),
    );

    // Only the setting that matters stays: your SIM, set from a small sheet.
    // Route ranking lives on the Drive sheet, travel mode was unused.
    expect(find.text('Your SIM'), findsOneWidget);
    expect(find.text('How you travel'), findsNothing);
    expect(find.text('Best signal'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Dark theme'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(switchFor('Dark theme').value, isFalse);
    await tester.tap(find.text('Dark theme'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(sessionProvider)?.darkMode, isTrue);

    await tester.scrollUntilVisible(
      find.text('Stay near services'),
      -240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Stay near services'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(container.read(sessionProvider)?.avoidLongBlackspots, isTrue);
    expect(container.read(sessionProvider)?.stayNearServices, isTrue);
  });
}
