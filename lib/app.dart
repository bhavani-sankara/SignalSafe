import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backend/sync.dart';
import 'backend/backend.dart';
import 'features/auth/password_recovery.dart';
import 'core/session.dart';
import 'core/sim.dart';
import 'router/app_router.dart';
import 'theme/app_theme.dart';

class SignalSafeApp extends ConsumerWidget {
  const SignalSafeApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keeps the Session and the database in step (no-op in demo mode).
    ref.watch(sessionSyncProvider);
    // Follows the SIM's network until the person picks one in Profile.
    ref.watch(simNetworkProvider);
    final dark = ref.watch(
      sessionProvider.select((session) => session?.darkMode ?? false),
    );
    final recovery = ref.watch(recoveryProvider).asData?.value;
    if (recovery != null) {
      final auth = ref.read(authRepositoryProvider)!;
      return MaterialApp(
        theme: AppTheme.of(dark ? Brightness.dark : Brightness.light),
        home: PasswordRecovery(
          key: ValueKey(recovery),
          save: (password) async {
            if (auth.currentUser?.id != recovery) throw StateError('Session expired');
            await auth.changePassword(password);
            if (context.mounted) ref.invalidate(recoveryProvider);
          },
          cancel: () async {
            await auth.signOut();
            if (context.mounted) ref.invalidate(recoveryProvider);
          },
        ),
      );
    }
    return MaterialApp.router(
      title: 'SignalSafe',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: messengerKey,
      theme: AppTheme.of(Brightness.light),
      darkTheme: AppTheme.of(Brightness.dark),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
