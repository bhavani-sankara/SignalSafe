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

// ── Saving a contact ───────────────────────────────────────────────────────
//
// Contacts are backed up to the account, and the database only takes a name
// of 1 to 80 characters and a phone number matching [contactPhonePattern]
// (supabase/migrations/20261129000100_accounts.sql). Checking the same rules
// here means a contact the phone accepts is never one the server refuses,
// which used to leave it on this phone only, with nobody told.

/// The database's rule for a contact's number. Must match the migration
/// exactly (a test checks).
const contactPhonePattern = r'^\+?[0-9 ()-]{3,20}$';
final _contactPhone = RegExp(contactPhonePattern);

/// The database's limit on a contact's name.
const contactNameMax = 80;

/// Tidies a typed or picked number into one the database accepts, or null
/// if it can't be one. Phone books are messy: "+91 98490-11223",
/// "98490.11223", "+1 (555) 010-9999 ext. 12", numbers with invisible
/// direction marks or long dashes. Separators become spaces; dial pauses and
/// extensions are dropped (SOS dials the main line).
String? cleanPhone(String raw) {
  var s = raw
      // Invisible formatting marks some phone books add.
      .replaceAll(RegExp('[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]'), '')
      // Long dashes and the minus sign are dashes.
      .replaceAll(RegExp('[\u2010-\u2015\u2212]'), '-');
  // Keep only the number before a pause or an extension.
  s = s.split(RegExp(r'[,;]|\s*(ext|x)\.?\s*\d', caseSensitive: false)).first;
  s = s.replaceAll(RegExp(r'[\s\u00A0\u2000-\u200A\u202F./]+'), ' ').trim();
  if (s.length > 20) {
    // Too long only because of spacing: keep + and digits.
    s = '${s.startsWith('+') ? '+' : ''}${s.replaceAll(RegExp(r'\D'), '')}';
  }
  if (!_contactPhone.hasMatch(s)) return null;
  if (s.replaceAll(RegExp(r'\D'), '').length < 3) return null;
  return s;
}

/// What's wrong with a number typed for a contact, or null if it's fine.
String? phoneProblem(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return 'Enter a number.';
  if (cleanPhone(text) != null) return null;
  final digits = text.replaceAll(RegExp(r'\D'), '');
  if (digits.length < 3) return 'That number is too short.';
  if (digits.length > 19) return 'That number is too long.';
  return 'Use digits, spaces, +, ( ) or -.';
}

/// What's wrong with a contact's name, or null if it's fine.
String? nameProblem(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return 'Enter a name.';
  if (text.length > contactNameMax) {
    return 'Keep it under $contactNameMax characters.';
  }
  return null;
}

/// A name the database accepts: trimmed, single-spaced, at most 80
/// characters. Falls back to the number when a phone book entry has none.
String cleanContactName(String raw, {required String phone}) {
  final s = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  final name = s.isEmpty ? phone : s;
  return name.length <= contactNameMax
      ? name
      : name.substring(0, contactNameMax).trimRight();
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
