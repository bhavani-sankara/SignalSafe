// The parts of SOS that aren't screens: where am I, who gets the text, and
// how to hand a call or an SMS to the phone's own apps.
//
// SignalSafe never sends an SMS by itself. It opens the phone's messages app
// with the text and numbers filled in, and the person taps Send. That way it
// works on any phone without extra permissions, and we never claim a message
// went out when we can't know that it did.

import 'dart:async';

import 'package:flutter_native_contact_picker/flutter_native_contact_picker.dart'
    as native;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/models.dart';

/// Where the phone is, and how sure it is.
class SosFix {
  const SosFix(this.point, {required this.accuracyM, required this.at});

  final LatLng point;
  final double accuracyM;
  final DateTime at;
}

/// Why there's no location.
enum NoFixReason { servicesOff, denied, deniedForever, timedOut }

/// Gets the phone's location. Swapped for a fake in tests.
abstract class LocationSource {
  /// A recent fix the phone already has, if any. Instant, may be old.
  Future<SosFix?> lastKnown();

  /// A fresh fix. Throws [NoFix] if it can't get one.
  Future<SosFix> current({Duration timeLimit});
}

class NoFix implements Exception {
  const NoFix(this.reason);
  final NoFixReason reason;
}

class GeolocatorSource implements LocationSource {
  const GeolocatorSource();

  SosFix _fix(Position p) => SosFix(
    LatLng(p.latitude, p.longitude),
    accuracyM: p.accuracy,
    at: p.timestamp,
  );

  @override
  Future<SosFix?> lastKnown() async {
    try {
      final p = await Geolocator.getLastKnownPosition();
      return p == null ? null : _fix(p);
    } catch (_) {
      // Not every platform keeps a last position (web throws). Fine: we
      // just wait for a fresh fix.
      return null;
    }
  }

  @override
  Future<SosFix> current({
    Duration timeLimit = const Duration(seconds: 20),
  }) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw const NoFix(NoFixReason.servicesOff);
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever) {
      throw const NoFix(NoFixReason.deniedForever);
    }
    if (perm == LocationPermission.denied) {
      throw const NoFix(NoFixReason.denied);
    }
    try {
      // GPS works with no signal at all; it only needs a view of the sky.
      final p = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
        ),
      );
      return _fix(p);
    } on TimeoutException {
      throw const NoFix(NoFixReason.timedOut);
    }
  }
}

final locationSourceProvider = Provider<LocationSource>(
  (ref) => const GeolocatorSource(),
);

/// A person picked from the phone's address book.
class PickedContact {
  const PickedContact(this.name, this.phone);
  final String name;
  final String phone;
}

/// Opens the phone's own contact picker. No contacts permission needed:
/// the system shows the list and only hands back the one person chosen.
abstract class ContactPicker {
  Future<PickedContact?> pick();
}

class NativeContactPicker implements ContactPicker {
  @override
  Future<PickedContact?> pick() async {
    final c = await native.FlutterNativeContactPicker().selectPhoneNumber();
    final phone = c?.selectedPhoneNumber ?? c?.phoneNumbers?.firstOrNull;
    if (c == null || phone == null || phone.trim().isEmpty) return null;
    final name = c.fullName?.trim();
    return PickedContact(
      name == null || name.isEmpty ? phone.trim() : name,
      phone.trim(),
    );
  }
}

final contactPickerProvider = Provider<ContactPicker>(
  (ref) => NativeContactPicker(),
);

/// Who the SOS text goes to: the "call first" person, then everyone else,
/// one entry per number.
List<EmergencyContact> sosRecipients(List<EmergencyContact> contacts) {
  final seen = <String>{};
  final ordered = [
    ...contacts.where((c) => c.preferred),
    ...contacts.where((c) => !c.preferred),
  ];
  return [
    for (final c in ordered)
      if (dialable(c.phone).isNotEmpty && seen.add(phoneKey(c.phone))) c,
  ];
}

/// The number as the phone app wants it: digits and a leading +.
String dialable(String phone) {
  final trimmed = phone.trim();
  final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
  return trimmed.startsWith('+') && digits.isNotEmpty ? '+$digits' : digits;
}

/// Last 10 digits, so "+91 98480 12345" and "098480 12345" count as one.
String phoneKey(String phone) {
  final d = phone.replaceAll(RegExp(r'[^0-9]'), '');
  return d.length > 10 ? d.substring(d.length - 10) : d;
}

Uri callUri(String number) => Uri(scheme: 'tel', path: dialable(number));

/// Opens the messages app with every recipient and the text filled in.
/// Android's messages apps accept several numbers separated by commas.
Uri smsUri(List<String> numbers, String body) => Uri.parse(
  'smsto:${numbers.map(dialable).join(',')}'
  '?body=${Uri.encodeComponent(body)}',
);

/// What the location line on the SOS screen says.
String fixLabel(SosFix fix, DateTime now) {
  // Some phones report 0 when they don't know the accuracy: say nothing then.
  final acc = fix.accuracyM <= 0
      ? null
      : fix.accuracyM < 1000
      ? '±${fix.accuracyM.round()} m'
      : '±${(fix.accuracyM / 1000).toStringAsFixed(1)} km';
  final age = now.difference(fix.at);
  final when = age.inMinutes < 1
      ? 'just now'
      : age.inMinutes < 60
      ? '${age.inMinutes} min ago'
      : '${age.inHours} h ago';
  return acc == null ? when : '$acc · $when';
}

String noFixLabel(NoFixReason reason) => switch (reason) {
  NoFixReason.servicesOff =>
    'Location is turned off. Turn it on so your text can say where you are.',
  NoFixReason.denied =>
    'SignalSafe isn\'t allowed to see your location. Allow it so your text '
        'can say where you are.',
  NoFixReason.deniedForever =>
    'Location is blocked for SignalSafe. Allow it in Settings so your text '
        'can say where you are.',
  NoFixReason.timedOut =>
    'Couldn\'t get a GPS fix. Move into the open if you can. Your text will '
        'ask people to call you instead.',
};
