/// Where the backend lives. Passed at build time so no keys sit in the code:
///
///     flutter run \
///       --dart-define=SUPABASE_URL=https://xyz.supabase.co \
///       --dart-define=SUPABASE_ANON_KEY=eyJ...
///
/// Without them the app runs in demo mode on the bundled mock data, exactly
/// as before. The anon key is safe to ship in an app: Row Level Security in
/// the database decides what each user may read or write.
class BackendConfig {
  const BackendConfig({required this.url, required this.anonKey});

  factory BackendConfig.fromEnvironment() => const BackendConfig(
    url: String.fromEnvironment('SUPABASE_URL'),
    anonKey: String.fromEnvironment('SUPABASE_ANON_KEY'),
  );

  final String url;
  final String anonKey;

  /// True when both values are set; otherwise the app stays in demo mode.
  bool get isConfigured => url.isNotEmpty && anonKey.isNotEmpty;
}

/// Where Google sign-in and email links send people back to on a phone.
/// Must match the intent filter in AndroidManifest.xml and the redirect URL
/// list in the Supabase dashboard (Authentication → URL Configuration).
const authRedirectUrl = 'signalsafe://login-callback';
