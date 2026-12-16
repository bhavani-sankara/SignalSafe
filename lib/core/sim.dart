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
  const SimInfo({
    this.code,
    this.name,
    this.countryIso,
    this.networkCountryIso,
  });

  /// MCC-MNC with a dash, e.g. '405-857'. Null when there's no SIM.
  final String? code;

  /// What the SIM calls its network, e.g. 'Jio 4G'.
  final String? name;

  /// The SIM's home country, upper case, e.g. 'IN'.
  final String? countryIso;

  /// The country of the tower the phone is on right now. Differs from
  /// [countryIso] when roaming abroad; null in airplane mode or with no
  /// signal. Wi-Fi doesn't change either.
  final String? networkCountryIso;

  /// The id the app and database use for this network: the network the
  /// code belongs to in assets/regions.json ('jio' for 405-857), else the
  /// code itself. The database's network_family() uses the same lists.
  String? get operatorId =>
      code == null ? null : (networkForCode(code!) ?? code);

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

// Re-evaluate SIM and country dependent UI after boot without resetting Session.
final regionReadyProvider = Provider<bool>((ref) => true);

const _channel = MethodChannel('signalsafe/sim');

/// Asks Android for the SIM's network. Never throws.
Future<SimInfo?> readSim() async {
  // Previews and screenshots on the web, where there's no SIM to read:
  // --dart-define=FAKE_SIM=234-15|Vodafone UK|GB (|AE to be roaming in the UAE)
  const fake = String.fromEnvironment('FAKE_SIM');
  if (fake.isNotEmpty) {
    final p = fake.split('|');
    return SimInfo(
      code: p[0],
      name: p.length > 1 ? p[1] : null,
      countryIso: p.length > 2 ? p[2] : null,
      networkCountryIso: p.length > 3 ? p[3] : null,
    );
  }
  try {
    final m = await _channel.invokeMapMethod<String, Object?>('info');
    if (m == null) return null;
    final code = dashedCode(m['simCode'] as String?);
    if (code == null) return null;
    String? iso(Object? v) {
      final s = (v as String?)?.trim().toUpperCase();
      return s == null || s.isEmpty ? null : s;
    }

    return SimInfo(
      code: code,
      name: m['simName'] as String?,
      countryIso: iso(m['simCountry']),
      networkCountryIso: iso(m['networkCountry']),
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

/// Keeps "your network" on the SIM's network until the person picks one by
/// hand in Profile. Watch it once near the top of the app.
///
/// It keeps following (rather than setting it once) because signing in
/// loads the network saved on the account, which may be an old default.
final simNetworkProvider = Provider<void>((ref) {
  if (!ref.watch(regionReadyProvider)) return;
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
  ref.watch(regionReadyProvider);
  // Re-check whenever the network changes (picking one marks it chosen).
  ref.watch(sessionProvider.select((s) => s?.preferredOperator));
  return detectedSim?.operatorId != null ||
      ref.watch(localStoreProvider).networkChosen();
});
