import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/theme/app_theme.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';

void main() {
  setUp(() => rootBundle.evict('assets/mock/catalog.json'));

  testWidgets('empty contact rows share insets and align with the divider', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 875);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = LocalStore(MemoryKeyValue());
    await store.saveContacts([]);
    final container = ProviderContainer(
      overrides: [localStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    await container.read(catalogProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.of(Brightness.light),
          home: const SafetyScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pick = find.widgetWithText(ListTile, 'Choose from contacts');
    final manual = find.widgetWithText(ListTile, 'Type a number');
    final card = find.ancestor(of: pick, matching: find.byType(Material)).first;
    final bounds = tester.getRect(card);
    for (final row in [pick, manual]) {
      final avatar = find.descendant(
        of: row,
        matching: find.byType(CircleAvatar),
      );
      expect(tester.getTopLeft(avatar).dx, bounds.left + 16);
      final arrow = find.descendant(
        of: row,
        matching: find.byWidget(tester.widget<ListTile>(row).trailing!),
      );
      expect(tester.getTopRight(arrow).dx, bounds.right - 16);
    }
    final divider = find.descendant(of: card, matching: find.byType(Divider));
    final line = tester.widget<Divider>(divider);
    for (final label in ['Choose from contacts', 'Type a number']) {
      expect(
        tester.getTopLeft(find.text(label)).dx,
        bounds.left + line.indent!,
      );
    }
    expect(line.endIndent, 16);
    await tester.tap(manual);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'Phone'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('safety screen has no demo wording and a held SOS', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(catalogProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SafetyScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Demo mode'), findsNothing);
    expect(find.textContaining('demo'), findsNothing);
    expect(find.text('Sharing live'), findsNothing);
    // Emergency numbers come from the country data.
    expect(find.text('112'), findsOneWidget);

    // Holding SOS opens the SOS screen: see sos_test.dart.
    expect(find.text('Hold for SOS'), findsOneWidget);
  });
}
