// Startup must never hang or fail: SignalSafe may be opened for SOS.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/boot.dart';
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/region.dart';
import 'package:signalsafe/core/sim.dart';

const _regions = '{"countries":{}}';

Future<T> never<T>() => Completer<T>().future;

void main() {
  const limit = Duration(milliseconds: 50);

  setUp(() => detectedSim = null);

  test('everything working: opens online with phone storage', () async {
    final store = MemoryKeyValue({'test.flag': 'true'});
    final b = await boot(
      initBackend: () async => true,
      backendReady: () => true,
      openStorage: () async => store,
      regionsJson: () async => _regions,
      readSim: () async => const SimInfo(code: '404-45', name: 'Airtel'),
      stepLimit: limit,
    );
    expect(b.online, isTrue);
    expect(b.phone.flag('test.flag'), isTrue);
    expect(detectedSim?.code, '404-45');
  });

  test('steps run side by side, not one after another', () async {
    Future<T> slow<T>(T v) =>
        Future.delayed(const Duration(milliseconds: 200), () => v);
    final watch = Stopwatch()..start();
    await boot(
      initBackend: () => slow(true),
      backendReady: () => true,
      openStorage: () => slow<KeyValue>(MemoryKeyValue()),
      regionsJson: () => slow(_regions),
      readSim: () => slow<SimInfo?>(null),
      stepLimit: const Duration(seconds: 2),
    );
    expect(watch.elapsedMilliseconds, lessThan(600));
  });

  test('nothing answering at all still opens the app', () async {
    final b = await boot(
      initBackend: never,
      backendReady: () => true, // client made, login restore still going
      openStorage: never,
      regionsJson: never,
      readSim: never,
      stepLimit: limit,
    ).timeout(const Duration(seconds: 5));
    expect(b.online, isTrue);
    expect(b.phone.contacts(), isNull); // empty memory store, not a crash
    expect(detectedSim, isNull);
  });

  test('every step throwing still opens the app', () async {
    final b = await boot(
      initBackend: () async => throw StateError('damaged saved login'),
      backendReady: () => true,
      openStorage: () async => throw StateError('prefs corrupt'),
      regionsJson: () async => 'not json',
      readSim: () async => throw StateError('no telephony'),
      stepLimit: limit,
    );
    expect(b.online, isTrue);
    expect(b.phone.outbox(), isEmpty);
  });

  test('a backend that never got a client opens offline', () async {
    final b = await boot(
      initBackend: () async => throw ArgumentError('bad url'),
      backendReady: () => false,
      openStorage: () async => MemoryKeyValue(),
      regionsJson: () async => _regions,
      readSim: () async => null,
      stepLimit: limit,
    );
    expect(b.online, isFalse);
  });

  test('demo mode stays demo', () async {
    final b = await boot(
      initBackend: () async => false,
      backendReady: () => false,
      openStorage: () async => MemoryKeyValue(),
      regionsJson: () async => _regions,
      readSim: () async => null,
      stepLimit: limit,
    );
    expect(b.online, isFalse);
    expect(regions, isEmpty);
  });
}
