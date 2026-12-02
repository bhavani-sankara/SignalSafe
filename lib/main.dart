import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'backend/backend.dart';
import 'boot.dart';
import 'core/local_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Connects to the SignalSafe Supabase project. Run with
  // --dart-define=DEMO_MODE=true to use the bundled mock data instead.
  // Startup can't hang or fail the app: see boot.dart.
  final ready = await boot(
    initBackend: initBackend,
    backendReady: backendClientReady,
  );
  runApp(
    ProviderScope(
      overrides: [
        backendEnabledProvider.overrideWithValue(ready.online),
        localStoreProvider.overrideWithValue(ready.phone),
      ],
      child: const SignalSafeApp(),
    ),
  );
}
