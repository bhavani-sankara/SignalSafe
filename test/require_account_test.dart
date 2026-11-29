import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:signalsafe/backend/account.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/features/auth/require_account.dart';

var done = false;

Widget _app(List overrides) => ProviderScope(
  overrides: [...overrides],
  child: MaterialApp.router(
    routerConfig: GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Consumer(
            builder: (context, ref, _) {
              // The app keeps this alive (sync listens to it); do the same.
              ref.watch(currentAccountProvider);
              return TextButton(
                onPressed: () async {
                  final ok = await requireAccount(context, ref, 'Why: trips');
                  if (ok) done = true;
                },
                child: const Text('Save trip'),
              );
            },
          ),
        ),
        GoRoute(
          path: '/sign-in',
          builder: (c, s) =>
              Scaffold(body: Text(s.uri.queryParameters['reason'] ?? '')),
        ),
      ],
    ),
  ),
);

void main() {
  setUp(() => done = false);

  testWidgets('demo mode never asks to sign in', (tester) async {
    await tester.pumpWidget(_app([]));
    await tester.tap(find.text('Save trip'));
    await tester.pumpAndSettle();
    expect(done, isTrue);
  });

  testWidgets('signed out with a backend: goes to sign-in with the reason', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app([
        backendEnabledProvider.overrideWithValue(true),
        accountProvider.overrideWith((ref) => Stream.value(null)),
      ]),
    );
    await tester.tap(find.text('Save trip'));
    await tester.pumpAndSettle();
    expect(find.text('Why: trips'), findsOneWidget);
    expect(done, isFalse);
  });

  testWidgets('signed in: goes straight ahead', (tester) async {
    await tester.pumpWidget(
      _app([
        backendEnabledProvider.overrideWithValue(true),
        accountProvider.overrideWith(
          (ref) => Stream.value(const Account(id: 'u1')),
        ),
      ]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save trip'));
    await tester.pumpAndSettle();
    expect(done, isTrue);
  });
}
