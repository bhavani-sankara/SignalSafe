import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/map/voice_search.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('signalsafe/voice_search');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('voice search returns trimmed recognized place text', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'recognize');
      return '  Srisailam & Dam  ';
    });
    expect(await recognizePlaceName(), 'Srisailam & Dam');
  });

  test('cancellation and blank recognition leave search unchanged', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await recognizePlaceName(), isNull);
    messenger.setMockMethodCallHandler(channel, (_) async => '  ');
    expect(await recognizePlaceName(), isNull);
  });

  test('recognizer errors have an actionable fallback', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'no_match');
    });
    await expectLater(
      recognizePlaceName(),
      throwsA(isA<PlatformException>().having(
        (error) => error.code,
        'code',
        'no_match',
      )),
    );
    expect(
      voiceSearchErrorMessage(PlatformException(code: 'no_match')),
      contains('type a place'),
    );
  });

  test('unsupported platforms do not call the native bridge', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(voiceSearchSupported, isFalse);
    await expectLater(recognizePlaceName(), throwsA(isA<PlatformException>()));
  });
}
