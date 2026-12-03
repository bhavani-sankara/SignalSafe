// Everything the app needs before its first frame, done so that nothing can
// keep it from opening.
//
// SignalSafe is an emergency app: someone pressing its icon may be about to
// need SOS. So startup never waits on the network, and no single step can
// stop the app from opening:
//   • The steps run side by side, not one after another.
//   • Each one has a time limit and a fallback. A step that's slow or broken
//     costs a feature (the SIM's network name, say), never the app.
//
// What each fallback means for the person:
//   • Phone storage won't open → the app runs from memory this time.
//     Contacts saved before won't show, but SOS can still call emergency
//     services. (This shouldn't happen; it's here so it can't brick the app.)
//   • Country list won't load → the app uses its built-in emergency number.
//   • SIM won't answer → no "from your SIM" network; the person picks one.
//   • Supabase is slow to finish (on the web it may be exchanging a login
//     link) → the app opens signed out and signs in when it's done.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'core/crash_reporting.dart';
import 'core/local_store.dart';
import 'core/region.dart';
import 'core/sim.dart';

/// What startup produced.
class Boot {
  const Boot({required this.online, required this.phone});

  /// True when the app talks to Supabase. False only in demo mode, or if the
  /// backend couldn't be set up at all.
  final bool online;

  final LocalStore phone;
}

/// How long any one step may hold up the first frame.
const bootStepLimit = Duration(seconds: 3);

/// The SIM answers in milliseconds, or not at all.
const simLimit = Duration(seconds: 2);

/// Runs every startup step. The parameters are there so tests can pass in
/// slow or broken versions of each step.
Future<Boot> boot({
  required Future<bool> Function() initBackend,
  required bool Function() backendReady,
  Future<KeyValue> Function() openStorage = PrefsKeyValue.open,
  Future<String> Function() regionsJson = _bundledRegions,
  Future<SimInfo?> Function() readSim = readSim,
  Duration stepLimit = bootStepLimit,
}) async {
  final results = await Future.wait<Object?>([
    _backend(initBackend, backendReady, stepLimit),
    _storage(openStorage, stepLimit),
    _regions(regionsJson, stepLimit),
    _sim(readSim),
  ]);
  return Boot(online: results[0]! as bool, phone: results[1]! as LocalStore);
}

Future<String> _bundledRegions() =>
    rootBundle.loadString('assets/regions.json');

Future<bool> _backend(
  Future<bool> Function() init,
  bool Function() ready,
  Duration limit,
) async {
  final started = init();
  try {
    return await started.timeout(limit);
  } on TimeoutException {
    // Still finishing (restoring a login, or a login link on the web). The
    // client itself is set up early in that process, so if it's there the
    // app can open signed out and catch up when the rest lands.
    unawaited(started.then((_) {}, onError: _log('Backend setup')));
    debugPrint('Backend setup is slow; opening without waiting for it.');
    return ready();
  } catch (e, st) {
    // Setting up the login failed (say, a damaged saved session), but the
    // client may still be usable. Opening signed out beats not opening.
    _log('Backend setup')(e, st);
    return ready();
  }
}

Future<LocalStore> _storage(
  Future<KeyValue> Function() open,
  Duration limit,
) async {
  try {
    return LocalStore(await open().timeout(limit));
  } catch (e, st) {
    _log('Phone storage')(e, st);
    return LocalStore(MemoryKeyValue());
  }
}

Future<void> _regions(Future<String> Function() json, Duration limit) async {
  try {
    loadRegions(await json().timeout(limit));
  } catch (e, st) {
    _log('Country list')(e, st);
  }
}

Future<void> _sim(Future<SimInfo?> Function() read) async {
  try {
    detectedSim = await read().timeout(simLimit);
  } catch (e, st) {
    _log('SIM')(e, st);
  }
}

/// Logs a failed step, and reports it when crash reporting is on: the app
/// copes, but we want to know.
void Function(Object, StackTrace) _log(String what) => (e, st) {
  debugPrint('$what failed at startup: $e');
  unawaited(reportHandledError(e, st));
};
