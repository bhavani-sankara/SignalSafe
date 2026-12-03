import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/auth/sign_in_screen.dart';
import 'package:signalsafe/features/onboarding/tour_clip.dart';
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

/// Sign-up that asks for email confirmation, like the live project.
class _ConfirmingAuth implements AuthRepository {
  final resent = <String>[];
  @override
  Future<bool> signUpWithEmail({
    required String email,
    required String password,
    String? name,
    String? redirectTo,
  }) async => false;
  @override
  Future<void> resendConfirmation({
    required String email,
    String? redirectTo,
  }) async => resent.add(email);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  // No video plugin in widget tests: the tour shows each clip's still.
  setUpAll(() => TourClip.useVideo = false);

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

  testWidgets('after sign-up you can resend the confirmation email', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final auth = _ConfirmingAuth();
    final c = ProviderContainer(
      overrides: [authRepositoryProvider.overrideWithValue(auth)],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(_app(c, const SignInScreen()));
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Create account').first);
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextFormField).at(1), 'a@b.co');
    await tester.enterText(find.byType(TextFormField).at(2), 'secret1');
    await tester.tap(find.text('Create account').last);
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Check your inbox'), findsOneWidget);
    expect(find.textContaining('Check your spam folder'), findsOneWidget);
    await tester.tap(find.text('Resend email'));
    await tester.pump();
    expect(auth.resent, ['a@b.co']);
    expect(find.text('Sent again. You can resend in 60 s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Sent again. You can resend in 59 s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 60));
    expect(find.text('Resend email'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
