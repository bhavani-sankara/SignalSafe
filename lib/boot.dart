// Open the phone store before creating the session so SOS contacts are
// available immediately. Login, regions and SIM discovery run independently.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'core/crash_reporting.dart';
import 'core/local_store.dart';
import 'core/region.dart';
import 'core/sim.dart';

/// What startup produced.
class Boot {
  const Boot({
    required this.online,
    required this.phone,
    required this.regionReady,
  });
  final Future<bool> online;
  final Future<void> regionReady;
  final LocalStore phone;
}

/// Only phone storage can delay the first frame.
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
  final phone = _storage(openStorage, stepLimit);
  final online = _backend(initBackend, backendReady, stepLimit);
  final regionReady = Future.wait([
    _regions(regionsJson, stepLimit),
    _sim(readSim),
  ]).then<void>((_) {});
  return Boot(phone: await phone, online: online, regionReady: regionReady);
}

Future<String> _bundledRegions() =>
    rootBundle.loadString('assets/regions.json');

Future<bool> _backend(
  Future<bool> Function() init,
  bool Function() ready,
  Duration limit,
) async {
  final started = Future<bool>.sync(init);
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
