// Starts Supabase when it's configured and hands out repositories through
// Riverpod. In demo mode (no URL/key) every repository provider is null and
// the app keeps using the bundled mock data.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backend_config.dart';
import 'coverage_consent.dart';
import 'repositories.dart';

export 'backend_config.dart';
export 'repositories.dart';
export 'rows.dart';

/// Call once in `main()` before `runApp`. Returns true when connected.
Future<bool> initBackend([BackendConfig? config]) async {
  final c = config ?? BackendConfig.fromEnvironment();
  if (!c.isConfigured) return false;
  await Supabase.initialize(url: c.url, publishableKey: c.anonKey);
  await bindCoverageAccount(Supabase.instance.client, c.url);
  return true;
}

/// True once the Supabase client exists, even if restoring the saved login
/// is still going (or failed). See boot.dart.
bool backendClientReady() {
  try {
    return Supabase.instance.isInitialized;
  } catch (_) {
    return false; // Supabase.instance asserts in debug builds before init
  }
}

/// Live mode is stable across login restoration so Session never starts with demo data.
final backendEnabledProvider = Provider<bool>((ref) => false);

/// False while restoring login or when initialization failed.
final backendReadyProvider = Provider<bool>((ref) => true);

/// Null in demo mode or until the client is available.
final supabaseProvider = Provider<SupabaseClient?>((ref) {
  if (!ref.watch(backendEnabledProvider) || !ref.watch(backendReadyProvider)) {
    return null;
  }
  return Supabase.instance.client;
});

T? _repo<T>(Ref ref, T Function(SupabaseClient db) make) {
  final db = ref.watch(supabaseProvider);
  return db == null ? null : make(db);
}

final authRepositoryProvider = Provider<AuthRepository?>(
  (ref) => _repo(ref, AuthRepository.new),
);
final profileRepositoryProvider = Provider<ProfileRepository?>(
  (ref) => _repo(ref, ProfileRepository.new),
);
final savedPlacesRepositoryProvider = Provider<SavedPlacesRepository?>(
  (ref) => _repo(ref, SavedPlacesRepository.new),
);
final tripsRepositoryProvider = Provider<TripsRepository?>(
  (ref) => _repo(ref, TripsRepository.new),
);
final recentSearchesRepositoryProvider = Provider<RecentSearchesRepository?>(
  (ref) => _repo(ref, RecentSearchesRepository.new),
);
final contactsRepositoryProvider = Provider<ContactsRepository?>(
  (ref) => _repo(ref, ContactsRepository.new),
);
final communityRepositoryProvider = Provider<CommunityRepository?>(
  (ref) => _repo(ref, CommunityRepository.new),
);
final helpPointsRepositoryProvider = Provider<HelpPointsRepository?>(
  (ref) => _repo(ref, HelpPointsRepository.new),
);
final liveShareRepositoryProvider = Provider<LiveShareRepository?>(
  (ref) => _repo(ref, LiveShareRepository.new),
);
