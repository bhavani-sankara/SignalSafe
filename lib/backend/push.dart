// Registering this phone for push notifications.
//
// Not switched on yet: the app needs the firebase_messaging package and a
// Firebase project (google-services.json) first. Once those are in, after
// sign-in call:
//
//     final token = await FirebaseMessaging.instance.getToken();
//     await ref.read(devicePushProvider)?.register(token!, 'android');
//
// and on sign-out call unregister(token) so the next person to use the
// phone doesn't get your alerts.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backend.dart';

class DevicePush {
  DevicePush(this._rpc);

  final Future<dynamic> Function(String fn, Map<String, dynamic> params) _rpc;

  Future<void> register(String token, String platform) {
    assert(const {'android', 'ios', 'web'}.contains(platform));
    return _rpc('register_device', {
      'device_token': token,
      'device_platform': platform,
    });
  }

  Future<void> unregister(String token) =>
      _rpc('unregister_device', {'device_token': token});
}

/// Null in demo mode.
final devicePushProvider = Provider<DevicePush?>((ref) {
  final db = ref.watch(supabaseProvider);
  return db == null ? null : DevicePush((fn, p) => db.rpc(fn, params: p));
});
