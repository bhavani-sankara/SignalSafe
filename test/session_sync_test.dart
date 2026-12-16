// The sync layer, against fake repositories: no network, no Supabase.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/account.dart';
import 'package:signalsafe/backend/backend.dart';
import 'package:signalsafe/backend/mappers.dart';
import 'package:signalsafe/backend/sync.dart';
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/core/session.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestException, RealtimeChannel;

var _n = 0;
String _uuid() =>
    '00000000-0000-4000-8000-${(++_n).toString().padLeft(12, '0')}';

final log = <String>[];

/// Flip on to make every fake repository act like there's no signal.
var offline = false;

/// What the server answers for a given call, e.g. `{'contact.remove': 503}`.
/// Stays until removed, like a server that keeps failing.
final serverErrors = <String, Object>{};

void _net([String? call]) {
  if (offline) throw const SocketException('Network is unreachable');
  final e = serverErrors[call];
  if (e != null) throw e;
}

PostgrestException pg(String code) =>
    PostgrestException(message: 'server said $code', code: code);

class FakePlaces implements SavedPlacesRepository {
  final rows = <SavedPlaceRow>[];
  @override
  Future<List<SavedPlaceRow>> all() async => [...rows];
  @override
  Future<SavedPlaceRow> add(SavedPlaceRow p) async {
    log.add('place.add ${p.listType} ${p.name}');
    return SavedPlaceRow(
      id: _uuid(),
      listType: p.listType,
      name: p.name,
      point: p.point,
      customName: p.customName,
    );
  }

  @override
  Future<void> remove(String id) async => log.add('place.remove $id');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeContacts implements ContactsRepository {
  final rows = <ContactRow>[];
  @override
  Future<List<ContactRow>> all() async {
    _net();
    return [...rows];
  }

  @override
  Future<ContactRow> add(ContactRow c) async {
    _net();
    log.add('contact.add ${c.name}');
    final row = ContactRow(
      id: _uuid(),
      name: c.name,
      phone: c.phone,
      preferred: c.preferred,
    );
    rows.add(row);
    return row;
  }

  @override
  Future<void> update(ContactRow c) async {
    _net('contact.update');
    log.add('contact.update ${c.id} ${c.name}');
    final i = rows.indexWhere((r) => r.id == c.id);
    if (i >= 0) rows[i] = c;
  }

  @override
  Future<void> remove(String id) async {
    _net('contact.remove');
    log.add('contact.remove $id');
    rows.removeWhere((r) => r.id == id);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeTrips implements TripsRepository {
  final rows = <TripRow>[];
  @override
  Future<List<TripRow>> all({String? kind}) async => [...rows];
  @override
  Future<TripRow> save(TripRow t) async {
    log.add('trip.save ${t.name} ${t.routeSnapshot}');
    final row = TripRow(
      id: _uuid(),
      name: t.name,
      kind: t.kind,
      originName: t.originName,
      origin: t.origin,
      destinationName: t.destinationName,
      destination: t.destination,
      routeId: t.routeId,
      routeSnapshot: t.routeSnapshot,
      offlinePrepared: t.offlinePrepared,
    );
    rows.add(row);
    return row;
  }

  @override
  Future<void> rename(String id, String name) async =>
      log.add('trip.rename $id $name');
  @override
  Future<void> setOfflinePrepared(String id, bool p) async =>
      log.add('trip.offline $id $p');
  @override
  Future<void> remove(String id) async => log.add('trip.remove $id');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeRecents implements RecentSearchesRepository {
  @override
  Future<List<String>> all({int limit = 10}) async => ['Srisailam'];
  @override
  Future<void> record(String q) async => log.add('recent.record $q');
  @override
  Future<void> clear() async => log.add('recent.clear');
  @override
  Future<void> removeQuery(String q) async => log.add('recent.remove $q');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeProfile implements ProfileRepository {
  @override
  Future<ProfileRow?> mine() async => const ProfileRow(
    id: 'u1',
    name: 'Rehaan',
    handle: '',
    preferredOperator: 'airtel',
    darkMode: false,
    notifyPrefs: {},
  );
  @override
  Future<void> update({
    String? name,
    String? handle,
    String? preferredOperator,
    bool? darkMode,
    Map<String, bool>? notifyPrefs,
  }) async => log.add(
    'profile ${profileChanges(name: name, preferredOperator: preferredOperator, darkMode: darkMode)}',
  );
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeCommunity implements CommunityRepository {
  final rows = <ReportRow>[];
  @override
  Future<List<ReportRow>> inView({
    required LatLng southWest,
    required LatLng northEast,
    Duration within = const Duration(days: 7),
    int maxRows = 200,
  }) async => [...rows];
  @override
  Future<void> post({
    required LatLng point,
    required String level,
    required String operator,
    required String tech,
    String comment = '',
  }) async {
    _net('report.post');
    log.add('report.post $level');
    rows.add(
      ReportRow(
        id: _uuid(),
        point: point,
        level: level,
        operator: operator,
        tech: tech,
        comment: comment,
        createdAt: DateTime.now(),
        agreeCount: 0,
        disagreeCount: 0,
        agreement: 0.5,
        mine: true,
      ),
    );
  }

  @override
  Future<void> vote(String id, String vote) async {
    _net('vote');
    log.add('vote $id $vote');
  }

  @override
  Future<void> clearVote(String id) async => log.add('unvote $id');
  @override
  RealtimeChannel watch(void Function() onChange) =>
      throw UnsupportedError('no realtime in tests');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Catalog catalog;
  late StreamController<Account?> auth;
  late FakeContacts contacts;
  late FakeTrips trips;
  late FakeCommunity community;
  late FakePlaces places;
  late MemoryKeyValue phone;
  late ProviderContainer c;

  setUpAll(() {
    final raw = File('assets/mock/catalog.json').readAsStringSync();
    catalog = Catalog.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  });

  ProviderContainer makeContainer() => ProviderContainer(
    overrides: [
      backendEnabledProvider.overrideWithValue(true),
      catalogProvider.overrideWith((ref) async => catalog),
      accountProvider.overrideWith((ref) => auth.stream),
      contactsRepositoryProvider.overrideWithValue(contacts),
      tripsRepositoryProvider.overrideWithValue(trips),
      recentSearchesRepositoryProvider.overrideWithValue(FakeRecents()),
      profileRepositoryProvider.overrideWithValue(FakeProfile()),
      communityRepositoryProvider.overrideWithValue(community),
      savedPlacesRepositoryProvider.overrideWithValue(places),
      localStoreProvider.overrideWithValue(LocalStore(phone)),
    ],
  );

  setUp(() async {
    log.clear();
    offline = false;
    serverErrors.clear();
    places = FakePlaces();
    phone = MemoryKeyValue();
    auth = StreamController<Account?>();
    contacts = FakeContacts();
    trips = FakeTrips();
    community = FakeCommunity();
    c = makeContainer();
    c.listen(sessionProvider, (_, _) {});
    c.listen(currentAccountProvider, (_, _) {});
    await c.read(catalogProvider.future);
  });

  tearDown(() {
    c.dispose();
    auth.close();
  });

  Session session() => c.read(sessionProvider)!;
  void change(Session Function(Session) f) =>
      c.read(sessionProvider.notifier).update(f);

  Future<void> settle(SessionSync sync) async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
      await sync.idle;
    }
  }

  Future<SessionSync> signIn() async {
    final sync = c.read(sessionSyncProvider)!;
    auth.add(const Account(id: 'u1', email: 'r@example.com'));
    await settle(sync);
    return sync;
  }

  test('with a backend, signed-out starts with no demo people', () async {
    final s = session();
    expect(s.contacts, isEmpty);
    expect(s.trips, isEmpty);
    expect(s.userName, '');
  });

  test('signing in loads your profile, trips, contacts and searches', () async {
    contacts.rows.add(
      ContactRow(id: _uuid(), name: 'Meera', phone: '+91 98490 11223'),
    );
    trips.rows.add(
      tripToRow(
        SavedTrip(
          id: 'x',
          name: 'Weekend',
          routeId: 'nh765',
          originId: 'gachibowli',
          destinationId: 'srisailam',
          offlinePrepared: true,
          kind: 'saved',
        ),
        catalog,
      )!.copyWithId(_uuid()),
    );
    await signIn();

    final s = session();
    expect(s.userName, 'Rehaan');
    expect(s.preferredOperator, 'airtel');
    expect(s.contacts.single.name, 'Meera');
    expect(s.trips.single.destinationId, 'srisailam');
    expect(s.trips.single.offlinePrepared, isTrue);
    expect(s.recents, ['Srisailam']);
  });

  test('a new contact is saved, then edits use the real id', () async {
    final sync = await signIn();
    change(
      (s) => s.copyWith(
        contacts: [
          EmergencyContact(
            id: 'c1',
            name: 'Amma',
            phone: '112',
            preferred: true,
          ),
        ],
      ),
    );
    await settle(sync);
    final saved = session().contacts.single;
    expect(isServerId(saved.id), isTrue);
    expect(log, contains('contact.add Amma'));

    change((s) => s.copyWith(contacts: [saved.copyWith(name: 'Mom')]));
    change((s) => s.copyWith(contacts: const []));
    await settle(sync);
    expect(log, contains('contact.update ${saved.id} Mom'));
    expect(log, contains('contact.remove ${saved.id}'));
  });

  test('saving a trip stores the place ids so it maps back exactly', () async {
    final sync = await signIn();
    change(
      (s) => s.copyWith(
        trips: [
          SavedTrip(
            id: 't1',
            name: 'Gachibowli to Srisailam',
            routeId: 'nh765',
            originId: 'gachibowli',
            destinationId: 'srisailam',
            offlinePrepared: false,
            kind: 'saved',
          ),
        ],
      ),
    );
    await settle(sync);
    expect(
      log,
      contains(
        startsWith(
          'trip.save Gachibowli to Srisailam '
          '{originId: gachibowli, destinationId: srisailam, origin: {id: gachibowli',
        ),
      ),
    );
    final id = session().trips.single.id;
    expect(isServerId(id), isTrue);

    change(
      (s) => s.copyWith(
        trips: [
          s.trips.single.copyWith(name: 'Temple run', offlinePrepared: true),
        ],
      ),
    );
    await settle(sync);
    expect(
      log,
      containsAll(['trip.rename $id Temple run', 'trip.offline $id true']),
    );
  });

  test('settings and searches are sent, only what changed', () async {
    final sync = await signIn();
    log.clear();
    change((s) => s.copyWith(darkMode: true));
    change((s) => s.copyWith(recents: ['Mannanur', ...s.recents]));
    change((s) => s.copyWith(recents: const ['Srisailam']));
    change((s) => s.copyWith(recents: const []));
    await settle(sync);
    expect(log, [
      'profile {dark_mode: true}',
      'recent.record Mannanur',
      'recent.remove Mannanur',
      'recent.clear',
    ]);
  });

  test('posting a report and flagging one', () async {
    final sync = await signIn();
    change(
      (s) => s.copyWith(
        reports: [
          SignalReport(
            id: 'r1',
            point: s.here,
            level: 'weak',
            operator: 'jio',
            tech: '4G',
            comment: '',
            minutesAgo: 0,
          ),
          ...s.reports,
        ],
      ),
    );
    await settle(sync);
    expect(log, contains('report.post weak'));
    final posted = session().reports.single;
    expect(isServerId(posted.id), isTrue);

    change((s) => s.copyWith(reports:[posted.withVote('agree')]));
    await settle(sync);
    expect(log,contains('vote ${posted.id} agree'));
    change((s) => s.copyWith(reports:[posted.withVote('disagree')]));
    await settle(sync);
    expect(log,contains('vote ${posted.id} disagree'));
    change((s) => s.copyWith(reports:[posted]));
    await settle(sync);
    expect(log,contains('unvote ${posted.id}'));
    change((s) => s.copyWith(flaggedIds: {posted.id}));
    await settle(sync);
    expect(log, contains('vote ${posted.id} outdated'));
  });

  test('signing out clears your account data but keeps contacts', () async {
    final sync = await signIn();
    change(
      (s) => s.copyWith(
        contacts: [
          EmergencyContact(
            id: 'c1',
            name: 'Amma',
            phone: '112',
            preferred: true,
          ),
        ],
      ),
    );
    await settle(sync);
    auth.add(null);
    await settle(sync);
    expect(session().userName, '');
    expect(session().trips, isEmpty);
    // SOS still has someone to call, as a phone-only contact again.
    expect(session().contacts.single.name, 'Amma');
    expect(isServerId(session().contacts.single.id), isFalse);

    // Signing back in doesn't add Amma a second time.
    log.clear();
    auth.add(const Account(id: 'u1', email: 'r@example.com'));
    await settle(sync);
    expect(log.where((l) => l.startsWith('contact.add')), isEmpty);
    expect(session().contacts.single.name, 'Amma');
  });

  test('contacts are kept on the phone across restarts', () async {
    change(
      (s) => s.copyWith(
        contacts: [
          EmergencyContact(
            id: 'c1',
            name: 'Amma',
            phone: '112',
            preferred: true,
          ),
        ],
      ),
    );
    c.dispose();
    c = makeContainer();
    c.listen(sessionProvider, (_, _) {});
    await c.read(catalogProvider.future);
    expect(session().contacts.single.name, 'Amma');
  });

  test('a report made with no signal waits, then posts itself', () async {
    final sync = await signIn();
    offline = true;
    change(
      (s) => s.copyWith(
        reports: [
          SignalReport(
            id: 'r1',
            point: s.here,
            level: 'none',
            operator: 'jio',
            tech: '4G',
            comment: 'dead zone',
            minutesAgo: 0,
          ),
          ...s.reports,
        ],
      ),
    );
    await settle(sync);
    expect(log, isNot(contains('report.post none')));
    expect(session().reports.single.id, 'r1'); // still on the map, waiting
    expect(LocalStore(phone).outbox().single['op'], 'report');

    offline = false;
    sync.retryNow();
    await settle(sync);
    expect(log, contains('report.post none'));
    expect(LocalStore(phone).outbox(), isEmpty);
    expect(isServerId(session().reports.single.id), isTrue);
  });

  test('pending reports stay private when switching accounts offline', () async {
    final sync = await signIn();
    offline = true;
    change((s) => s.copyWith(reports: [
      SignalReport(id: 'waiting', point: s.here, level: 'weak',
          operator: 'jio', tech: '4G', comment: '', minutesAgo: 0),
    ]));
    await settle(sync);
    auth.add(null);
    await settle(sync);
    expect(session().reports, isEmpty);
    auth.add(const Account(id: 'u2'));
    await settle(sync);
    expect(session().reports, isEmpty);
    expect(LocalStore(phone).outbox().single['user'], 'u1');
    auth.add(const Account(id: 'u1'));
    await settle(sync);
    expect(session().reports.single.id, 'waiting');
  });

  test('a contact deleted offline is deleted on the server later', () async {
    contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
    final sync = await signIn();
    final id = session().contacts.single.id;
    offline = true;
    change((s) => s.copyWith(contacts: const []));
    await settle(sync);
    expect(LocalStore(phone).outbox().single['op'], 'contact.remove');

    offline = false;
    sync.retryNow();
    await settle(sync);
    expect(log, contains('contact.remove $id'));
    expect(LocalStore(phone).outbox(), isEmpty);
  });

  test('no signal at sign-in shows your saved trips from last time', () async {
    final trip = SavedTrip(
      id: '00000000-0000-4000-8000-00000000aaaa',
      name: 'Weekend',
      routeId: 'nh765',
      originId: 'gachibowli',
      destinationId: 'srisailam',
      offlinePrepared: true,
      kind: 'saved',
    );
    await LocalStore(phone).saveTrips('u1', [trip]);
    offline = true;
    final sync = await signIn();
    expect(session().trips.single.name, 'Weekend');

    offline = false;
    sync.retryNow();
    await settle(sync);
    expect(session().userName, 'Rehaan'); // loaded once signal came back
  });

  test('saved places come from your account', () async {
    final home = catalog.places.firstWhere((p) => p.id == 'gachibowli');
    places.rows.add(
      SavedPlaceRow(
        id: _uuid(),
        listType: 'home',
        name: 'Home',
        point: home.point,
      ),
    );
    // Before signing in: none of the demo person's places.
    expect(session().catalog.savedPlaces, isEmpty);
    final sync = await signIn();
    expect(session().catalog.savedPlaces, [
      {'id': 'gachibowli', 'label': 'Home · ${home.name}'},
    ]);

    final temple = catalog.places.firstWhere((p) => p.id == 'srisailam');
    change(
      (s) => s.copyWith(
        catalog: s.catalog.withSavedPlaces([
          ...s.catalog.savedPlaces,
          {'id': temple.id, 'label': temple.name},
        ]),
      ),
    );
    await settle(sync);
    expect(log, contains('place.add favourite ${temple.name}'));
  });

  test('contacts added while signed out are kept when you sign in', () async {
    final sync = c.read(sessionSyncProvider)!;
    auth.add(null);
    await settle(sync);
    change(
      (s) => s.copyWith(
        contacts: [
          EmergencyContact(
            id: 'c9',
            name: 'Ravi',
            phone: '100',
            preferred: true,
          ),
        ],
      ),
    );
    await signIn();
    expect(log, contains('contact.add Ravi'));
    expect(session().contacts.single.name, 'Ravi');
    expect(isServerId(session().contacts.single.id), isTrue);
  });

  Future<void> signOutWithAmma(SessionSync sync) async {
    change(
      (s) => s.copyWith(
        contacts: [
          EmergencyContact(
            id: 'c1',
            name: 'Amma',
            phone: '112',
            preferred: true,
          ),
        ],
      ),
    );
    await settle(sync);
    auth.add(null);
    await settle(sync);
    log.clear();
  }

  test('a contact deleted on another device stays deleted after '
      'signing back in', () async {
    final sync = await signIn();
    await signOutWithAmma(sync);
    // Meanwhile, on another phone, Amma is deleted from the account.
    contacts.rows.clear();

    auth.add(const Account(id: 'u1', email: 'r@example.com'));
    await settle(sync);
    expect(log.where((l) => l.startsWith('contact.add')), isEmpty);
    expect(contacts.rows, isEmpty);
    expect(session().contacts, isEmpty);
  });

  test('a contact edited while signed out updates its own row', () async {
    final sync = await signIn();
    await signOutWithAmma(sync);
    final rowId = contacts.rows.single.id!;
    change(
      (s) => s.copyWith(
        contacts: [s.contacts.single.copyWith(name: 'Mom', phone: '113')],
      ),
    );

    auth.add(const Account(id: 'u1', email: 'r@example.com'));
    await settle(sync);
    expect(log, contains('contact.update $rowId Mom'));
    expect(log.where((l) => l.startsWith('contact.add')), isEmpty);
    expect(session().contacts.single.id, rowId);
    expect(session().contacts.single.phone, '113');
  });

  test("another account's contacts never enter the new account", () async {
    final sync = await signIn();
    await signOutWithAmma(sync);
    contacts.rows.clear(); // the second account starts empty

    auth.add(const Account(id: 'u2', email: 'friend@example.com'));
    await settle(sync);
    expect(log, isNot(contains('contact.add Amma')));
    expect(session().contacts, isEmpty);
    expect(LocalStore(phone).contacts(), isEmpty);
  });

  test('phone-only ids remember which account row they came from', () {
    const row = '6f1c2b1e-8d4a-4c3e-9a57-1b2c3d4e5f60';
    final id = SessionSync.phoneOnlyId('u1', row);
    expect(isServerId(id), isFalse);
    expect(SessionSync.formerServerId(id, 'u1'), row);
    expect(SessionSync.formerServerId(id, 'u2'), isNull);
    // Saved by an older app version: no account recorded.
    expect(SessionSync.formerServerId('c-$row', 'u1'), isNull);
    expect(SessionSync.formerServerId('c1712345', 'u1'), isNull);
  });

  test('a server error keeps the change and sends it later', () async {
    contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
    final sync = await signIn();
    final id = session().contacts.single.id;
    serverErrors['contact.remove'] = pg('503'); // Supabase restarting
    change((s) => s.copyWith(contacts: const []));
    await settle(sync);
    expect(log, isNot(contains('contact.remove $id')));
    expect(LocalStore(phone).outbox().single['op'], 'contact.remove');

    sync.retryNow(); // still down: stays queued, counted
    await settle(sync);
    expect(LocalStore(phone).outbox().single['tries'], 1);

    serverErrors.clear();
    sync.retryNow();
    await settle(sync);
    expect(log, contains('contact.remove $id'));
    expect(LocalStore(phone).outbox(), isEmpty);
    expect(LocalStore(phone).failedOutbox(), isEmpty);
  });

  test('an expired login keeps the change too', () async {
    contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
    final sync = await signIn();
    serverErrors['contact.remove'] = pg('PGRST303'); // JWT expired
    change((s) => s.copyWith(contacts: const []));
    await settle(sync);
    expect(LocalStore(phone).outbox().single['op'], 'contact.remove');
  });

  test(
    'a change the server refuses is parked, and the rest still go',
    () async {
      contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
      contacts.rows.add(ContactRow(id: _uuid(), name: 'Meera', phone: '200'));
      final sync = await signIn();
      final ravi = session().contacts.firstWhere((c) => c.name == 'Ravi');
      final meera = session().contacts.firstWhere((c) => c.name == 'Meera');

      offline = true;
      change(
        (s) => s.copyWith(
          contacts: [
            for (final c in s.contacts)
              if (c.id == ravi.id) c.copyWith(name: 'Ravi Kumar'),
          ],
        ),
      );
      await settle(sync);
      expect(LocalStore(phone).outbox().map((o) => o['op']), [
        'contact.remove',
        'contact.update',
      ]);

      // Back online, but the server refuses the delete (not allowed).
      offline = false;
      serverErrors['contact.remove'] = pg('42501');
      sync.retryNow();
      await settle(sync);
      expect(
        log,
        contains('contact.update ${ravi.id} Ravi Kumar'),
      ); // not blocked
      expect(log, isNot(contains('contact.remove ${meera.id}')));
      expect(LocalStore(phone).outbox(), isEmpty);
      final parked = LocalStore(phone).failedOutbox().single;
      expect(parked['op'], 'contact.remove');
      expect(parked['error'], contains('42501'));
    },
  );

  test('"already exists" counts as sent', () async {
    final sync = await signIn();
    serverErrors['vote'] = pg('23505'); // flagged twice from two phones
    final id = _uuid();
    change((s) => s.copyWith(flaggedIds: {id}));
    await settle(sync);
    expect(LocalStore(phone).outbox(), isEmpty);
    expect(LocalStore(phone).failedOutbox(), isEmpty);
  });

  test('a report waits through a server outage, then posts', () async {
    final sync = await signIn();
    serverErrors['report.post'] = pg('502');
    change(
      (s) => s.copyWith(
        reports: [
          SignalReport(
            id: 'r1',
            point: s.here,
            level: 'none',
            operator: 'jio',
            tech: '4G',
            comment: '',
            minutesAgo: 0,
          ),
          ...s.reports,
        ],
      ),
    );
    await settle(sync);
    expect(session().reports.single.id, 'r1'); // still on the map
    expect(LocalStore(phone).outbox().single['op'], 'report');

    serverErrors.clear();
    sync.retryNow();
    await settle(sync);
    expect(log, contains('report.post none'));
    expect(isServerId(session().reports.single.id), isTrue);
  });

  test('signing out keeps offline changes for next sign-in', () async {
    contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
    final sync = await signIn();
    final id = session().contacts.single.id;
    offline = true;
    change((s) => s.copyWith(contacts: const []));
    await settle(sync);
    auth.add(null);
    await settle(sync);
    expect(LocalStore(phone).outbox().single['user'], 'u1');

    // Someone else signs in on this phone: u1's change isn't theirs to send,
    // and isn't thrown away either.
    offline = false;
    auth.add(const Account(id: 'u2', email: 'x@example.com'));
    await settle(sync);
    expect(log, isNot(contains('contact.remove $id')));
    expect(LocalStore(phone).outbox().single['user'], 'u1');

    auth.add(const Account(id: 'u1', email: 'r@example.com'));
    await settle(sync);
    expect(log, contains('contact.remove $id'));
    expect(LocalStore(phone).outbox(), isEmpty);
  });

  test('a change stuck for days behind server errors is parked', () async {
    contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
    final id = contacts.rows.single.id!;
    final old = DateTime.now().toUtc().subtract(const Duration(days: 4));
    await LocalStore(phone).saveOutbox([
      {
        'op': 'contact.remove',
        'id': id,
        'user': 'u1',
        'qid': 'q1',
        'at': old.toIso8601String(),
        'tries': 11,
      },
    ]);
    serverErrors['contact.remove'] = pg('500');
    await signIn();
    expect(LocalStore(phone).outbox(), isEmpty);
    expect(LocalStore(phone).failedOutbox().single['qid'], 'q1');
  });

  test('an outbox from an older app version still drains', () async {
    contacts.rows.add(ContactRow(id: _uuid(), name: 'Ravi', phone: '100'));
    final id = contacts.rows.single.id!;
    await LocalStore(phone).saveOutbox([
      {'op': 'contact.remove', 'id': id, 'user': 'u1'}, // no qid, no at
    ]);
    await signIn();
    expect(log, contains('contact.remove $id'));
    expect(LocalStore(phone).outbox(), isEmpty);
  });

  test('diffById spots adds, removals and edits', () {
    final d = diffById<(String, int)>(
      [('a', 1), ('b', 2)],
      [('b', 3), ('c', 4)],
      (x) => x.$1,
      (x, y) => x.$2 == y.$2,
    );
    expect(d.added, [('c', 4)]);
    expect(d.removed, [('a', 1)]);
    expect(d.changed, [('b', 3)]);
  });

  test('report bounds follow Bengaluru and clamp at map limits', () {
    final box = reportBounds(const LatLng(12.97, 77.59));
    expect(box.northEast.latitude, closeTo(13.47, .001));
    expect(box.southWest.longitude, closeTo(77.09, .001));
    final edge = reportBounds(const LatLng(89.9, -179.9));
    expect(edge.northEast.latitude, 90);
    expect(edge.southWest.longitude, -180);
  });
}

extension on TripRow {
  TripRow copyWithId(String id) => TripRow(
    id: id,
    name: name,
    kind: kind,
    originName: originName,
    origin: origin,
    destinationName: destinationName,
    destination: destination,
    routeId: routeId,
    routeSnapshot: routeSnapshot,
    offlinePrepared: offlinePrepared,
  );
}
