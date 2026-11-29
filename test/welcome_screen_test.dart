import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/auth/sign_in_screen.dart';
import 'package:signalsafe/features/onboarding/welcome_screen.dart';

Widget _app(ProviderContainer c, Widget home) => UncontrolledProviderScope(
  container: c,
  child: MaterialApp.router(
    routerConfig: GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => home),
        GoRoute(path: '/map', builder: (_, _) => const Text('MAP')),
      ],
    ),
  ),
);

void main() {
  testWidgets('the tour walks four pages and ends on the community page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await tester.runAsync(() => c.read(catalogProvider.future));
    await tester.pumpWidget(_app(c, const WelcomeScreen()));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('1 of 4'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byType(FilledButton));
      for (var f = 0; f < 10; f++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(find.text('4 of 4'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget); // faded out, not removed

    expect(find.text('Drive with\nthe community'), findsOneWidget);
    expect(find.text('Airtel'), findsNothing); // no SIM picker any more

    await tester.tap(find.text('Let\'s go'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('MAP'), findsOneWidget);
  });

  testWidgets('sign-in switches between sign in and create account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await tester.pumpWidget(_app(c, const SignInScreen()));
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('Never drive into\na dead zone blind.'), findsOneWidget);
    expect(find.text('Your name'), findsNothing);
    await tester.tap(find.text('Create account').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Your name'), findsOneWidget);

    // Demo mode: a clear message instead of a crash.
    await tester.enterText(find.byType(TextFormField).at(1), 'a@b.co');
    await tester.enterText(find.byType(TextFormField).at(2), 'secret1');
    await tester.tap(find.text('Create account').last);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Accounts are off in demo mode.'), findsOneWidget);

    // Let the entrance animations' timers finish.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
