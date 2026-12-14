import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/community/community_screen.dart';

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
        child: const MaterialApp(home: CommunityScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('weak signal filter excludes strong reports and can be cleared', (
    tester,
  ) async {
    await openScreen(tester);
    final good = find.text('Solid indoor 5G near Wipro circle.');
    expect(good, findsOneWidget);
    await tester.tap(find.text('All networks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weak or none'));
    await tester.pumpAndSettle();
    expect(good, findsNothing);
    await tester.tap(find.text('Weak or none'));
    await tester.pumpAndSettle();
    expect(good, findsOneWidget);
  });

  testWidgets('flagging a report keeps its content readable', (tester) async {
    await openScreen(tester);

    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Flag as outdated').first);
    await tester.pumpAndSettle();

    expect(find.text('Flagged as possibly outdated'), findsOneWidget);
    // Opens on your own network (Jio in the sample data), newest first.
    expect(find.text('Solid indoor 5G near Wipro circle.'), findsOneWidget);
    expect(find.text('BSNL surprisingly usable in town.'), findsNothing);

    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.text('Remove flag'), findsOneWidget);
  });
}
