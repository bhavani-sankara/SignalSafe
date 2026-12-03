import 'package:flutter/foundation.dart' show kDebugMode;

/// Where the backend lives. Plain `flutter run` connects to the SignalSafe
/// project on Supabase. To point at another project, pass both values:
///
///     flutter run \
///       --dart-define=SUPABASE_URL=https://xyz.supabase.co \
///       --dart-define=SUPABASE_ANON_KEY=sb_publishable_...
///
/// To run offline on the bundled mock data instead:
///
///     flutter run --dart-define=DEMO_MODE=true
///
/// The publishable key is safe to ship in an app: Row Level Security in the
/// database decides what each user may read or write. Never put the secret
/// (service_role) key here.
class BackendConfig {
  const BackendConfig({required this.url, required this.anonKey});

  factory BackendConfig.fromEnvironment() => const BackendConfig(
    url: bool.fromEnvironment('DEMO_MODE')
        ? ''
        : String.fromEnvironment('SUPABASE_URL', defaultValue: defaultUrl),
    anonKey: bool.fromEnvironment('DEMO_MODE')
        ? ''
        : String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: defaultKey),
  );

  /// The hosted SignalSafe project (Mumbai).
  static const defaultUrl = 'https://qklgdscmtmfbgcfstyha.supabase.co';
  static const defaultKey = 'sb_publishable_SIrZ3U6hkaePHOn155YTuA_VlwmEoml';

  final String url;
  final String anonKey;

  /// True when both values are set; otherwise the app stays in demo mode.
  bool get isConfigured => url.isNotEmpty && anonKey.isNotEmpty;
}

/// Where Google sign-in and email links send people back to on a phone.
/// Must match the intent filter in AndroidManifest.xml and the redirect URL
/// list in the Supabase dashboard (Authentication → URL Configuration).
const authRedirectUrl = 'signalsafe://login-callback';

/// Test switches (simulated driving, fake signal loss) only show in debug
/// builds and the demo build, never in the app people install.
///
/// Hidden in the build used to record the help tour (TOUR_RECORDING), so the
/// clips show the app as people get it.
const showTestTools =
    (kDebugMode || bool.fromEnvironment('DEMO_MODE')) &&
    !bool.fromEnvironment('TOUR_RECORDING');
