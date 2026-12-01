import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/landmarks.dart';
import 'package:signalsafe/core/sos_message.dart';

void main() {
  const temple = Landmark(
    name: 'Sri Bhramaramba temple',
    kind: 'place_of_worship',
    point: LatLng(16.0733, 78.8687),
    notable: 3,
  );
  const stall = Landmark(
    name: 'Tea stall',
    kind: 'shop',
    point: LatLng(16.0760, 78.8690),
    notable: 0,
  );
  const village = Landmark(
    name: 'Dornala',
    kind: 'village',
    point: LatLng(15.9000, 79.0950),
    notable: 2,
  );

  test('same words as the database', () {
    expect(compassWord(0), 'N');
    expect(compassWord(44), 'NE');
    expect(compassWord(359), 'N');
    expect(compassWord(-90), 'W');
    expect(sayDistance(412), '400 m');
    expect(sayDistance(1234), '1.2 km');
    expect(sayDistance(12345), '12 km');
  });

  test('offline: a well-known place beats a closer shop', () {
    expect(
      describeOffline(const LatLng(16.0765, 78.8687), [stall, temple, village]),
      '350 m N of Sri Bhramaramba temple',
    );
    expect(
      describeOffline(const LatLng(16.0733, 78.8687), [temple]),
      'At Sri Bhramaramba temple',
    );
  });

  test('offline: open highway falls back to the nearest village', () {
    expect(
      describeOffline(const LatLng(15.94, 79.095), [temple, village]),
      '4.4 km N of Dornala',
    );
    expect(describeOffline(const LatLng(10, 10), [temple, village]), isNull);
  });

  test('lookup reads the database answer', () async {
    final lookup = LandmarkLookup((fn, p) async {
      expect(fn, 'describe_location');
      return [
        {'description': '400 m NE of Sri Bhramaramba temple'},
      ];
    });
    expect(
      await lookup.describe(const LatLng(16.07, 78.87)),
      '400 m NE of Sri Bhramaramba temple',
    );
    expect(
      await LandmarkLookup((_, _) async => []).describe(temple.point),
      isNull,
    );
  });

  group('SOS text', () {
    final now = DateTime(2026, 12, 1, 9, 0);

    test('always has coordinates and a map link', () {
      final text = sosMessage(
        point: const LatLng(16.073249, 78.868101),
        now: now,
      );
      expect(text, contains('16.07325, 78.86810'));
      expect(text, contains('https://maps.google.com/?q=16.07325,78.86810'));
      expect(text, startsWith('SOS from SignalSafe: I need help.'));
    });

    test('adds a fresh "near" line, or the last one with its age', () {
      expect(
        sosMessage(
          point: temple.point,
          name: 'Rehaan',
          nearNow: '400 m N of Sri Bhramaramba temple',
          now: now,
        ),
        contains('Rehaan needs help.\nNear: 400 m N of Sri Bhramaramba temple'),
      );
      expect(
        sosMessage(
          point: temple.point,
          nearBefore: 'Dornala',
          nearBeforeAt: now.subtract(const Duration(minutes: 12)),
          now: now,
        ),
        contains('Last seen: Dornala, 12 min ago'),
      );
    });

    test('no location at all still sends something useful', () {
      expect(
        sosMessage(point: null, now: now),
        contains('Location: not available. Please call me.'),
      );
    });
  });
}
