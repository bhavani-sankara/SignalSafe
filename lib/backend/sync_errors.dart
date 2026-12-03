// Sorts a failed database call into "try again later" or "this will never
// work", so the outbox only gives up on a change when retrying can't help.
//
// Before this, anything that wasn't plainly "no signal" (a 503 while
// Supabase restarts, an expired login, a timeout behind a captive portal)
// was treated as final, and the change was thrown away. Now only a real
// refusal from the database does that, and even then the change is parked
// on the phone instead of deleted.

import 'dart:async';
import 'dart:io' show SocketException;

import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthException, AuthRetryableFetchException, PostgrestException;

enum SyncFailure {
  /// No connection at all. Wait for signal.
  offline,

  /// The server is there but can't take it right now (overloaded, restarting,
  /// login expired, rate limited). Try again with backoff.
  retryLater,

  /// The server already has it (a unique key says it exists). Count as sent.
  alreadyDone,

  /// The server understood and said no (bad data, not allowed, row gone).
  /// Retrying gives the same answer.
  permanent,
}

/// True when [e] means "couldn't reach the server" rather than "the server
/// said no".
bool isOffline(Object e) {
  if (e is SocketException ||
      e is TimeoutException ||
      e is AuthRetryableFetchException) {
    return true;
  }
  final text = '$e';
  return text.contains('SocketException') ||
      text.contains('ClientException') ||
      text.contains('Failed host lookup') ||
      text.contains('Connection closed') ||
      text.contains('Connection refused') ||
      text.contains('Network is unreachable');
}

SyncFailure classifySyncError(Object e) {
  if (isOffline(e)) return SyncFailure.offline;
  if (e is PostgrestException) return _postgrest(e.code);
  if (e is AuthException) {
    // A login problem stops every call, not just this one. Once the person
    // signs in again the change can still go through.
    return SyncFailure.retryLater;
  }
  // Something we don't recognise. Keeping a change by mistake costs a retry;
  // dropping one by mistake loses someone's data. Keep it.
  return SyncFailure.retryLater;
}

SyncFailure _postgrest(String? code) {
  if (code == null || code.isEmpty) return SyncFailure.retryLater;

  // The body wasn't JSON (a proxy or gateway answered), so postgrest put the
  // HTTP status in `code`. (Postgres codes are five characters, and many of
  // them are digits too, like 23505.)
  final status = code.length == 3 ? int.tryParse(code) : null;
  if (status != null) {
    if (status >= 500 || status == 401 || status == 408 || status == 429) {
      return SyncFailure.retryLater;
    }
    return status >= 400 ? SyncFailure.permanent : SyncFailure.retryLater;
  }

  // PostgREST's own codes.
  if (code.startsWith('PGRST')) {
    // PGRST0xx: can't reach the database. PGRST3xx: the login token.
    if (code.startsWith('PGRST0') || code.startsWith('PGRST3')) {
      return SyncFailure.retryLater;
    }
    return SyncFailure.permanent; // bad request, row not found, schema
  }

  // Postgres SQLSTATE codes.
  if (code == '23505') return SyncFailure.alreadyDone; // unique: already there
  final cls = code.length >= 2 ? code.substring(0, 2) : code;
  switch (cls) {
    case '08': // connection trouble
    case '40': // serialization failure / deadlock
    case '53': // out of resources
    case '57': // shutting down, statement timeout
    case '58': // system error
      return SyncFailure.retryLater;
    default:
      // 22 bad data, 23 check/foreign key, 42 not allowed / no such column,
      // P0 raised by our own triggers (e.g. report rate limit).
      return SyncFailure.permanent;
  }
}
