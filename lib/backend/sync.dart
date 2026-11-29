// Keeps the app's in-memory Session and the database in step.
//
// How it works, in plain words:
//   • When you sign in, we fetch your profile, trips, contacts and recent
//     searches and put them into the Session the screens already read.
//   • After that we watch the Session. Whenever a screen changes it (adds a
//     contact, renames a trip, posts a report…) we compare it with the last
//     version we saw and send only the difference to the database.
//   • Community reports load for everyone, signed in or not, and refresh
//     live when someone else posts or votes.
//
// The screens don't know any of this happens. That's the point: the same
// screens work in demo mode, and the database can change without touching
// UI code.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;

import '../core/models.dart';
import '../core/session.dart';
import 'account.dart';
import 'backend.dart';
import 'mappers.dart';

/// Snackbars from places that have no BuildContext (like this file).
final messengerKey = GlobalKey<ScaffoldMessengerState>();

/// Watch this once near the top of the app to switch syncing on.
/// Does nothing in demo mode.
final sessionSyncProvider = Provider<SessionSync?>((ref) {
  if (!ref.watch(backendEnabledProvider)) return null;
  final sync = SessionSync(ref);
  ref.onDispose(sync.dispose);
  sync.start();
  return sync;
});

/// What changed between two lists of things that have ids.
class ListDiff<T> {
  ListDiff(this.added, this.removed, this.changed);
  final List<T> added;
  final List<T> removed;
  final List<T> changed;

  bool get isEmpty => added.isEmpty && removed.isEmpty && changed.isEmpty;
}

ListDiff<T> diffById<T>(
  List<T> before,
  List<T> after,
  String Function(T) id,
  bool Function(T a, T b) same,
) {
  final old = {for (final x in before) id(x): x};
  final now = {for (final x in after) id(x): x};
  return ListDiff(
    [
      for (final x in after)
        if (!old.containsKey(id(x))) x,
    ],
    [
      for (final x in before)
        if (!now.containsKey(id(x))) x,
    ],
    [
      for (final x in after)
        if (old[id(x)] case final o? when !same(o, x)) x,
    ],
  );
}

class SessionSync {
  SessionSync(this._ref);

  final Ref _ref;

  /// The last Session we know the database agrees with.
  Session? _shadow;

  /// Who we last loaded data for.
  String? _userId;

  /// True while we write into the Session ourselves, so we don't send our
  /// own writes back to the database.
  bool _quiet = false;

  /// Database calls run one at a time, in order. Then "add a contact" always
  /// finishes before "rename that contact" starts.
  Future<void> _queue = Future.value();

  /// Ids made on the phone → the id the database gave them.
  final Map<String, String> _serverIds = {};

  RealtimeChannel? _live;
  Timer? _reloadSoon;

  TripsRepository get _trips => _ref.read(tripsRepositoryProvider)!;
  ContactsRepository get _contacts => _ref.read(contactsRepositoryProvider)!;
  RecentSearchesRepository get _recents =>
      _ref.read(recentSearchesRepositoryProvider)!;
  ProfileRepository get _profile => _ref.read(profileRepositoryProvider)!;
  CommunityRepository get _community => _ref.read(communityRepositoryProvider)!;

  bool get _signedIn => _userId != null;

  void start() {
    _ref.listen<Session?>(
      sessionProvider,
      (_, next) => _onSession(next),
      fireImmediately: true,
    );
    _ref.listen<Account?>(
      currentAccountProvider,
      (_, next) => _onAccount(next),
      fireImmediately: true,
    );
    _run(_loadReports);
    try {
      _live = _community.watch(() {
        _reloadSoon?.cancel();
        _reloadSoon = Timer(const Duration(seconds: 1), () {
          _run(_loadReports);
        });
      });
    } catch (e) {
      debugPrint('Live reports unavailable: $e');
    }
  }

  void dispose() {
    _reloadSoon?.cancel();
    _live?.unsubscribe();
  }

  /// Resolves once every queued database call has finished. Handy in tests.
  Future<void> get idle => _queue;

  // ── Plumbing ──────────────────────────────────────────────────────────────

  void _run(Future<void> Function() job, {String? failMessage}) {
    _queue = _queue.then((_) async {
      try {
        await job();
      } catch (e) {
        debugPrint('Sync failed: $e');
        if (failMessage != null) _say(failMessage);
      }
    });
  }

  void _say(String text) =>
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));

  /// Writes into the Session without echoing it back to the database.
  void _apply(Session Function(Session s) change) {
    _quiet = true;
    try {
      _ref.read(sessionProvider.notifier).update(change);
    } finally {
      _quiet = false;
    }
    _shadow = _ref.read(sessionProvider);
  }

  String _sid(String id) => _serverIds[id] ?? id;

  Future<Catalog> _catalog() => _ref.read(catalogProvider.future);

  // ── Sign in / sign out ────────────────────────────────────────────────────

  void _onAccount(Account? account) {
    final id = account?.id;
    if (id == _userId) return; // token refresh, same person
    _userId = id;
    _serverIds.clear();
    if (account == null) {
      _apply(
        (s) => s.copyWith(
          contacts: const [],
          trips: const [],
          recents: const [],
          flaggedIds: const {},
          userName: '',
        ),
      );
      _run(_loadReports);
      return;
    }
    _run(() => _hydrate(account), failMessage: "Couldn't load your account.");
  }

  Future<void> _hydrate(Account account) async {
    final catalog = await _catalog();
    final local = _ref.read(sessionProvider);

    // Anything added while signed out gets saved to the account first, so
    // signing in never loses an emergency contact.
    for (final c in local?.contacts ?? const <EmergencyContact>[]) {
      if (!isServerId(c.id)) await _contacts.add(contactToRow(c));
    }
    for (final t in local?.trips ?? const <SavedTrip>[]) {
      if (!isServerId(t.id)) await _trips.save(tripToRow(t, catalog));
    }

    final profile = await _profile.mine();
    final trips = await _trips.all();
    final contacts = await _contacts.all();
    final recents = await _recents.all(limit: 8);
    if (_userId != account.id) return; // signed out meanwhile

    final name = (profile?.name.isNotEmpty ?? false)
        ? profile!.name
        : account.name ?? account.email?.split('@').first ?? '';
    _apply(
      (s) => s.copyWith(
        userName: name,
        preferredOperator: profile?.preferredOperator,
        darkMode: profile?.darkMode,
        notify: profile == null ? null : notifyFromMap(profile.notifyPrefs),
        contacts: [for (final c in contacts) contactFromRow(c)],
        trips: [for (final t in trips) ?tripFromRow(t, catalog)],
        recents: recents,
      ),
    );
    await _loadReports();
  }

  // ── Community reports ─────────────────────────────────────────────────────

  Future<void> _loadReports() async {
    final catalog = await _catalog();
    final box = catalogBounds(catalog);
    final rows = await _community.inView(
      southWest: box.southWest,
      northEast: box.northEast,
      within: const Duration(days: 30),
    );
    final now = DateTime.now();
    _apply((s) {
      // Keep reports still on their way up, so they don't flicker away.
      final pending = s.reports.where((r) => !isServerId(r.id));
      return s.copyWith(
        reports: [...pending, for (final r in rows) reportFromRow(r, now)],
        flaggedIds: _signedIn
            ? {
                for (final r in rows)
                  if (r.myVote == 'outdated') r.id,
              }
            : s.flaggedIds,
      );
    });
  }

  // ── Local change → database ───────────────────────────────────────────────

  void _onSession(Session? next) {
    final before = _shadow;
    _shadow = next;
    if (_quiet || before == null || next == null || !_signedIn) return;

    _syncProfile(before, next);
    _syncContacts(before, next);
    _syncTrips(before, next);
    _syncRecents(before, next);
    _syncReports(before, next);
    _syncFlags(before, next);
  }

  void _syncProfile(Session a, Session b) {
    final name = a.userName != b.userName ? b.userName : null;
    final op = a.preferredOperator != b.preferredOperator
        ? b.preferredOperator
        : null;
    final dark = a.darkMode != b.darkMode ? b.darkMode : null;
    final notify =
        notifyToMap(a.notify).toString() != notifyToMap(b.notify).toString()
        ? notifyToMap(b.notify)
        : null;
    if (name == null && op == null && dark == null && notify == null) return;
    _run(
      () => _profile.update(
        name: name,
        preferredOperator: op,
        darkMode: dark,
        notifyPrefs: notify,
      ),
      failMessage: "Couldn't save your profile change.",
    );
  }

  void _syncContacts(Session a, Session b) {
    final d = diffById<EmergencyContact>(
      a.contacts,
      b.contacts,
      (c) => c.id,
      (x, y) =>
          x.name == y.name && x.phone == y.phone && x.preferred == y.preferred,
    );
    if (d.isEmpty) return;
    const fail = "Couldn't back up that contact. It's still on this phone.";
    // Un-prefer first, so there's never two preferred contacts at once.
    final changed = [...d.changed]
      ..sort((x, y) => (x.preferred ? 1 : 0) - (y.preferred ? 1 : 0));
    for (final c in d.removed) {
      _run(() async {
        final id = _sid(c.id);
        if (isServerId(id)) await _contacts.remove(id);
      }, failMessage: fail);
    }
    for (final c in changed) {
      _run(() async {
        final id = _sid(c.id);
        if (!isServerId(id)) return;
        await _contacts.update(
          ContactRow(
            id: id,
            name: c.name,
            phone: c.phone,
            preferred: c.preferred,
          ),
        );
      }, failMessage: fail);
    }
    for (final c in d.added) {
      if (isServerId(c.id)) continue;
      _run(() async {
        final saved = await _contacts.add(contactToRow(c));
        _serverIds[c.id] = saved.id!;
        _apply(
          (s) => s.copyWith(
            contacts: [
              for (final x in s.contacts)
                x.id == c.id ? contactFromRow(saved) : x,
            ],
          ),
        );
      }, failMessage: fail);
    }
  }

  void _syncTrips(Session a, Session b) {
    final d = diffById<SavedTrip>(
      a.trips,
      b.trips,
      (t) => t.id,
      (x, y) => x.name == y.name && x.offlinePrepared == y.offlinePrepared,
    );
    if (d.isEmpty) return;
    const fail = "Couldn't save that trip to your account.";
    final before = {for (final t in a.trips) t.id: t};
    for (final t in d.removed) {
      _run(() async {
        final id = _sid(t.id);
        if (isServerId(id)) await _trips.remove(id);
      }, failMessage: fail);
    }
    for (final t in d.changed) {
      final old = before[t.id]!;
      _run(() async {
        final id = _sid(t.id);
        if (!isServerId(id)) return;
        if (old.name != t.name) await _trips.rename(id, t.name);
        if (old.offlinePrepared != t.offlinePrepared) {
          await _trips.setOfflinePrepared(id, t.offlinePrepared);
        }
      }, failMessage: fail);
    }
    for (final t in d.added) {
      if (isServerId(t.id)) continue;
      _run(() async {
        final saved = await _trips.save(tripToRow(t, await _catalog()));
        _serverIds[t.id] = saved.id!;
        _apply(
          (s) => s.copyWith(
            trips: [
              for (final x in s.trips)
                x.id == t.id
                    ? SavedTrip(
                        id: saved.id!,
                        name: x.name,
                        routeId: x.routeId,
                        originId: x.originId,
                        destinationId: x.destinationId,
                        offlinePrepared: x.offlinePrepared,
                        kind: x.kind,
                      )
                    : x,
            ],
          ),
        );
      }, failMessage: fail);
    }
  }

  void _syncRecents(Session a, Session b) {
    if (b.recents.isEmpty && a.recents.isNotEmpty) {
      _run(_recents.clear);
    } else if (b.recents.isNotEmpty &&
        (a.recents.isEmpty || a.recents.first != b.recents.first)) {
      final query = b.recents.first;
      _run(() => _recents.record(query));
    }
  }

  void _syncReports(Session a, Session b) {
    final known = {for (final r in a.reports) r.id};
    for (final r in b.reports) {
      if (known.contains(r.id) || isServerId(r.id)) continue;
      _queue = _queue.then((_) async {
        try {
          await _community.post(
            point: r.point,
            level: r.level,
            operator: r.operator,
            tech: r.tech,
            comment: r.comment,
          );
        } catch (e) {
          debugPrint('Report failed: $e');
          _apply(
            (s) => s.copyWith(
              reports: s.reports.where((x) => x.id != r.id).toList(),
            ),
          );
          _say(
            '$e'.contains('Too many reports')
                ? 'You\'ve posted 10 reports this hour. Try again later.'
                : "Couldn't post your report. Check your connection.",
          );
          return;
        }
        // Swap the phone's copy for the real one (with its real id).
        _apply(
          (s) => s.copyWith(
            reports: s.reports.where((x) => x.id != r.id).toList(),
          ),
        );
        await _loadReports();
      });
    }
  }

  void _syncFlags(Session a, Session b) {
    for (final id in b.flaggedIds.difference(a.flaggedIds)) {
      if (!isServerId(id)) continue;
      _run(
        () => _community.vote(id, 'outdated'),
        failMessage: "Couldn't send your flag.",
      );
    }
    for (final id in a.flaggedIds.difference(b.flaggedIds)) {
      if (!isServerId(id)) continue;
      _run(() => _community.clearVote(id));
    }
  }
}
