import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/profile/profile_screen.dart';

void main() {
  // A cached asset future belongs to the previous test's fake clock.
  setUp(() => rootBundle.evict('assets/mock/catalog.json'));

  Future<ProviderContainer> openScreen(WidgetTester tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(catalogProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ProfileScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('settings search filters rows and can be cleared', (
    tester,
  ) async {
    await openScreen(tester);
    await tester.tap(find.byTooltip('Search settings'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'tHeMe');
    await tester.pumpAndSettle();
    expect(find.text('Dark theme'), findsOneWidget);
    expect(find.text('Your network'), findsNothing);
    await tester.enterText(find.byType(TextField), 'zzzzzz');
    await tester.pumpAndSettle();
    expect(find.text('No matching settings'), findsOneWidget);
    await tester.tap(find.byTooltip('Close search'));
    await tester.pumpAndSettle();
    expect(find.text('Your network'), findsOneWidget);
  });

  testWidgets('dark theme switch is available and updates its selected state', (
    tester,
  ) async {
    final container = await openScreen(tester);
    Switch switchFor(String label) => tester.widget<Switch>(
      find.descendant(
        of: find.ancestor(
          of: find.text(label),
          matching: find.byType(MergeSemantics),
        ),
        matching: find.byType(Switch),
      ),
    );

    // Only the setting that matters stays: your network, set from a small
    // sheet. Route ranking lives on the Drive sheet, travel mode was unused.
    expect(find.text('Your network'), findsOneWidget);
    expect(find.text('Your SIM'), findsNothing);
    // Saved places live on Trips only.
    expect(find.text('Saved places'), findsNothing);
    expect(find.text('How you travel'), findsNothing);
    expect(find.text('Best signal'), findsNothing);

    await tester.scrollUntilVisible(find.text('Dark theme'), 200);
    await tester.pumpAndSettle();
    expect(switchFor('Dark theme').value, isFalse);
    await tester.tap(find.text('Dark theme'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(sessionProvider)?.darkMode, isTrue);

    // Route choices live only on the Drive sheet chips now.
    expect(find.text('Avoid long blackspots'), findsNothing);
    expect(find.text('Stay near services'), findsNothing);
  });
}
