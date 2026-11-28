import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/trips/trips_screen.dart';

void main() {
  testWidgets('an offline saved journey is listed only once', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: TripsScreen())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Hyderabad to Srisailam – Weekend Trip'), findsOneWidget);
    // The signal strip and offline note live on the Details screen now,
    // and the card has no unexplained "68 signal" badge.
    expect(find.textContaining('Offline plan'), findsNothing);
    expect(find.text('54 min low/no signal on this route'), findsNothing);
    expect(find.textContaining(' signal'), findsNothing);
    expect(find.text('Prepared offline'), findsNothing);
  });
}
