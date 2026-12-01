import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';

void main() {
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
