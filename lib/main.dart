import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'backend/backend.dart';
import 'core/local_store.dart';
import 'core/region.dart';
import 'core/sim.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Connects to the SignalSafe Supabase project. Run with
  // --dart-define=DEMO_MODE=true to use the bundled mock data instead.
  final online = await initBackend();
  final phone = LocalStore(await PrefsKeyValue.open());
  // Which network the SIM is on, so the app can pick it for the person.
  // Every country's networks and emergency numbers (tool/build_regions.py).
  loadRegions(await rootBundle.loadString('assets/regions.json'));
  detectedSim = await readSim();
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
