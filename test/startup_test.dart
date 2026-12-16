import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/app.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/backend/sync.dart';
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/location.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/core/startup.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';
import 'package:signalsafe/maps/app_map.dart';

class _NoGps implements LocationPlatform {
  @override
  Future<bool> servicesOn() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('corrupt map views cannot become a camera position', () {
    for (final value in ['bad', 'NaN,7,4', '90,70,12', '2,190,4', '4,3,21']) {
      final phone = LocalStore(MemoryKeyValue({'map.viewport.v1': value}));
      expect(phone.mapView(), isNull);
    }
  });

  testWidgets('late backend readiness preserves the active session', (
    tester,
  ) async {
    final login = Completer<bool>();
    final connected = FutureProvider<bool>((_) => login.future);
    final container = ProviderContainer(
      overrides: [
        backendEnabledProvider.overrideWithValue(true),
        backendReadyProvider.overrideWith(
          (ref) => ref.watch(connected).value == true,
        ),
        locationPlatformProvider.overrideWithValue(_NoGps()),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    expect(container.read(backendReadyProvider), isFalse);
    expect(container.read(sessionProvider)!.contacts, isEmpty);
    container
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(voiceOn: true));
    final before = container.read(sessionProvider);
    login.complete(true);
    await tester.pump();
    expect(container.read(backendReadyProvider), isTrue);
    expect(container.read(sessionProvider), same(before));
  });

  testWidgets(
    'controls and safety work before map and account initialization',
    (tester) async {
      final frame = Completer<void>();
      final firstFrame = FutureProvider<void>((_) => frame.future);
      final phone = LocalStore(MemoryKeyValue());
      const center = LatLng(17.51, 78.41);
      await phone.saveMapView(center, 13);
      await phone.setFlag('appearance.dark', true);
      await phone.setFlag(UserLocation.askedKey, true);
      final container = ProviderContainer(
        overrides: [
          backendEnabledProvider.overrideWithValue(true),
          backendReadyProvider.overrideWithValue(false),
          interfaceReadyProvider.overrideWith(
            (ref) => ref.watch(firstFrame).hasValue,
          ),
          localStoreProvider.overrideWithValue(phone),
          locationPlatformProvider.overrideWithValue(_NoGps()),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const SignalSafeApp(),
        ),
      );
      await tester.pump();
      expect(find.text('Where to?'), findsOneWidget);
      expect(find.text('Hospitals'), findsOneWidget);
      expect(find.byType(AppMap), findsNothing);
      expect(container.read(sessionProvider)!.contacts, isEmpty);
      expect(container.read(sessionProvider)!.darkMode, isTrue);
      expect(container.read(supabaseProvider), isNull);
      expect(container.read(sessionSyncProvider), isNull);
      await tester.tap(find.text('Safety'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SafetyScreen), findsOneWidget);
      frame.complete();
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text('Map'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final map = tester.widget<AppMap>(find.byType(AppMap));
      expect(map.initialCenter, center);
      expect(map.initialZoom, 13);
      expect(container.read(userLocationProvider).fix, isNull);
      container
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(darkMode: false));
      await tester.pump();
      expect(phone.flag('appearance.dark'), isFalse);
    },
  );
}
