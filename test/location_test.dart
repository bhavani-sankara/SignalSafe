import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/backend.dart' show backendEnabledProvider;
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/location.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/widgets/location_sheet.dart';

class FakeLocation implements LocationPlatform {
  FakeLocation({
    this.access = LocationAccess.denied,
    this.onRequest = LocationAccess.granted,
    this.services = true,
    this.fix,
  });

  LocationAccess access;
  LocationAccess onRequest;
  bool services;
  LatLng? fix;
  Completer<LatLng?>? pending;
  int fixes = 0;
  int requests = 0;
  int settingsOpened = 0;

  @override
  Future<bool> servicesOn() async => services;
  @override
  Future<LocationAccess> check() async => access;
  @override
  Future<LocationAccess> request() async {
    requests++;
    return access = onRequest;
  }

  @override
  Future<LatLng?> lastKnown() async => null;
  @override
  Future<LatLng?> current({Duration timeLimit = Duration.zero}) async {
    fixes++;
    if (pending != null) return pending!.future;
    return access == LocationAccess.granted ? fix : null;
  }
  @override
  Future<bool> openAppSettings() async {
    settingsOpened++;
    return true;
  }

  @override
  Future<bool> openLocationSettings() async {
    settingsOpened++;
    return true;
  }
}

const _phone = LatLng(12.3052, 76.6552); // Mysore

ProviderContainer _container(FakeLocation fake, {bool online = true}) {
  final c = ProviderContainer(
    overrides: [
      locationPlatformProvider.overrideWithValue(fake),
      backendEnabledProvider.overrideWithValue(online),
      localStoreProvider.overrideWithValue(LocalStore(MemoryKeyValue())),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Widget _app(ProviderContainer c, void Function(LatLng?) onResult) =>
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: TextButton(
              onPressed: () async =>
                  onResult(await ensureLocation(context, ref)),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );

void main() {
  for (final back in [false, true]) {
    testWidgets('resume during Allow, back before GPS completes: $back', (tester) async {
      final fake = FakeLocation()..pending = Completer<LatLng?>();
      final c = _container(fake);
      final results = <LatLng?>[];
      await tester.pumpWidget(_app(c, results.add));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow location'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      if (back) await tester.binding.handlePopRoute();
      fake.pending!.complete(_phone);
      await tester.pumpAndSettle();
      expect(fake.fixes, 1);
      expect(results, [back ? null : _phone]);
      expect(find.text('go'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('rejects stale and future platform locations', () {
    final now = DateTime.utc(2026);
    expect(recentLocation(now, now), isTrue);
    expect(recentLocation(now.subtract(const Duration(minutes: 2)), now), isFalse);
    expect(recentLocation(now.add(const Duration(seconds: 10)), now), isFalse);
  });

  testWidgets('failed refresh and revoked access clear the previous fix', (tester) async {
    final fake = FakeLocation(access: LocationAccess.granted, fix: _phone);
    final c = _container(fake);
    final loc = c.read(userLocationProvider.notifier);
    await tester.pump();
    await loc.refresh();
    expect(c.read(userLocationProvider).fix, _phone);
    fake.fix = null;
    await loc.refresh();
    expect(c.read(userLocationProvider).fix, isNull);
    fake.fix = _phone;
    await loc.refresh();
    fake.services = false;
    await loc.refresh();
    expect(c.read(userLocationProvider).fix, isNull);
  });

  testWidgets('explains first, then shows the system prompt on Allow', (
    tester,
  ) async {
    final fake = FakeLocation(fix: _phone);
    final c = _container(fake);
    LatLng? got;
    await tester.pumpWidget(_app(c, (f) => got = f));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();

    expect(find.text('Use your location?'), findsOneWidget);
    expect(fake.requests, 0, reason: 'no cold system prompt');

    await tester.tap(find.text('Allow location'));
    await tester.pumpAndSettle();
    expect(fake.requests, 1);
    expect(got, _phone);
    expect(c.read(userLocationProvider).askedBefore, isTrue);
  });

  testWidgets('Not now is remembered and returns no fix', (tester) async {
    final fake = FakeLocation(fix: _phone);
    final c = _container(fake);
    var called = false;
    LatLng? got = _phone;
    await tester.pumpWidget(
      _app(c, (f) {
        called = true;
        got = f;
      }),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(called, isTrue);
    expect(got, isNull);
    expect(fake.requests, 0);
    expect(c.read(localStoreProvider).flag(UserLocation.askedKey), isTrue);
  });

  testWidgets('blocked: offers Settings instead of a prompt', (tester) async {
    final fake = FakeLocation(access: LocationAccess.blocked);
    final c = _container(fake);
    await tester.pumpWidget(_app(c, (_) {}));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Location is off for SignalSafe'), findsOneWidget);
    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();
    expect(fake.settingsOpened, 1);
    expect(fake.requests, 0);
  });

  testWidgets('phone location off: offers to turn it on', (tester) async {
    final fake = FakeLocation(services: false);
    final c = _container(fake);
    await tester.pumpWidget(_app(c, (_) {}));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Your phone\'s location is off'), findsOneWidget);
    expect(find.text('Turn on location'), findsOneWidget);
  });

  testWidgets('already allowed: no sheet at all', (tester) async {
    final fake = FakeLocation(access: LocationAccess.granted, fix: _phone);
    final c = _container(fake);
    LatLng? got;
    await tester.pumpWidget(_app(c, (f) => got = f));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Use your location?'), findsNothing);
    expect(got, _phone);
  });

  testWidgets('online, a fix moves the trip start to the phone', (
    tester,
  ) async {
    final fake = FakeLocation(access: LocationAccess.granted, fix: _phone);
    final c = _container(fake);
    await tester.runAsync(() => c.read(catalogProvider.future));
    c.read(sessionProvider);
    await tester.runAsync(
      () => c.read(userLocationProvider.notifier).refresh(),
    );
    final s = c.read(sessionProvider)!;
    expect(s.origin.name, 'Your location');
    expect(s.origin.point, _phone);
    expect(s.here, _phone);
  });

  testWidgets('demo mode keeps the demo start', (tester) async {
    final fake = FakeLocation(access: LocationAccess.granted, fix: _phone);
    final c = _container(fake, online: false);
    await tester.runAsync(() => c.read(catalogProvider.future));
    c.read(sessionProvider);
    await tester.runAsync(
      () => c.read(userLocationProvider.notifier).refresh(),
    );
    final s = c.read(sessionProvider)!;
    expect(s.origin.name, isNot('Your location'));
  });
}
