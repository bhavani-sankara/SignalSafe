// Crash reports must never carry where someone is or who they'd call.

import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:signalsafe/core/crash_reporting.dart';

void main() {
  test('off unless the build has a key', () {
    expect(crashReportingEnabled, isFalse);
  });

  test('locations and phone numbers are blanked out', () {
    expect(
      scrubText('No route from 17.4401, 78.3489 for +91 98490 11223'),
      'No route from [location] for [number]',
    );
    expect(scrubText('Bad state: list is empty'), 'Bad state: list is empty');
  });

  test('events lose the user, messages and query strings', () {
    final event = SentryEvent(
      user: SentryUser(id: 'u1', email: 'r@example.com'),
      serverName: 'Pixel of Rehaan',
      message: SentryMessage('Calling +91 98490 11223'),
      exceptions: [SentryException(type: 'X', value: 'at 17.44012,78.34891')],
      request: SentryRequest(
        url: 'https://x.supabase.co/rest/v1/contacts?phone=eq.9849011223',
        queryString: 'phone=eq.9849011223',
      ),
    );
    final out = scrubEvent(event)!;
    expect(out.user, isNull);
    expect(out.serverName, isNull);
    expect(out.message!.formatted, 'Calling [number]');
    expect(out.exceptions!.single.value, 'at [location]');
    expect(out.request!.url, 'https://x.supabase.co/rest/v1/contacts');
    expect(out.request!.queryString, isNull);
  });

  test('breadcrumbs drop typed text and query strings', () {
    expect(scrubBreadcrumb(Breadcrumb(category: 'ui.click')), isNull);
    final http = scrubBreadcrumb(
      Breadcrumb.http(
        url: Uri.parse('https://api.geoapify.com/v1/geocode?text=Home'),
        method: 'GET',
      ),
    )!;
    expect(http.data!['url'], 'https://api.geoapify.com/v1/geocode');
    expect(http.data!.containsKey('http.query'), isFalse);
  });
}
