import 'dart:async';
import 'dart:io';

import 'package:signalsafe/core/region.dart';
import 'package:signalsafe/maps/app_map.dart';

/// Every test gets the real country data, pinned to India: the tests run
/// against the Indian demo data, not the test machine's locale and clock.
///
/// There's no map engine in widget tests, so the map draws its plain
/// stand-in (pins still sit at their spots).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  loadRegions(File('assets/regions.json').readAsStringSync());
  countryOverride = 'IN';
  AppMap.debugUseStandIn = true;
  await testMain();
}
