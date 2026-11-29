import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'backend/backend.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Connects to Supabase only when SUPABASE_URL / SUPABASE_ANON_KEY are
  // passed with --dart-define; otherwise the app runs in demo mode.
  final online = await initBackend();
  runApp(
    ProviderScope(
      overrides: [backendEnabledProvider.overrideWithValue(online)],
      child: const SignalSafeApp(),
    ),
  );
}
