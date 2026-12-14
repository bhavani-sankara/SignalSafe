import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/landmarks.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/safety/safety_screen.dart';
import 'package:signalsafe/features/sos/sos_logic.dart';
import 'package:signalsafe/features/sos/sos_screen.dart';

final now = DateTime(2026, 12, 1, 9, 0);
const spot = LatLng(16.40123, 78.79456);

class FakeLocation implements LocationSource {
  FakeLocation({this.last, this.fresh, this.fail});
  SosFix? last;
  SosFix? fresh;
  NoFixReason? fail;
  final gate = Completer<void>();
  bool hold = false;

  @override
  Future<SosFix?> lastKnown() async => last;

  @override
  Future<SosFix> current({
    Duration timeLimit = const Duration(seconds: 20),
  }) async {
    if (hold) await gate.future;
    if (fail != null) throw NoFix(fail!);
    return fresh!;
  }
}

class FakePicker implements ContactPicker {
  FakePicker(this.next);
  PickedContact? next;
  @override
  Future<PickedContact?> pick() async => next;
}

EmergencyContact contact(
  String id,
  String name,
  String phone, {
  bool preferred = false,
}) => EmergencyContact(id: id, name: name, phone: phone, preferred: preferred);

void main() {
  group('logic', () {
    test('texts the "call first" person first, once per number', () {
      final list = sosRecipients([
        contact('a', 'Arjun', '+91 99088 45512'),
        contact('m', 'Meera', '98480 12345', preferred: true),
        contact('a2', 'Arjun again', '099088 45512'),
        contact('x', 'Blank', '  '),
      ]);
      expect(list.map((c) => c.name), ['Meera', 'Arjun']);
    });

    test('numbers are cleaned up for the phone apps', () {
      expect(dialable('+91 99088-45512'), '+919908845512');
      expect(dialable('(040) 2345 6789'), '04023456789');
      expect(callUri('1 1 2').toString(), 'tel:112');
      final sms = smsUri([
        '+91 98480 12345',
        '99088 45512',
      ], 'SOS & help\nMap: x?q=1,2');
      expect(sms.scheme, 'smsto');
      expect(
        sms.toString(),
        startsWith('smsto:+919848012345,9908845512?body='),
      );
      expect(
        Uri.decodeComponent(sms.toString().split('body=').last),
        'SOS & help\nMap: x?q=1,2',
      );
    });

    test('location line says how sure and how fresh', () {
      expect(
        fixLabel(SosFix(spot, accuracyM: 12.4, at: now), now),
        '±12 m · just now',
      );
      expect(
        fixLabel(
          SosFix(
            spot,
            accuracyM: 2300,
            at: now.subtract(const Duration(minutes: 7)),
          ),
          now,
        ),
        '±2.3 km · 7 min ago',
      );
      expect(fixLabel(SosFix(spot, accuracyM: 0, at: now), now), 'just now');
    });
  });

  group('SOS screen', () {
    late List<Uri> launched;
    late ProviderContainer container;

    Future<void> open(
      WidgetTester tester, {
      required FakeLocation location,
      List<EmergencyContact>? contacts,
      LandmarkLookup? lookup,
      FakePicker? picker,
    }) async {
      launched = [];
      container = ProviderContainer(
        overrides: [
          locationSourceProvider.overrideWithValue(location),
          launcherProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return true;
          }),
          landmarkLookupProvider.overrideWithValue(lookup),
          contactPickerProvider.overrideWithValue(picker ?? FakePicker(null)),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(catalogProvider.future));
      if (contacts != null) {
        container
            .read(sessionProvider.notifier)
            .update((s) => s.copyWith(contacts: contacts));
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(home: SosScreen(now: () => now)),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('calling 112 and texting contacts are separate actions', (
      tester,
    ) async {
      await open(
        tester,
        location: FakeLocation(fresh: SosFix(spot, accuracyM: 8, at: now)),
        lookup: LandmarkLookup(
          (fn, p) async => [
            {'description': '400 m NE of Mannanur forest gate'},
          ],
        ),
        contacts: [
          contact('a', 'Arjun Rao', '+91 99088 45512'),
          contact('m', 'Meera', '+91 98480 12345', preferred: true),
        ],
      );

      expect(find.text('Location ±8 m · just now'), findsOneWidget);
      final preview = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('sos-message-preview')),
          matching: find.byType(Text),
        ),
      );
      expect(preview.data, contains('Near: 400 m NE of Mannanur forest gate'));
      expect(preview.data, contains('16.40123, 78.79456'));
      expect(
        container.read(lastDescriptionProvider)?.text,
        '400 m NE of Mannanur forest gate',
      );

      await tester.tap(find.byKey(const Key('sos-call-emergency')));
      await tester.pump();
      expect(launched.single.toString(), 'tel:112');
      expect(find.textContaining('delivered'), findsNothing);

      await tester.tap(find.text('Text 2 contacts'));
      await tester.pump();
      expect(launched.last.scheme, 'smsto');
      expect(launched.last.path, '+919848012345,+919908845512');
      // Never claims the text was sent, only that the app opened.
      expect(find.textContaining('Check it shows as sent'), findsOneWidget);
      expect(
        find.textContaining('can\'t see whether it was delivered'),
        findsOneWidget,
      );
    });

    testWidgets('offline: coordinates still go, with the last known landmark', (
      tester,
    ) async {
      await open(
        tester,
        location: FakeLocation(fresh: SosFix(spot, accuracyM: 20, at: now)),
        lookup: LandmarkLookup(
          (fn, p) async => throw Exception('SocketException: no internet'),
        ),
        contacts: [contact('m', 'Meera', '98480 12345', preferred: true)],
      );
      container
          .read(lastDescriptionProvider.notifier)
          .remember('At Achampet bus stand');
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();

      expect(
        find.textContaining('No internet, so the text uses the last landmark'),
        findsOneWidget,
      );
      final preview = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('sos-message-preview')),
          matching: find.byType(Text),
        ),
      );
      expect(preview.data, contains('Last seen: At Achampet bus stand'));
      expect(
        preview.data,
        contains('Map: https://maps.google.com/?q=16.40123,78.79456'),
      );
      expect(find.text('Text Meera'), findsOneWidget);
    });

    testWidgets('location off: says why, offers Settings, retries on return', (
      tester,
    ) async {
      final loc = FakeLocation(fail: NoFixReason.servicesOff);
      await open(
        tester,
        location: loc,
        contacts: [contact('m', 'Meera', '98480 12345')],
      );

      expect(find.textContaining('Location is turned off'), findsOneWidget);
      final preview = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('sos-message-preview')),
          matching: find.byType(Text),
        ),
      );
      expect(
        preview.data,
        contains('Location: not available. Please call me.'),
      );

      // Only Settings can fix this, so that's what the button opens.
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);

      // They turn location on and come back: it tries again by itself.
      loc
        ..fail = null
        ..fresh = SosFix(spot, accuracyM: 5, at: now);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(find.text('Location ±5 m · just now'), findsOneWidget);
    });

    testWidgets('no fix in time: offers a retry', (tester) async {
      final loc = FakeLocation(fail: NoFixReason.timedOut);
      await open(tester, location: loc);
      loc
        ..fail = null
        ..fresh = SosFix(spot, accuracyM: 5, at: now);
      await tester.tap(find.text('Try again'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Location ±5 m · just now'), findsOneWidget);
    });

    testWidgets('shows an old fix straight away while getting a fresh one', (
      tester,
    ) async {
      final loc = FakeLocation(
        last: SosFix(
          spot,
          accuracyM: 40,
          at: now.subtract(const Duration(minutes: 3)),
        ),
        fresh: SosFix(spot, accuracyM: 6, at: now),
      )..hold = true;
      await open(tester, location: loc);
      expect(
        find.text('Location ±40 m · 3 min ago · getting a better fix…'),
        findsOneWidget,
      );
      loc.gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Location ±6 m · just now'), findsOneWidget);
    });

    testWidgets('no contacts: pick one from the phone right here', (
      tester,
    ) async {
      await open(
        tester,
        location: FakeLocation(fresh: SosFix(spot, accuracyM: 5, at: now)),
        contacts: const [],
        picker: FakePicker(const PickedContact('Amma', '+91 94401 22334')),
      );
      expect(find.text('You have no emergency contacts yet.'), findsOneWidget);
      await tester.tap(find.text('Choose from contacts'));
      await tester.pump();
      await tester.pump();
      final contacts = container.read(sessionProvider)!.contacts;
      expect(contacts.single.name, 'Amma');
      expect(contacts.single.preferred, isTrue);
      expect(find.text('Text Amma'), findsOneWidget);
    });
  });

  testWidgets('holding SOS on Safety opens the SOS screen', (tester) async {
    final container = ProviderContainer(
      overrides: [
        locationSourceProvider.overrideWithValue(
          FakeLocation(fail: NoFixReason.timedOut),
        ),
        landmarkLookupProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    final router = GoRouter(
      initialLocation: '/safety',
      routes: [
        GoRoute(path: '/safety', builder: (c, s) => const SafetyScreen()),
        GoRoute(path: '/sos', builder: (c, s) => const SosScreen()),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    final button = find.text('Hold for SOS');
    await tester.tap(button);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(SosScreen), findsNothing);

    final cancelled = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1200));
    expect(find.text('2'), findsOneWidget);
    await cancelled.up();
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(SosScreen), findsNothing);
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(seconds: 3));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(SosScreen), findsOneWidget);
    expect(find.text('Call 112'), findsOneWidget);
  });
}
