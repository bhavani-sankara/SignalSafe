import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/profile/community_coverage.dart';
import 'package:signalsafe/backend/coverage_consent.dart';

class TestConsent implements CoverageConsent {
  final actions = <String>[];
  @override
  String get user => 'test-owner';
  @override
  Future<void> enroll(String owner) async {
    actions.add('enable');
  }

  @override
  Future<void> stop(
    String owner,
    String device, {
    required bool withdraw,
  }) async {
    actions.add(withdraw ? 'withdraw' : 'pause');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const channel = MethodChannel('signalsafe/community');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];
  var automatic = false;

  setUp(() {
    automatic = false;
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'enable') automatic = true;
      if (call.method == 'disable') automatic = false;
      if (call.method == 'status') {
        return {'automatic': automatic, 'paired': false, 'permitted': true};
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('opening settings neither opts in nor starts a trip', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () => showCommunityCoverage(context),
                child: const Text('Open'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Phone only'), findsOneWidget);
    expect(calls.map((c) => c.method), ['status']);
    await tester.tap(find.text('Record during navigation'));
    await tester.pumpAndSettle();
    expect(automatic, isTrue);
    await tester.tap(find.text('Record during navigation'));
    await tester.pumpAndSettle();
    expect(automatic, isFalse);
    await tester.ensureVisible(find.text('Recorder and sync settings'));
    await tester.tap(find.text('Recorder and sync settings'));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'recorder');
  });

  testWidgets(
    'contributions require explicit confirmation and can be withdrawn',
    (tester) async {
      final consent = TestConsent();
      coverageConsent = consent;
      addTearDown(() => coverageConsent = null);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showCommunityCoverage(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Contribute coverage'), findsOneWidget);
      expect(find.textContaining('Pair with'), findsNothing);
      for (final button in ['Cancel', 'I agree to share']) {
        await tester.tap(find.text('Contribute coverage'));
        await tester.pumpAndSettle();
        expect(consent.actions, isEmpty);
        await tester.ensureVisible(find.text(button));
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
      }
      expect(consent.actions, ['enable']);
      await tester.ensureVisible(find.text('Withdraw all contributions'));
      await tester.tap(find.text('Withdraw all contributions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Withdraw'));
      await tester.pumpAndSettle();
      expect(consent.actions, ['enable', 'withdraw']);
    },
  );

  testWidgets('arrival and disposal close only the owned session once', (
    tester,
  ) async {
    final contribution = NavigationContribution();
    contribution.start();
    contribution.start();
    contribution.finish();
    contribution.finish();
    await tester.pump();
    expect(calls.map((c) => c.method), ['begin', 'finish']);
    expect(calls.first.arguments, calls.last.arguments);
  });
}
