// Who is signed in, as a simple value the screens can watch.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backend.dart';

class Account {
  const Account({required this.id, this.email, this.name});

  final String id;
  final String? email;

  /// From Google, or what they typed when signing up.
  final String? name;
}

/// Null when signed out, and always null in demo mode.
final accountProvider = StreamProvider<Account?>((ref) async* {
  final auth = ref.watch(authRepositoryProvider);
  if (auth == null) {
    yield null;
    return;
  }
  Account? current() {
    final u = auth.currentUser;
    if (u == null) return null;
    final meta = u.userMetadata ?? const {};
    return Account(
      id: u.id,
      email: u.email,
      name: (meta['full_name'] ?? meta['name']) as String?,
    );
  }

  yield current();
  await for (final _ in auth.changes) {
    yield current();
  }
});

/// The signed-in account right now, without waiting.
final currentAccountProvider = Provider<Account?>(
  (ref) => ref.watch(accountProvider).value,
);
