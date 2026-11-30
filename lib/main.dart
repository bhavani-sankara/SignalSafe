import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'backend/backend.dart';
import 'core/local_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Connects to the SignalSafe Supabase project. Run with
  // --dart-define=DEMO_MODE=true to use the bundled mock data instead.
  final online = await initBackend();
  final phone = LocalStore(await PrefsKeyValue.open());
  runApp(
    ProviderScope(
      overrides: [
        backendEnabledProvider.overrideWithValue(online),
        localStoreProvider.overrideWithValue(phone),
      ],
      child: const SignalSafeApp(),
    ),
  );
}
