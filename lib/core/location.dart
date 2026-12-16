// Where the phone is, and whether SignalSafe may know.
//
// One place owns the location permission so every screen asks the same way:
//
//   • We never fire the system prompt cold. The first time it matters, a
//     short sheet says why (routes from where you are, signal around you,
//     your spot in an SOS text) with "Allow" and "Not now".
//   • "Not now" is remembered on the phone, so the map doesn't nag on every
//     open. Tapping My location, planning a route or opening SOS asks again,
//     because then the person clearly wants it.
//   • If Android has stopped showing the prompt (denied twice, or "Don't
//     ask again"), the sheet says so and opens Settings instead.
//   • If the phone's location is switched off, it opens location settings.
//
// SOS keeps its own fix-taking in features/sos/sos_logic.dart (it needs the
// accuracy and age of the fix) but goes through the same permission sheet.

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'local_store.dart';

/// What the app is allowed to do with location right now.
enum LocationAccess {
  /// Not checked yet.
  unknown,

  /// Allowed (while in use or always).
  granted,

  /// Not allowed, but the system will still show its prompt if we ask.
  denied,

  /// Not allowed, and the system won't prompt again: only Settings helps.
  blocked,

  /// The phone's location (GPS) is switched off.
  servicesOff,
}

/// The phone's location APIs. Swapped for a fake in tests.
abstract class LocationPlatform {
  Future<bool> servicesOn();

  /// The current permission, without prompting.
  Future<LocationAccess> check();

  /// Shows the system prompt (if the system still allows it).
  Future<LocationAccess> request();

  /// A fix the phone already has. Instant, may be old, may be null.
  Future<LatLng?> lastKnown();

  /// A fresh fix, or null if none comes in time.
  Future<LatLng?> current({Duration timeLimit});

  Future<bool> openAppSettings();
  Future<bool> openLocationSettings();
}

LocationAccess _fromGeolocator(LocationPermission p) => switch (p) {
  LocationPermission.always ||
  LocationPermission.whileInUse => LocationAccess.granted,
  LocationPermission.deniedForever => LocationAccess.blocked,
  LocationPermission.denied ||
  LocationPermission.unableToDetermine => LocationAccess.denied,
};

bool recentLocation(DateTime taken, DateTime now) {
  final age = now.difference(taken);
  return age >= const Duration(seconds: -5) &&
      age <= const Duration(minutes: 1);
}

class GeolocatorPlatformLocation implements LocationPlatform {
  const GeolocatorPlatformLocation();

  @override
  Future<bool> servicesOn() async {
    try {
      return await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<LocationAccess> check() async {
    try {
      return _fromGeolocator(await Geolocator.checkPermission());
    } catch (_) {
      return LocationAccess.denied;
    }
  }

  @override
  Future<LocationAccess> request() async {
    try {
      return _fromGeolocator(await Geolocator.requestPermission());
    } catch (_) {
      return LocationAccess.denied;
    }
  }

  @override
  Future<LatLng?> lastKnown() async {
    try {
      final p = await Geolocator.getLastKnownPosition();
      if (p == null || !recentLocation(p.timestamp, DateTime.now())) return null;
      return LatLng(p.latitude, p.longitude);
    } catch (_) {
      // Web has no last position. Fine: we wait for a fresh one.
      return null;
    }
  }

  @override
  Future<LatLng?> current({
    Duration timeLimit = const Duration(seconds: 15),
  }) async {
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
        ),
      );
      if (!recentLocation(p.timestamp, DateTime.now())) return null;
      return LatLng(p.latitude, p.longitude);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> openAppSettings() async {
    try {
      return await Geolocator.openAppSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openLocationSettings() async {
    try {
      return await Geolocator.openLocationSettings();
    } catch (_) {
      return false;
    }
  }
}

final locationPlatformProvider = Provider<LocationPlatform>(
  (ref) => const GeolocatorPlatformLocation(),
);

class UserLocationState {
  const UserLocationState({
    this.access = LocationAccess.unknown,
    this.fix,
    this.askedBefore = false,
    this.locating = false,
  });

  final LocationAccess access;

  /// Cleared when a refresh fails or access is revoked.
  final LatLng? fix;

  /// The explainer was shown once (Allow or Not now). The map won't show it
  /// again on its own.
  final bool askedBefore;

  /// Waiting for a fresh fix.
  final bool locating;

  bool get granted => access == LocationAccess.granted;

  UserLocationState copyWith({
    LocationAccess? access,
    LatLng? fix,
    bool? askedBefore,
    bool? locating,
    bool clearFix = false,
  }) => UserLocationState(
    access: access ?? this.access,
    fix: clearFix || (access != null && access != LocationAccess.granted)
        ? null : fix ?? this.fix,
    askedBefore: askedBefore ?? this.askedBefore,
    locating: locating ?? this.locating,
  );
}

class UserLocation extends Notifier<UserLocationState> {
  static const askedKey = 'location.asked.v1';

  LocationPlatform get _platform => ref.read(locationPlatformProvider);

  @override
  UserLocationState build() {
    final asked = ref.read(localStoreProvider).flag(askedKey);
    // Check quietly on start: if it's already allowed, find the phone. And
    // again whenever the app comes back, e.g. from Settings.
    Future.microtask(refresh);
    try {
      final life = AppLifecycleListener(onResume: refresh);
      ref.onDispose(life.dispose);
    } catch (_) {
      // No Flutter binding (plain Dart tests): nothing to listen to.
    }
    return UserLocationState(askedBefore: asked);
  }

  /// Re-reads the permission without prompting, and takes a fix if allowed.
  /// Call when the app comes back from Settings.
  Future<LocationAccess>? _refreshing;
  Future<LocationAccess>? _requesting;

  Future<LocationAccess> refresh() => _requesting ??
      (_refreshing ??= _refresh().whenComplete(() => _refreshing = null));

  Future<LocationAccess> _refresh() async {
    final access = await _currentAccess();
    if (!ref.mounted) return access;
    state = state.copyWith(access: access);
    if (access == LocationAccess.granted) await locate();
    return access;
  }

  /// Shows the system prompt. Remembers that we asked.
  Future<LocationAccess> request() =>
      _requesting ??= _request().whenComplete(() => _requesting = null);

  Future<LocationAccess> _request() async {
    markAsked();
    final running = _refreshing;
    if (running != null) await running;
    if (!ref.mounted) return LocationAccess.denied;
    final enabled = await _platform.servicesOn();
    if (!ref.mounted) return LocationAccess.denied;
    if (!enabled) {
      state = state.copyWith(access: LocationAccess.servicesOff);
      return LocationAccess.servicesOff;
    }
    var access = await _platform.check();
    if (!ref.mounted) return access;
    if (access == LocationAccess.denied) access = await _platform.request();
    if (!ref.mounted) return access;
    state = state.copyWith(access: access);
    if (access == LocationAccess.granted) await locate();
    return access;
  }

  /// Takes a fix: the last known one right away, then a fresh one.
  Future<LatLng?> locate({
    Duration timeLimit = const Duration(seconds: 15),
  }) async {
    state = state.copyWith(locating: true);
    final last = await _platform.lastKnown();
    if (!ref.mounted) return last;
    if (last != null && state.granted) state = state.copyWith(fix: last);
    final fresh = await _platform.current(timeLimit: timeLimit);
    if (!ref.mounted) return fresh ?? last;
    if (!state.granted) return null;
    final result = fresh ?? last;
    state = state.copyWith(fix: result, clearFix: result == null, locating: false);
    return result;
  }

  /// "Not now" (or Allow): don't bring the sheet up on its own again.
  void markAsked() {
    if (state.askedBefore) return;
    state = state.copyWith(askedBefore: true);
    unawaited(ref.read(localStoreProvider).setFlag(askedKey, true));
  }

  Future<bool> openSettings() => state.access == LocationAccess.servicesOff
      ? _platform.openLocationSettings()
      : _platform.openAppSettings();

  Future<LocationAccess> _currentAccess() async {
    if (!await _platform.servicesOn()) return LocationAccess.servicesOff;
    return _platform.check();
  }
}

final userLocationProvider = NotifierProvider<UserLocation, UserLocationState>(
  UserLocation.new,
);
