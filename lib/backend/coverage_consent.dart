import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backend_config.dart';

const coverageChannel = MethodChannel('signalsafe/community');
const coverageNotice = 'india-v1';

/// The foreground Supabase session approves a device-specific write credential.
/// Neither the access token nor the refresh token is passed to Android jobs.
class CoverageConsent {
  CoverageConsent(this.client);
  final SupabaseClient client;

  String? get user => client.auth.currentUser?.id;

  Future<void> identify() async {
    try {
      await coverageChannel.invokeMethod<void>('identity', user ?? '');
    } on PlatformException {
      // Android versions older than 12 can still use SignalSafe.
    } on MissingPluginException {
      // No Android recorder on web and in widget tests.
    }
  }

  Future<Map<String, dynamic>> command(
    String action,
    String owner, [
    String device = '',
  ]) async {
    if (user != owner) throw StateError('Account changed');
    final result = await client
        .rpc(
          'coverage_consent',
          params: {
            'action': action,
            'device': device,
            'notice_version': coverageNotice,
          },
        )
        .timeout(const Duration(seconds: 15));
    if (user != owner) throw StateError('Account changed');
    return Map<String, dynamic>.from(result as Map);
  }

  Future<void> enroll(String owner) async {
    if (owner != user) throw StateError('Account changed');
    final hash = await coverageChannel.invokeMethod<String>(
      'prepareSharing',
      owner,
    );
    if (hash == null) throw StateError('Device unavailable');
    final decision = await command('enable', owner, hash);
    if (decision['enabled'] != true) throw StateError('Consent rejected');
    await coverageChannel.invokeMethod<void>('activateSharing', hash);
  }

  Future<void> stop(
    String owner,
    String device, {
    required bool withdraw,
  }) async {
    if (owner != user) throw StateError('Account changed');
    await coverageChannel.invokeMethod<void>('stopSharing', owner);
    await command(withdraw ? 'withdraw' : 'pause', owner, device);
  }
}

CoverageConsent? coverageConsent;
StreamSubscription<AuthState>? _identity;

Future<void> bindCoverageAccount(SupabaseClient client, String url) async {
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      url != BackendConfig.defaultUrl)
    return;
  await _identity?.cancel();
  final consent = CoverageConsent(client);
  coverageConsent = consent;
  _identity = client.auth.onAuthStateChange.listen((_) {
    unawaited(consent.identify());
  }, onError: (Object _) {});
  await consent.identify();
}
