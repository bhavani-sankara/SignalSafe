import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backend/sync.dart';
import 'backend/backend.dart';
import 'features/auth/password_recovery.dart';
import 'core/session.dart';
import 'core/local_store.dart';
import 'core/sim.dart';
import 'core/startup.dart';
import 'router/app_router.dart';
import 'theme/app_theme.dart';

class SignalSafeApp extends ConsumerWidget {
  const SignalSafeApp({super.key});

  static final _light = AppTheme.of(Brightness.light);
  static final _dark = AppTheme.of(Brightness.dark);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keeps the Session and the database in step (no-op in demo mode).
    if (ref.watch(interfaceReadyProvider)) ref.watch(sessionSyncProvider);
    // Follows the SIM's network until the person picks one in Profile.
    ref.watch(simNetworkProvider);
    final dark = ref.watch(
      sessionProvider.select((session) => session?.darkMode),
    ) ?? ref.read(localStoreProvider).flag('appearance.dark');
    final recovery = ref.watch(recoveryProvider).asData?.value;
    if (recovery != null) {
      final auth = ref.read(authRepositoryProvider)!;
      return MaterialApp(
        theme: dark ? _dark : _light,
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
      theme: _light,
      darkTheme: _dark,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
