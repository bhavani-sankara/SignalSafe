import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('signalsafe/voice_search');

/// The Android activity delegates recording and recognition to the phone's
/// installed speech provider. Other platforms retain normal typed search.
bool get voiceSearchSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Returns the recognized place name, or null if the user cancels.
Future<String?> recognizePlaceName() async {
  if (!voiceSearchSupported) {
    throw PlatformException(code: 'unavailable');
  }
  try {
    final text = (await _channel.invokeMethod<String>('recognize'))?.trim();
    return text == null || text.isEmpty ? null : text;
  } on MissingPluginException {
    throw PlatformException(code: 'unavailable');
  }
}

String voiceSearchErrorMessage(PlatformException error) => switch (error.code) {
  'unavailable' => 'Voice search is unavailable on this device. Type a place instead.',
  'permission' => 'Microphone access was blocked. Type a place instead.',
  'no_match' => 'No speech recognized. Try again or type a place.',
  'busy' => 'Voice search is already open.',
  _ => 'Couldn\'t recognize speech. Try again or type a place.',
};
