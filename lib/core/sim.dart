// Which mobile network this phone's SIM is on, so nobody has to pick it.
//
// Android tells every app the SIM's network code (MCC-MNC, like 405-857),
// its name ("Jio 4G") and its country, without any permission. iOS and the
// web don't, so there we fall back to the phone's country setting and let
// the person pick.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'local_store.dart';
import 'region.dart';
import 'session.dart';

class SimInfo {
  const SimInfo({this.code, this.name, this.countryIso});

  /// MCC-MNC with a dash, e.g. '405-857'. Null when there's no SIM.
  final String? code;

  /// What the SIM calls its network, e.g. 'Jio 4G'.
  final String? name;

  /// Two-letter country code in upper case, e.g. 'IN'.
  final String? countryIso;

  /// The id the app and database use for this network: the Indian names
  /// the database uses, else the network the code belongs to in
  /// assets/regions.json, else the code itself.
  String? get operatorId => code == null
      ? null
      : (indianFamily(code!) ?? networkForCode(code!) ?? code);

  /// A short, readable name: 'Jio' rather than 'Jio 4G', or the SIM's own
  /// name for networks we don't have a label for.
  String? get label {
    final n = name?.trim();
    if (n == null || n.isEmpty) return code;
    return n.replaceAll(RegExp(r'\s*(2G|3G|4G|5G|LTE|VoLTE)\s*$'), '').trim();
  }
}

/// Filled in once at startup by [readSim]. Null until then, on iOS, on the
/// web, and on phones without a SIM.
SimInfo? detectedSim;

const _channel = MethodChannel('signalsafe/sim');

/// Asks Android for the SIM's network. Never throws.
Future<SimInfo?> readSim() async {
  // Previews and screenshots on the web, where there's no SIM to read:
  // --dart-define=FAKE_SIM=234-15|Vodafone UK|GB
  const fake = String.fromEnvironment('FAKE_SIM');
  if (fake.isNotEmpty) {
    final p = fake.split('|');
    return SimInfo(
      code: p[0],
      name: p.length > 1 ? p[1] : null,
      countryIso: p.length > 2 ? p[2] : null,
    );
  }
  try {
    final m = await _channel.invokeMapMethod<String, Object?>('info');
    if (m == null) return null;
    final code = dashedCode(m['simCode'] as String?);
    if (code == null) return null;
    final country = (m['simCountry'] as String?)?.trim().toUpperCase();
    return SimInfo(
      code: code,
      name: m['simName'] as String?,
      countryIso: country == null || country.isEmpty ? null : country,
    );
  } on Object {
    return null; // iOS, web, tests, or a phone that refuses
  }
}

/// '40445' -> '404-45'. Null for anything that isn't 5 or 6 digits.
String? dashedCode(String? raw) {
  final s = raw?.trim() ?? '';
  if (!RegExp(r'^\d{5,6}$').hasMatch(s)) return null;
  return '${s.substring(0, 3)}-${s.substring(3)}';
}

/// The Indian network a code belongs to, matching `network_family` in the
/// database (supabase/migrations/..._signal_coverage.sql). Null otherwise.
String? indianFamily(String code) {
  if (code == '405-840' ||
      RegExp(r'^405-(85[4-9]|86[0-9]|87[0-4])$').hasMatch(code)) {
    return 'jio';
  }
  if (RegExp(r'^404-(02|03|10|16|31|40|45|49|70|9[0-8])$').hasMatch(code) ||
      RegExp(r'^405-5[1-6]$').hasMatch(code)) {
    return 'airtel';
  }
  if (RegExp(r'^404-(01|05|11|13|15|20|22|27|43|46|60|84|86|88)$')
          .hasMatch(code) ||
      RegExp(r'^405-(66|67|75[0-6])$').hasMatch(code)) {
    return 'vi';
  }
  if (RegExp(r'^404-(34|38|51|53|54|55|57|58|59|62|64|66|7[1-9]|80|81)$')
      .hasMatch(code)) {
    return 'bsnl';
  }
  return null;
}

/// Keeps "your network" on the SIM's network until the person picks one by
/// hand in Profile. Watch it once near the top of the app.
///
/// It keeps following (rather than setting it once) because signing in
/// loads the network saved on the account, which may be an old default.
final simNetworkProvider = Provider<void>((ref) {
  final op = detectedSim?.operatorId;
  if (op == null) return;
  final store = ref.watch(localStoreProvider);
  ref.listen(sessionProvider, (_, s) {
    if (s == null || s.preferredOperator == op || store.networkChosen()) {
      return;
    }
    // Not during the notification itself: change it right after.
    scheduleMicrotask(() {
      ref
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(preferredOperator: op, operatorFilter: op));
    });
  }, fireImmediately: true);
});

/// True when we actually know the person's network: the SIM told us, or
/// they picked one in Profile. Otherwise the app is only showing a default,
/// so questions say "my network" instead of naming one they never chose.
final networkKnownProvider = Provider<bool>((ref) {
  // Re-check whenever the network changes (picking one marks it chosen).
  ref.watch(sessionProvider.select((s) => s?.preferredOperator));
  return detectedSim?.operatorId != null ||
      ref.watch(localStoreProvider).networkChosen();
});
