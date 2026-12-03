// Crash reporting: so we hear about crashes from real phones instead of
// waiting for someone to tell us SOS didn't open.
//
// Uses Sentry's free Developer plan (5,000 errors a month, no card needed).
// It's off unless the build is given a project key:
//
//   flutter build apk --dart-define=SENTRY_DSN=https://…ingest.sentry.io/…
//
// Without one, nothing is set up and nothing leaves the phone; errors only
// go to the debug log, as before.
//
// This is a safety app, so reports are kept free of personal data:
//   • no IP address, user id, email or device name (sendDefaultPii off)
//   • no screenshots or view hierarchy
//   • no query strings or request bodies (they can hold places and phone
//     numbers), and no breadcrumbs from typed text
//   • coordinates and phone numbers are blanked out of messages
// What's left is the stack trace, app version and OS: enough to fix a bug.

import 'package:flutter/foundation.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

const _dsn = String.fromEnvironment('SENTRY_DSN');

/// True when this build sends crash reports.
bool get crashReportingEnabled => _dsn.isNotEmpty;

/// Starts crash reporting (if this build has a key), then runs [app].
/// Sentry hooks Flutter's error handlers itself (FlutterError.onError and
/// PlatformDispatcher.onError), so uncaught errors anywhere get reported.
Future<void> runWithCrashReporting(Future<void> Function() app) async {
  if (!crashReportingEnabled) return app();
  await SentryFlutter.init((o) {
    o.dsn = _dsn;
    o.environment = kReleaseMode ? 'production' : 'debug';
    o.sendDefaultPii = false;
    o.attachScreenshot = false;
    o.attachViewHierarchy = false;
    o.tracesSampleRate = 0; // errors only: keeps us inside the free plan
    o.beforeSend = (event, _) => scrubEvent(event);
    o.beforeBreadcrumb = (crumb, _) => scrubBreadcrumb(crumb);
  }, appRunner: app);
}

/// Reports an error that was caught and handled, but that we still want to
/// know about. Does nothing when crash reporting is off.
Future<void> reportHandledError(Object error, StackTrace? stack) async {
  debugPrint('Handled error: $error');
  if (!crashReportingEnabled) return;
  await Sentry.captureException(error, stackTrace: stack);
}

// ── Scrubbing ───────────────────────────────────────────────────────────────

final _coords = RegExp(r'-?\d{1,3}\.\d{3,}\s*,\s*-?\d{1,3}\.\d{3,}');
final _phone = RegExp(r'\+?\d[\d ()-]{6,}\d');

/// Blanks out anything that looks like a location or a phone number.
@visibleForTesting
String scrubText(String text) =>
    text.replaceAll(_coords, '[location]').replaceAll(_phone, '[number]');

@visibleForTesting
SentryEvent? scrubEvent(SentryEvent event) {
  event.user = null;
  event.serverName = null;
  final message = event.message;
  if (message != null) {
    event.message = SentryMessage(
      scrubText(message.formatted),
      template: message.template == null ? null : scrubText(message.template!),
    );
  }
  for (final e in event.exceptions ?? const <SentryException>[]) {
    final v = e.value;
    if (v != null) e.value = scrubText(v);
  }
  final request = event.request;
  if (request != null) {
    event.request = SentryRequest(
      method: request.method,
      url: _withoutQuery(request.url),
    );
  }
  return event;
}

@visibleForTesting
Breadcrumb? scrubBreadcrumb(Breadcrumb? crumb) {
  if (crumb == null) return null;
  // Typed text and taps on list items can carry names and addresses.
  if (crumb.category == 'ui.click' || crumb.category == 'ui.input') {
    return null;
  }
  final data = crumb.data;
  return Breadcrumb(
    message: crumb.message == null ? null : scrubText(crumb.message!),
    category: crumb.category,
    type: crumb.type,
    level: crumb.level,
    timestamp: crumb.timestamp,
    data: data == null
        ? null
        : {
            for (final MapEntry(:key, :value) in data.entries)
              if (key != 'http.query' && key != 'http.fragment')
                key: key == 'url' && value is String
                    ? _withoutQuery(value)
                    : value,
          },
  );
}

String? _withoutQuery(String? url) {
  if (url == null) return null;
  final cut = url.indexOf('?');
  return cut < 0 ? url : url.substring(0, cut);
}
