import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';
import 'package:signalsafe/widgets/text_prompt.dart';

void main() {
  testWidgets('adding a contact by hand saves it without crashing', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SafetyScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final before = container.read(sessionProvider)!.contacts.length;

    await tester.tap(find.text('Add').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Amma');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Phone'),
      '+91 98765 43210',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(container.read(sessionProvider)!.contacts.length, before + 1);
    await tester.scrollUntilVisible(find.text('Amma'), 180);
    expect(find.text('Amma'), findsOneWidget);
  });

  testWidgets('text prompt returns the text and closes cleanly', (
    tester,
  ) async {
    String? got;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => got = await showTextPrompt(
              context,
              title: 'Rename trip',
              initial: 'Old',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  Weekend drive ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(got, 'Weekend drive');
  });
}
