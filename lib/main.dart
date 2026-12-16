import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'backend/backend.dart';
import 'boot.dart';
import 'core/crash_reporting.dart';
import 'core/local_store.dart';
import 'core/session.dart';
import 'maps/map_style.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Crash reports from real phones, when the build has a key. See
  // core/crash_reporting.dart.
  await runWithCrashReporting(() async {
    // Prepare local assets during storage and login restoration. The map
    // retries a failed warm-up, and Riverpod handles catalog errors.
    mapAssetsBase().ignore();
    final catalog = loadCatalog();
    catalog.ignore();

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
          catalogProvider.overrideWith((ref) => catalog),
          backendEnabledProvider.overrideWithValue(ready.online),
          localStoreProvider.overrideWithValue(ready.phone),
        ],
        child: const SignalSafeApp(),
      ),
    );
  });
}
