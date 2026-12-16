import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/auth/password_recovery.dart';

void main() {
  testWidgets('recovery requires a matching password and retries errors', (tester) async {
    final saved = <String>[];
    await tester.pumpWidget(MaterialApp(home: PasswordRecovery(
      save: (value) async {
        saved.add(value);
        if (saved.length == 1) throw Exception('offline');
      },
      cancel: () async {},
    )));
    await tester.enterText(find.byType(TextField).first, 'test-passphrase');
    await tester.tap(find.text('Save password'));
    await tester.pump();
    expect(saved, isEmpty);
    expect(find.textContaining('do not match'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'test-passphrase');
    await tester.tap(find.text('Save password'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not update'), findsOneWidget);
    await tester.tap(find.text('Save password'));
    await tester.pump();
    expect(saved, ['test-passphrase', 'test-passphrase']);
  });
}
