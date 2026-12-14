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
    // The card says how long you'd be without your network, in minutes,
    // not an unexplained "68 signal" score.
    expect(find.textContaining('Offline plan'), findsNothing);
    expect(
      find.textContaining('54m with weak or no Jio signal'),
      findsOneWidget,
    );
    expect(find.text('Prepared offline'), findsNothing);
    expect(find.text('Recent searches'), findsOneWidget);
    // A saved server flag alone does not prove the map exists on this device.
    expect(find.text('Offline'), findsNothing);
    await tester.tap(find.text('Offline maps'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Open a saved trip'), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Hyderabad to Srisailam – Weekend Trip'), findsOneWidget);
  });
}
