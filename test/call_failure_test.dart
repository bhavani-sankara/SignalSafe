import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/features/map/search_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('callFailure', () {
    test('no response at all means offline', () {
      expect(callFailure(const FunctionsFetchException()), CallFailure.offline);
    });

    test('an error status from the server is a server problem', () {
      expect(
        callFailure(const FunctionsHttpException(status: 502)),
        CallFailure.server,
      );
      expect(
        callFailure(const FunctionsRelayException(status: 500)),
        CallFailure.server,
      );
    });

    test('a timeout is slow, not offline', () {
      expect(callFailure(TimeoutException('x')), CallFailure.slow);
    });
  });

  group('routeFailureText', () {
    test('a server error does not blame the internet', () {
      final text = routeFailureText(
        const FunctionsHttpException(status: 502),
        'Mysuru',
      );
      expect(
        text,
        "Couldn't load routes to Mysuru right now. Try again in a moment.",
      );
      expect(text.toLowerCase(), isNot(contains('internet')));
    });

    test('offline says so', () {
      expect(
        routeFailureText(const FunctionsFetchException(), 'Mysuru'),
        contains("You're offline"),
      );
    });
  });

  test('searchFailureText fits each case', () {
    expect(searchFailureText(CallFailure.offline), contains('offline'));
    expect(searchFailureText(CallFailure.slow), contains('too long'));
    expect(searchFailureText(CallFailure.server), contains("isn't working"));
  });
}
