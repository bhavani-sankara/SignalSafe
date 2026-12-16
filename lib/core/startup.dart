import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Tests and secondary app hosts can render without a deferred startup.
final interfaceReadyProvider = Provider<bool>((ref) => true);

/// One event per cold start, with no coordinates or account data.
class Startup {
  static final _clock = Stopwatch();
  static final _events = <String>{};

  static void begin() {
    if (!kReleaseMode) _clock.start();
  }

  static void mark(String event) {
    if (kReleaseMode || !_clock.isRunning || !_events.add(event)) return;
    final ms = _clock.elapsedMilliseconds;
    developer.Timeline.instantSync('SignalSafe.$event', arguments: {'ms': ms});
    debugPrint('SignalSafeStartup $event ${ms}ms');
  }
}
