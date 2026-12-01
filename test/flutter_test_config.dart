import 'dart:async';
import 'dart:io';

import 'package:signalsafe/core/region.dart';

/// Every test gets the real country data, pinned to India: the tests run
/// against the Indian demo data, not the test machine's locale and clock.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  loadRegions(File('assets/regions.json').readAsStringSync());
  countryOverride = 'IN';
  await testMain();
}
