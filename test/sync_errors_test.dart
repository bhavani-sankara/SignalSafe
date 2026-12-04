// Which failed database calls are worth retrying, and which never will be.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/backend/sync_errors.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

PostgrestException pg(String? code) =>
    PostgrestException(message: 'x', code: code);

void main() {
  test('no connection is offline', () {
    expect(
      classifySyncError(const SocketException('Network is unreachable')),
      SyncFailure.offline,
    );
    expect(classifySyncError(TimeoutException('slow')), SyncFailure.offline);
  });

  test('server trouble and login trouble are retried later', () {
    for (final code in [
      '500', '502', '503', '504', '429', '408', '401', // HTTP from a gateway
      'PGRST000', 'PGRST001', 'PGRST002', // database unreachable
      'PGRST301', 'PGRST303', // JWT
      '40001', '40P01', '53300', '57014', '08006', // Postgres, transient
      null,
    ]) {
      expect(classifySyncError(pg(code)), SyncFailure.retryLater, reason: code);
    }
    expect(
      classifySyncError(const AuthException('refresh failed')),
      SyncFailure.retryLater,
    );
    expect(classifySyncError(StateError('?')), SyncFailure.retryLater);
  });

  test('a clear refusal is permanent', () {
    for (final code in [
      '23514',
      '23503',
      '23502',
      '22P02',
      '42501',
      '42703',
      'P0001',
      'PGRST116',
      'PGRST204',
      '400',
      '403',
      '404',
      '409',
    ]) {
      expect(classifySyncError(pg(code)), SyncFailure.permanent, reason: code);
    }
  });

  test('a duplicate means the server already has it', () {
    expect(classifySyncError(pg('23505')), SyncFailure.alreadyDone);
  });
}
