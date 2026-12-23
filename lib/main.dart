import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'signal/history.dart';
import 'signal/signal_provider.dart';
import 'backend/backend.dart';
import 'boot.dart';
import 'core/crash_reporting.dart';
import 'core/local_store.dart';
import 'core/models.dart' show Catalog;
import 'core/session.dart';
import 'core/sim.dart';
import 'core/startup.dart';
import 'maps/map_style.dart';

Future<void> main() async {
  Startup.begin();
  final binding = WidgetsFlutterBinding.ensureInitialized();
  // Crash reports from real phones, when the build has a key. See
  // core/crash_reporting.dart.
  await runWithCrashReporting(() async {
    // Prepare local assets during storage and login restoration. The map
    // retries a failed warm-up, and Riverpod handles catalog errors.
    mapAssetsBase().ignore();
    final history = HistoricalSignal.load();
    Catalog? loaded;
    final catalog = loadCatalog().then((value) {
      Startup.mark('catalog');
      loaded = value;
      return value;
    });
    catalog.ignore();

    // Connects to the SignalSafe Supabase project. Run with
    // --dart-define=DEMO_MODE=true to use the bundled mock data instead.
    // Startup can't hang or fail the app: see boot.dart.
    final ready = await boot(
      initBackend: initBackend,
      backendReady: backendClientReady,
    );
    Startup.mark('storage');
    final look = ready.phone.flag('appearance.dark')
        ? MapLook.dark
        : MapLook.light;
    onlineMapStyle(look).ignore();
    final config = BackendConfig.fromEnvironment();
    final login = FutureProvider<bool>((ref) => ready.online);
    final region = FutureProvider<void>((ref) => ready.regionReady);
    final frame = FutureProvider<void>(
      (ref) => binding.waitUntilFirstFrameRasterized,
    );
    binding.waitUntilFirstFrameRasterized.then(
      (_) => Startup.mark('first-frame'),
    );
    ready.online.then((_) => Startup.mark('backend'));
    ready.regionReady.then((_) => Startup.mark('region'));
    final snapshot = await history;
    const useHistory = String.fromEnvironment('SIGNAL_SOURCE', defaultValue: 'history') == 'history';
    if (useHistory && config.isConfigured && config.url == BackendConfig.defaultUrl) {
      await snapshot.startSync(cloud: true);
    }
    runApp(
      ProviderScope(
        overrides: [
          if (config.isConfigured && useHistory)
            signalProvider.overrideWithValue(snapshot),
          catalogProvider.overrideWith((ref) => loaded ?? catalog),
          backendEnabledProvider.overrideWithValue(config.isConfigured),
          backendReadyProvider.overrideWith(
            (ref) => ref.watch(login).value == true,
          ),
          regionReadyProvider.overrideWith((ref) => ref.watch(region).hasValue),
          interfaceReadyProvider.overrideWith(
            (ref) => ref.watch(frame).hasValue,
          ),
          localStoreProvider.overrideWithValue(ready.phone),
        ],
        child: const SignalSafeApp(),
      ),
    );
  });
}
