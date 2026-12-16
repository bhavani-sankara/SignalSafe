// What the app keeps on the phone itself, so it works with no signal and
// survives restarts and signing out.
//
//   • Emergency contacts: always on the phone. SOS must never depend on the
//     internet or on being signed in. When you're signed in they're also
//     backed up to your account, but the phone copy is the one SOS reads.
//   • Your saved trips: a copy for offline use, kept per account.
//   • The outbox: changes made while offline (reports, flags, edits), waiting
//     to be sent once there's signal again. See backend/sync.dart.
//
// Under the hood it's a small key-value store (SharedPreferences) holding
// JSON. That's plenty for a few contacts and trips. Map tiles and route
// caches will need a real database later; they won't go here.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:latlong2/latlong.dart';

import 'models.dart';

/// Where the bytes actually live. Swapped for [MemoryKeyValue] in tests.
abstract interface class KeyValue {
  String? read(String key);
  Future<void> write(String key, String? value);
}

class MemoryKeyValue implements KeyValue {
  MemoryKeyValue([Map<String, String>? initial]) : data = {...?initial};
  final Map<String, String> data;

  @override
  String? read(String key) => data[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }
}

class PrefsKeyValue implements KeyValue {
  PrefsKeyValue(this._prefs);
  final SharedPreferences _prefs;

  /// Call once in `main()` before `runApp`.
  static Future<PrefsKeyValue> open() async =>
      PrefsKeyValue(await SharedPreferences.getInstance());

  @override
  String? read(String key) => _prefs.getString(key);

  @override
  Future<void> write(String key, String? value) =>
      value == null ? _prefs.remove(key) : _prefs.setString(key, value);
}

class LocalStore {
  LocalStore(this._kv);
  final KeyValue _kv;

  // Only a map viewport. Never use this as a GPS fix, SOS position or route origin.
  static const _viewKey = 'map.viewport.v1';

  ({LatLng center, double zoom})? mapView() {
    final parts = _kv.read(_viewKey)?.split(',');
    if (parts == null || parts.length != 3) return null;
    final lat = double.tryParse(parts[0]);
    final lon = double.tryParse(parts[1]);
    final z = double.tryParse(parts[2]);
    if (lat == null || lon == null || z == null ||
        !lat.isFinite || !lon.isFinite || !z.isFinite ||
        lat.abs() > 85 || lon.abs() > 180 || z < 1 || z > 20) {
      return null;
    }
    return (center: LatLng(lat, lon), zoom: z);
  }

  Future<void> saveMapView(LatLng center, double zoom) {
    final value = '${center.latitude.toStringAsFixed(4)},'
        '${center.longitude.toStringAsFixed(4)},${zoom.toStringAsFixed(1)}';
    if (_kv.read(_viewKey) == value) return Future.value();
    return _kv.write(_viewKey, value);
  }

  static const _contactsKey = 'contacts.v1';
  static const _outboxKey = 'outbox.v1';
  static String _tripsKey(String userId) => 'trips.v1.$userId';

  // ── Small yes/no settings ─────────────────────────────────────────────────

  bool flag(String key) => _kv.read(key) == 'true';

  Future<void> setFlag(String key, bool value) =>
      _kv.write(key, value ? 'true' : null);

  // ── Emergency contacts ────────────────────────────────────────────────────

  // Keep the last user's SOS contacts available offline after sign-out.
  // When a different account signs in, swap the entire phone copy.
  String? get contactOwner => _kv.read('contacts.owner');

  void selectContacts(String user) {
    final old = contactOwner;
    if (old == user) return;
    if (old != null) {
      _kv.write('contacts.backup.$old', _kv.read(_contactsKey));
      _kv.write(_contactsKey, _kv.read('contacts.backup.$user'));
    } else {
      // Older installations may hold another user's signed-out contacts.
      final kept = contacts();
      if (kept != null) {
        saveContacts(kept.where((c) =>
            !c.id.contains('~') || c.id.startsWith('c-$user~')).toList());
      }
    }
    _kv.write('contacts.owner', user);
  }

  /// Null when nothing was ever saved (first launch).
  List<EmergencyContact>? contacts() {
    final list = _list(_contactsKey);
    return list?.map(contactFromJson).toList();
  }

  Future<void> saveContacts(List<EmergencyContact> contacts) => _kv.write(
    _contactsKey,
    jsonEncode([for (final c in contacts) contactToJson(c)]),
  );

  // ── Saved trips (per account) ─────────────────────────────────────────────

  List<SavedTrip> trips(String userId) =>
      _list(_tripsKey(userId))?.map(tripFromJson).toList() ?? const [];

  Future<void> saveTrips(String userId, List<SavedTrip> trips) => _kv.write(
    _tripsKey(userId),
    jsonEncode([for (final t in trips) tripToJson(t)]),
  );

  Future<void> forgetTrips(String userId) => _kv.write(_tripsKey(userId), null);

  // ── Outbox ────────────────────────────────────────────────────────────────

  List<Map<String, dynamic>> outbox() => _list(_outboxKey) ?? const [];

  Future<void> saveOutbox(List<Map<String, dynamic>> ops) =>
      _kv.write(_outboxKey, ops.isEmpty ? null : jsonEncode(ops));

  static const _failedOutboxKey = 'outbox_failed.v1';
  static const _failedOutboxLimit = 50;

  /// Changes the server refused for good (say, the row was deleted on
  /// another phone), with the reason. Kept so nothing vanishes silently;
  /// only the newest few are kept.
  List<Map<String, dynamic>> failedOutbox() =>
      _list(_failedOutboxKey) ?? const [];

  Future<void> saveFailedOutbox(List<Map<String, dynamic>> ops) {
    final kept = ops.length > _failedOutboxLimit
        ? ops.sublist(ops.length - _failedOutboxLimit)
        : ops;
    return _kv.write(_failedOutboxKey, kept.isEmpty ? null : jsonEncode(kept));
  }

  // ── Network choice ────────────────────────────────────────────────────────

  static const _networkChosenKey = 'network_chosen.v1';

  /// True once the person picked a network by hand. Until then the app
  /// follows the SIM.
  bool networkChosen() => _kv.read(_networkChosenKey) == 'yes';

  Future<void> markNetworkChosen() => _kv.write(_networkChosenKey, 'yes');

  // ── Helpers ───────────────────────────────────────────────────────────────

  List<Map<String, dynamic>>? _list(String key) {
    final raw = _kv.read(key);
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return null; // a damaged entry must never crash the app
    }
  }
}

Map<String, dynamic> contactToJson(EmergencyContact c) => {
  'id': c.id,
  'name': c.name,
  'phone': c.phone,
  'preferred': c.preferred,
};

EmergencyContact contactFromJson(Map<String, dynamic> j) => EmergencyContact(
  id: j['id'] as String,
  name: j['name'] as String,
  phone: j['phone'] as String,
  preferred: j['preferred'] as bool? ?? false,
);

Map<String, dynamic> tripToJson(SavedTrip t) => {
  'id': t.id,
  'name': t.name,
  'routeId': t.routeId,
  'originId': t.originId,
  'destinationId': t.destinationId,
  'offlinePrepared': t.offlinePrepared,
  'kind': t.kind,
  'origin': ?t.origin?.toJson(),
  'destination': ?t.destination?.toJson(),
  'route': ?t.route?.toJson(),
};

SavedTrip tripFromJson(Map<String, dynamic> j) => SavedTrip(
  id: j['id'] as String,
  name: j['name'] as String,
  routeId: j['routeId'] as String,
  originId: j['originId'] as String,
  destinationId: j['destinationId'] as String,
  offlinePrepared: j['offlinePrepared'] as bool? ?? false,
  kind: j['kind'] as String? ?? 'saved',
  origin: _placeOrNull(j['origin']),
  destination: _placeOrNull(j['destination']),
  route: routeSnapshotOrNull(j['route']),
);

Place? _placeOrNull(Object? j) {
  if (j is! Map) return null;
  try {
    return Place.fromJson(j.cast<String, dynamic>());
  } catch (_) {
    return null;
  }
}

/// A route copy from storage or the account, or null if it's missing or
/// from a shape this version can't read.
JourneyRoute? routeSnapshotOrNull(Object? j) {
  if (j is! Map) return null;
  try {
    return JourneyRoute.fromJson(j.cast<String, dynamic>());
  } catch (_) {
    return null;
  }
}

/// [place] as stored with a trip, for the account copy.
Place? tripPlaceFromJson(Object? j) => _placeOrNull(j);

/// Overridden in `main()` with the phone's real storage. Tests get an empty
/// in-memory one unless they override it.
final localStoreProvider = Provider<LocalStore>(
  (ref) => LocalStore(MemoryKeyValue()),
);
