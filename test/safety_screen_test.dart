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

    // A tap alone doesn't open the SOS choice; it needs a hold.
    final button = find.text('Hold for SOS');
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Emergency SOS'), findsOneWidget);
    expect(find.text('Call for help'), findsNothing);

    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(seconds: 3));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Calling a contact and calling 112 are separate, explicit choices.
    expect(find.text('Call for help'), findsOneWidget);
    expect(find.text('Call 112'), findsOneWidget);
    expect(find.text('Call Meera'), findsOneWidget);
  });
}
