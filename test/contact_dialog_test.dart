import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';
import 'package:signalsafe/widgets/text_prompt.dart';

// Saving a contact (or renaming a trip) used to dispose the text fields
// while the dialog was still animating out, which crashed the app with
// "_elements.contains(element)". These run the dialog all the way out.
void main() {
  testWidgets('adding a contact saves it and does not crash', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SafetyScreen()),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final before = container.read(sessionProvider)!.contacts.length;

    await tester.tap(find.text('Add').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Asha');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Phone'),
      '+91 90000 11111',
    );
    await tester.tap(find.text('Save'));
    // Run the whole exit animation and a few frames after it.
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull);
    final contacts = container.read(sessionProvider)!.contacts;
    expect(contacts.length, before + 1);
    expect(contacts.last.name, 'Asha');
    expect(contacts.last.phone, '+91 90000 11111');
  });

  testWidgets('promptText returns the text and closes cleanly', (tester) async {
    String? got;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => got = await promptText(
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
    await tester.enterText(find.byType(TextField), '  Weekend run  ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(got, 'Weekend run');
  });
}
