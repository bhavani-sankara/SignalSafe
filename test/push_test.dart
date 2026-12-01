import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/backend/push.dart';

void main() {
  test('register and unregister call the database functions', () async {
    final calls = <(String, Map<String, dynamic>)>[];
    final push = DevicePush((fn, p) async => calls.add((fn, p)));
    await push.register('token-123', 'android');
    await push.unregister('token-123');
    expect(calls.map((c) => c.$1), ['register_device', 'unregister_device']);
    expect(calls[0].$2, {
      'device_token': 'token-123',
      'device_platform': 'android',
    });
    expect(calls[1].$2, {'device_token': 'token-123'});
  });
}
