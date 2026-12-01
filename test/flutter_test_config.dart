import 'dart:async';

import 'package:signalsafe/core/region.dart';

/// The tests run against the Indian demo data, so pin the country to India
/// instead of whatever the test machine's locale and clock say.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  countryOverride = 'IN';
  await testMain();
}
