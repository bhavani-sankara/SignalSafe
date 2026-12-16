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
//   • No signal, or the server is having a bad moment? Changes wait in an
//     outbox on the phone (local_store.dart) and go out by themselves later,
//     with growing gaps between tries. A change is only taken out of the
//     outbox once the server has it, or once the server clearly refuses it
//     (then it's parked on the phone and the person is told). See
//     sync_errors.dart for which errors count as which.
//   • Emergency contacts always stay on the phone, even after signing out,
//     because SOS has to work without an account or internet.
//
// The screens don't know any of this happens. That's the point: the same
// screens work in demo mode, and the database can change without touching
// UI code.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;

import 'package:latlong2/latlong.dart' show LatLng;
import '../core/location.dart';
import '../core/local_store.dart';
import '../core/models.dart';
import '../core/session.dart';
import 'account.dart';
import 'backend.dart';
import 'mappers.dart';
import 'sync_errors.dart';

/// Snackbars from places that have no BuildContext (like this file).
final messengerKey = GlobalKey<ScaffoldMessengerState>();

/// Watch this once near the top of the app to switch syncing on.
/// Does nothing in demo mode.
final sessionSyncProvider = Provider<SessionSync?>((ref) {
  if (!ref.watch(backendEnabledProvider) || !ref.watch(backendReadyProvider)) {
    return null;
  }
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

  /// Retries the outbox (and a failed sign-in load) every so often.
  Timer? _retry;
  AppLifecycleListener? _lifecycle;

  /// The sign-in load failed for lack of signal; try again later.
  bool _needsHydrate = false;

  /// Backoff after a failed retry: 15 s, 30 s, 1 min… up to 5 min. The 45 s
  /// tick skips while we're holding off; coming back to the app doesn't.
  int _failures = 0;
  DateTime? _holdUntil;
  Timer? _backoff;
  final _random = math.Random();

  /// Catalog place id → saved_places row id.
  final Map<String, String> _placeIds = {};

  /// Only say "you're offline" once per dry spell.
  bool _toldOffline = false;

  LocalStore get _store => _ref.read(localStoreProvider);

  TripsRepository get _trips => _ref.read(tripsRepositoryProvider)!;
  ContactsRepository get _contacts => _ref.read(contactsRepositoryProvider)!;
  RecentSearchesRepository get _recents =>
      _ref.read(recentSearchesRepositoryProvider)!;
  ProfileRepository get _profile => _ref.read(profileRepositoryProvider)!;
  CommunityRepository get _community => _ref.read(communityRepositoryProvider)!;
  SavedPlacesRepository get _places =>
      _ref.read(savedPlacesRepositoryProvider)!;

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
    _ref.listen(userLocationProvider.select((s) => s.fix), (_, fix) {
      if (fix != null) _run(_loadReports);
    });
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
    _retry = Timer.periodic(
      const Duration(seconds: 45),
      (_) => retryNow(force: false),
    );
    try {
      _lifecycle = AppLifecycleListener(onResume: retryNow);
    } catch (_) {
      // No Flutter binding (plain Dart tests): the timer still retries.
    }
  }

  void dispose() {
    _reloadSoon?.cancel();
    _retry?.cancel();
    _backoff?.cancel();
    _lifecycle?.dispose();
    _live?.unsubscribe();
  }

  /// Try the outbox and any failed load again. Runs by itself (every 45 s,
  /// and when a backoff wait ends) and when the app comes back to the front.
  /// With [force] false it waits out the current backoff.
  void retryNow({bool force = true}) {
    final id = _userId;
    if (id == null) return;
    final hold = _holdUntil;
    if (!force && hold != null && DateTime.now().isBefore(hold)) return;
    if (_needsHydrate) {
      _needsHydrate = false;
      _run(() => _hydrate(id));
    } else if (_store.outbox().any((op) => op['user'] == id)) {
      _run(() async {
        try {
          await _flush();
        } catch (e) {
          // Still can't get through. The change stays in the outbox.
          if (classifySyncError(e) == SyncFailure.permanent) rethrow;
          debugPrint('Outbox waiting: $e');
          _backOff();
        }
      });
    }
  }

  /// Wait longer after each failed try, with a little jitter so a fleet of
  /// phones coming out of the same outage doesn't hit the server at once.
  void _backOff() {
    _failures++;
    final seconds = math.min(300, 15 * math.pow(2, _failures - 1));
    final wait = Duration(
      milliseconds: (seconds * 1000 * (0.8 + _random.nextDouble() * 0.4))
          .round(),
    );
    _holdUntil = DateTime.now().add(wait);
    _backoff?.cancel();
    _backoff = Timer(wait, retryNow);
  }

  void _caughtUp() {
    _failures = 0;
    _holdUntil = null;
    _backoff?.cancel();
    _toldOffline = false;
  }

  /// Resolves once every queued database call has finished. Handy in tests.
  Future<void> get idle => _queue;

  // ── Plumbing ──────────────────────────────────────────────────────────────

  /// Queues a database call. If it fails in a way that might work later (no
  /// signal, server busy, login expired) and [later] is given, that change
  /// goes into the outbox instead of being lost.
  void _run(
    Future<void> Function() job, {
    String? failMessage,
    Map<String, dynamic>? later,
  }) {
    final owner = _userId;
    _queue = _queue.then((_) async {
      if (_userId != owner) {
        if (later != null && owner != null) await _enqueue(later, owner);
        return;
      }
      try {
        await job();
        _toldOffline = false;
      } catch (e) {
        debugPrint('Sync failed: $e');
        final kind = classifySyncError(e);
        if (kind == SyncFailure.alreadyDone) return;
        if (later != null && kind != SyncFailure.permanent) {
          await _enqueue(later, owner);
          _backOff();
          _sayWaiting(kind);
        } else if (kind == SyncFailure.offline) {
          _sayWaiting(kind);
        } else if (failMessage != null) {
          _say(failMessage);
        }
      }
    });
  }

  void _sayWaiting(SyncFailure kind) {
    if (_toldOffline) return;
    _toldOffline = true;
    _say(
      kind == SyncFailure.offline
          ? "No signal. Your changes are saved on this phone and will sync "
                "when you're back online."
          : "Couldn't reach your account right now. Your changes are saved "
                "on this phone and will sync shortly.",
    );
  }

  void _say(String text) {
    try {
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));
    } catch (_) {
      debugPrint(text); // no app on screen (tests, background)
    }
  }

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
    final previous = _userId;
    _userId = id;
    _lastPost = null;
    _serverIds.clear();
    _placeIds.clear();
    _needsHydrate = false;
    if (account == null) {
      if (previous != null) {
        // The outbox is kept: changes made offline go out when this
        // account signs in again, instead of being thrown away.
        _store.forgetTrips(previous);
      }
      _apply(
        (s) => s.copyWith(
          // Contacts stay: SOS works signed out. They become phone-only
          // again, but remember which account row they came from, so a
          // contact deleted on another device meanwhile isn't brought back.
          contacts: [
            for (final c in s.contacts)
              isServerId(c.id) ? _phoneOnly(c, previous) : c,
          ],
          reports: const [],
          trips: const [],
          recents: const [],
          flaggedIds: const {},
          userName: '',
          catalog: s.catalog.withSavedPlaces(const []),
        ),
      );
      _run(_loadReports);
      return;
    }
    final cached = _store.trips(account.id);
    final switching = previous != null ||
        (_store.contactOwner != null && _store.contactOwner != id);
    _store.selectContacts(account.id);
    final kept = _store.contacts();
    _apply((s) => s.copyWith(
      contacts: kept ?? const [],
      reports: const [],
      flaggedIds: const {},
      trips: switching ? const [] : s.trips,
      recents: switching ? const [] : s.recents,
    ));
    // Show what we had last time straight away, signal or not.
    if (cached.isNotEmpty) _apply((s) => s.copyWith(trips: cached));
    _restorePendingReports();
    _run(
      () => _hydrate(account.id),
      failMessage: "Couldn't load your account.",
    );
  }

  EmergencyContact _phoneOnly(EmergencyContact c, String? owner) =>
      EmergencyContact(
        id: owner == null ? 'c-${c.id}' : phoneOnlyId(owner, c.id),
        name: c.name,
        phone: c.phone,
        preferred: c.preferred,
      );

  /// The phone-only id of a contact that was row [serverId] in [owner]'s
  /// account before signing out.
  @visibleForTesting
  static String phoneOnlyId(String owner, String serverId) =>
      'c-$owner~$serverId';

  /// The account row a phone-only contact came from, if it came from
  /// [userId]'s account. Null for contacts added on the phone, from another
  /// account, or saved by an older app version (which didn't record it).
  @visibleForTesting
  static String? formerServerId(String id, String userId) {
    final prefix = 'c-$userId~';
    if (!id.startsWith(prefix)) return null;
    final rest = id.substring(prefix.length);
    return isServerId(rest) ? rest : null;
  }

  static String _digits(String phone) => phone.replaceAll(RegExp(r'\D'), '');

  Future<void> _hydrate(String userId) async {
    try {
      await _hydrateOnce(userId);
    } catch (e) {
      if (classifySyncError(e) == SyncFailure.permanent) rethrow;
      // No signal or server trouble: keep the phone's copy, try again later.
      debugPrint('Account load waiting: $e');
      _needsHydrate = true;
      _backOff();
    }
  }

  Future<void> _hydrateOnce(String userId) async {
    final catalog = await _catalog();
    if (_userId != userId) return;
    final local = _ref.read(sessionProvider);

    // Changes made offline go first, so the fresh copy includes them.
    await _flush();

    // Anything added while signed out (or offline) is saved to the account
    // first, so signing in never loses an emergency contact. A contact the
    // account already has (same number) isn't added twice.
    //
    // Contacts that came from this account before signing out are matched
    // to their row instead: edits made while signed out are saved to it, and
    // if the row is gone, the contact was deleted on another device, so it
    // stays deleted rather than coming back as a "new" contact.
    if (_userId != userId) return;
    final rows = await _contacts.all();
    final byId = {for (final r in rows) r.id: r};
    final onServer = {for (final r in rows) _digits(r.phone)};
    final deletedElsewhere = <String>[];
    for (final c in local?.contacts ?? const <EmergencyContact>[]) {
      if (_userId != userId) return;
      if (isServerId(c.id)) continue;
      final former = formerServerId(c.id, userId);
      if (former != null) {
        final row = byId[former];
        if (row == null) {
          deletedElsewhere.add(c.name);
        } else if (row.name != c.name ||
            row.phone != c.phone ||
            row.preferred != c.preferred) {
          await _contacts.update(
            ContactRow(
              id: former,
              name: c.name,
              phone: c.phone,
              preferred: c.preferred,
            ),
          );
        }
        continue;
      }
      if (onServer.contains(_digits(c.phone))) continue;
      await _contacts.add(contactToRow(c));
      onServer.add(_digits(c.phone));
    }
    for (final t in local?.trips ?? const <SavedTrip>[]) {
      if (_userId != userId) return;
      if (isServerId(t.id)) continue;
      final row = tripToRow(t, catalog);
      if (row != null) await _trips.save(row);
    }

    final profile = await _profile.mine();
    final trips = await _trips.all();
    final contacts = await _contacts.all();
    final recents = await _recents.all(limit: 8);
    final places = await _places.all();
    if (_userId != userId) return; // signed out meanwhile
    final account = _ref.read(currentAccountProvider);

    _placeIds.clear();
    final saved = <Map<String, String>>[];
    for (final p in places) {
      final match = savedPlaceFromRow(p, catalog);
      if (match == null || _placeIds.containsKey(match['id'])) continue;
      _placeIds[match['id']!] = p.id!;
      saved.add(match);
    }

    final name = (profile?.name.isNotEmpty ?? false)
        ? profile!.name
        : account?.name ?? account?.email?.split('@').first ?? '';
    _apply(
      (s) => s.copyWith(
        userName: name,
        preferredOperator: profile?.preferredOperator,
        darkMode: profile?.darkMode,
        notify: profile == null ? null : notifyFromMap(profile.notifyPrefs),
        contacts: [for (final c in contacts) contactFromRow(c)],
        trips: [for (final t in trips) ?tripFromRow(t, catalog)],
        recents: recents,
        catalog: s.catalog.withSavedPlaces(saved),
      ),
    );
    await _loadReports();
    if (deletedElsewhere.isNotEmpty) {
      final who = deletedElsewhere.join(', ');
      _say(
        deletedElsewhere.length == 1
            ? '$who was removed from your SOS contacts on another device.'
            : '$who were removed from your SOS contacts on another device.',
      );
    }
  }

  // ── Community reports ─────────────────────────────────────────────────────

  Future<void> _loadReports() async {
    if (!_ref.mounted) return;
    final owner = _userId;
    final here = _ref.read(userLocationProvider).fix ?? _lastPost;
    if (here == null) return;
    final box = reportBounds(here);
    final rows = await _community.inView(
      southWest: box.southWest,
      northEast: box.northEast,
      within: const Duration(days: 30),
    );
    if (_userId != owner || !_ref.mounted) return;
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
    final user = _userId;
    if (user != null && next != null && !identical(before?.trips, next.trips)) {
      _store.saveTrips(user, next.trips);
    }
    if (_quiet || before == null || next == null || !_signedIn) return;

    _syncProfile(before, next);
    _syncContacts(before, next);
    _syncTrips(before, next);
    _syncRecents(before, next);
    _syncReports(before, next);
    _syncVotes(before, next);
    _syncPlaces(before, next);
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
    final owner = _userId;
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
      _run(
        () async {
          final id = _sid(c.id);
          if (isServerId(id)) await _contacts.remove(id);
        },
        failMessage: fail,
        later: {'op': 'contact.remove', 'id': _sid(c.id)},
      );
    }
    for (final c in changed) {
      _run(
        () async {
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
        },
        failMessage: fail,
        later: {'op': 'contact.update', ...contactToJson(c), 'id': _sid(c.id)},
      );
    }
    for (final c in d.added) {
      if (isServerId(c.id)) continue;
      _run(() async {
        final saved = await _contacts.add(contactToRow(c));
        if (owner != _userId) return;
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
      _run(
        () async {
          final id = _sid(t.id);
          if (isServerId(id)) await _trips.remove(id);
        },
        failMessage: fail,
        later: {'op': 'trip.remove', 'id': _sid(t.id)},
      );
    }
    for (final t in d.changed) {
      final old = before[t.id]!;
      _run(
        () async {
          final id = _sid(t.id);
          if (!isServerId(id)) return;
          if (old.name != t.name) await _trips.rename(id, t.name);
          if (old.offlinePrepared != t.offlinePrepared) {
            await _trips.setOfflinePrepared(id, t.offlinePrepared);
          }
        },
        failMessage: fail,
        later: {
          'op': 'trip.update',
          'id': _sid(t.id),
          'name': t.name,
          'offlinePrepared': t.offlinePrepared,
        },
      );
    }
    for (final t in d.added) {
      if (isServerId(t.id)) continue;
      _run(() async {
        final row = tripToRow(t, await _catalog());
        if (row == null) return;
        final saved = await _trips.save(row);
        _serverIds[t.id] = saved.id!;
        _apply(
          (s) => s.copyWith(
            trips: [
              for (final x in s.trips)
                x.id == t.id ? x.copyWith(id: saved.id!) : x,
            ],
          ),
        );
      }, failMessage: fail);
    }
  }

  void _syncRecents(Session a, Session b) {
    if (b.recents.isEmpty && a.recents.isNotEmpty) {
      _run(_recents.clear, later: {'op': 'recents.clear'});
    } else if (b.recents.length < a.recents.length &&
        a.recents.contains(b.recents.first)) {
      for (final removed in a.recents.where((q) => !b.recents.contains(q))) {
        _run(
          () => _recents.removeQuery(removed),
          later: {'op': 'recents.remove', 'query': removed},
        );
      }
    } else if (b.recents.isNotEmpty &&
        (a.recents.isEmpty || a.recents.first != b.recents.first)) {
      final query = b.recents.first;
      _run(() => _recents.record(query));
    }
  }

  LatLng? _lastPost;

  void _syncReports(Session a, Session b) {
    final owner = _userId;
    final known = {for (final r in a.reports) r.id};
    for (final r in b.reports) {
      if (known.contains(r.id) || isServerId(r.id)) continue;
      _lastPost = r.point;
      _queue = _queue.then((_) async {
        if (owner != _userId) {
          await _enqueue({'op': 'report', ...reportToJson(r)}, owner);
          return;
        }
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
          final kind = classifySyncError(e);
          if (kind == SyncFailure.offline || kind == SyncFailure.retryLater) {
            // Dead zone or server trouble: keep it on the map as "waiting"
            // and send it later.
            await _enqueue({'op': 'report', ...reportToJson(r)}, owner);
            _backOff();
            _say(
              kind == SyncFailure.offline
                  ? "No signal. Your report is saved and will post when "
                        "you're back online."
                  : "Couldn't post your report yet. It's saved and will "
                        "post shortly.",
            );
            return;
          }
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
        if (owner != _userId) return;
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

  void _syncVotes(Session a, Session b) {
    if (identical(a.reports,b.reports) && identical(a.flaggedIds,b.flaggedIds)) return;
    final old = {for (final r in a.reports) r.id:r.myVote};
    final changes = <String,String?>{
      for (final id in b.flaggedIds.difference(a.flaggedIds)) id:'outdated',
      for (final id in a.flaggedIds.difference(b.flaggedIds)) id:null,
      for (final r in b.reports)
        if (old.containsKey(r.id) && old[r.id] != r.myVote) r.id:r.myVote,
    };
    for(final entry in changes.entries){
      final id = entry.key;
      if (!isServerId(id)) continue;
      final vote = entry.value;
      _run(() async {
        try {
          if (vote == null) {
            await _community.clearVote(id);
          } else {
            await _community.vote(id, vote);
          }
        } catch (e) {
          if (classifySyncError(e) == SyncFailure.permanent) _run(_loadReports);
          rethrow;
        }
      },failMessage: "Couldn't save your vote.",later: {
        'op': vote == null ? 'unvote' : 'vote',
        'id': id,
        'vote': ?vote,
      });
    }
  }

  // ── Saved places (Home, Work, favourites) ─────────────────────────────────

  void _syncPlaces(Session a, Session b) {
    final d = diffById<Map<String, String>>(
      a.catalog.savedPlaces,
      b.catalog.savedPlaces,
      (p) => p['id']!,
      (x, y) => x['label'] == y['label'],
    );
    if (d.isEmpty) return;
    const fail = "Couldn't save that place to your account.";
    for (final p in [...d.removed, ...d.changed]) {
      _run(() async {
        final id = _placeIds.remove(p['id']);
        if (id != null) await _places.remove(id);
      }, failMessage: fail);
    }
    for (final p in [...d.added, ...d.changed]) {
      _run(() async {
        final row = savedPlaceToRow(p, await _catalog());
        if (row == null) return;
        final saved = await _places.add(row);
        _placeIds[p['id']!] = saved.id!;
      }, failMessage: fail);
    }
  }

  // ── Outbox: changes waiting for signal ────────────────────────────────────

  Future<void> _enqueue(Map<String, dynamic> op, String? user) async {
    if (user == null) return;
    await _store.saveOutbox([
      ..._store.outbox(),
      {...op, 'user': user, 'qid': _newQid(), 'at': _now()},
    ]);
  }

  int _qidCounter = 0;
  String _newQid() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_qidCounter++}';
  static String _now() => DateTime.now().toUtc().toIso8601String();

  /// Reports still waiting in the outbox show on the map as "waiting".
  void _restorePendingReports() {
    final waiting = [
      for (final op in _store.outbox())
        if (op['op'] == 'report' && op['user'] == _userId) reportFromJson(op),
    ];
    if (waiting.isEmpty) return;
    _lastPost = waiting.first.point;
    _apply((s) {
      final have = {for (final r in s.reports) r.id};
      return s.copyWith(
        reports: [
          for (final r in waiting)
            if (!have.contains(r.id)) r,
          ...s.reports,
        ],
      );
    });
  }

  /// A change that keeps failing with "try later" for this long, and this
  /// many times, is parked instead, so one stuck entry can't block the rest
  /// forever.
  static const _giveUpAfter = Duration(days: 3);
  static const _giveUpTries = 12;

  /// Sends this account's outbox, oldest first. Order matters (rename after
  /// add), so it stops at the first change that can't go through yet and
  /// leaves it and everything after it for the next try. A change the server
  /// clearly refuses is parked on the phone (see [LocalStore.failedOutbox])
  /// and the person is told. Other accounts' changes are left alone until
  /// that account signs in again.
  Future<void> _flush() async {
    final user = _userId;
    if (user == null) return;
    await _giveOldEntriesIds();
    var postedReport = false;
    while (_userId == user) {
      final op = _store.outbox().where((o) => o['user'] == user).firstOrNull;
      if (op == null) break;
      try {
        await _send(op);
      } catch (e) {
        final kind = classifySyncError(e);
        if (kind == SyncFailure.offline) rethrow;
        if (kind == SyncFailure.retryLater) {
          if (!_stuck(op)) {
            await _countTry(op);
            rethrow;
          }
          await _park(op, e);
          continue;
        }
        if (kind == SyncFailure.permanent) {
          await _park(op, e);
          continue;
        }
        // alreadyDone: the server has it. Fall through as sent.
      }
      await _removeFromOutbox(op);
      if (op['op'] == 'report') {
        postedReport = true;
        _dropWaitingReport(op['id']);
      }
    }
    _caughtUp();
    if (postedReport) await _loadReports();
  }

  bool _stuck(Map<String, dynamic> op) {
    final tries = (op['tries'] as int? ?? 0) + 1;
    final at = DateTime.tryParse(op['at'] as String? ?? '');
    return tries >= _giveUpTries &&
        at != null &&
        DateTime.now().toUtc().difference(at) > _giveUpAfter;
  }

  Future<void> _countTry(Map<String, dynamic> op) async {
    await _store.saveOutbox([
      for (final o in _store.outbox())
        if (o['qid'] == op['qid'])
          {...o, 'tries': (o['tries'] as int? ?? 0) + 1}
        else
          o,
    ]);
  }

  Future<void> _removeFromOutbox(Map<String, dynamic> op) => _store.saveOutbox([
    for (final o in _store.outbox())
      if (o['qid'] != op['qid']) o,
  ]);

  /// Outboxes written by older versions of the app have no ids.
  Future<void> _giveOldEntriesIds() async {
    final ops = _store.outbox();
    if (ops.every((o) => o['qid'] != null)) return;
    await _store.saveOutbox([
      for (final o in ops) o['qid'] == null ? {...o, 'qid': _newQid()} : o,
    ]);
  }

  void _dropWaitingReport(Object? localId) => _apply(
    (s) =>
        s.copyWith(reports: s.reports.where((x) => x.id != localId).toList()),
  );

  /// Takes a change out of the outbox for good, but keeps a copy on the
  /// phone with the reason, so it's never silently lost.
  Future<void> _park(Map<String, dynamic> op, Object error) async {
    debugPrint('Outbox entry ${op['op']} refused: $error');
    await _store.saveFailedOutbox([
      ..._store.failedOutbox(),
      {...op, 'error': '$error', 'failedAt': _now()},
    ]);
    await _removeFromOutbox(op);
    if (op['op'] == 'report') {
      _dropWaitingReport(op['id']);
      _say(
        "One of your reports couldn't be posted, so it was taken off "
        "the map.",
      );
    } else {
      _say(
        "One change couldn't be saved to your account, so it won't "
        "show up on your other devices.",
      );
    }
  }

  Future<void> _send(Map<String, dynamic> op) async {
    final id = op['id'] as String?;
    switch (op['op']) {
      case 'report':
        final r = reportFromJson(op);
        await _community.post(
          point: r.point,
          level: r.level,
          operator: r.operator,
          tech: r.tech,
          comment: r.comment,
        );
      case 'vote':
        await _community.vote(id!, op['vote'] as String);
      case 'unvote':
        await _community.clearVote(id!);
      case 'contact.remove':
        if (isServerId(id!)) await _contacts.remove(id);
      case 'contact.update':
        if (isServerId(id!)) {
          final c = contactFromJson(op);
          await _contacts.update(
            ContactRow(
              id: id,
              name: c.name,
              phone: c.phone,
              preferred: c.preferred,
            ),
          );
        }
      case 'trip.remove':
        if (isServerId(id!)) await _trips.remove(id);
      case 'trip.update':
        if (isServerId(id!)) {
          await _trips.rename(id, op['name'] as String);
          await _trips.setOfflinePrepared(id, op['offlinePrepared'] as bool);
        }
      case 'recents.remove':
        await _recents.removeQuery(op['query'] as String);
      case 'recents.clear':
        await _recents.clear();
    }
  }
}
