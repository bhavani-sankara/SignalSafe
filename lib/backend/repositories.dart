// One small class per kind of data. Screens never talk to Supabase directly:
// they ask a repository, so the database can change without touching UI.
//
// Every class takes the SupabaseClient in its constructor, which keeps them
// easy to swap or fake in tests.

import 'dart:async';

import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'rows.dart';

/// Sign in, sign up, sign out, delete account.
class AuthRepository {
  AuthRepository(this._db);
  final SupabaseClient _db;

  User? get currentUser => _db.auth.currentUser;
  bool get signedIn => currentUser != null;

  /// Fires on sign-in, sign-out and token refresh.
  Stream<AuthState> get changes => _db.auth.onAuthStateChange;

  /// Creates the account. Returns true if you're signed in straight away,
  /// false if Supabase first wants you to confirm your email.
  Future<bool> signUpWithEmail({
    required String email,
    required String password,
    String? name,
    String? redirectTo,
  }) async {
    final res = await _db.auth.signUp(
      email: email.trim(),
      password: password,
      emailRedirectTo: redirectTo,
      data: {
        if (name != null && name.trim().isNotEmpty) 'full_name': name.trim(),
      },
    );
    return res.session != null;
  }

  /// Sends the "confirm your email" link again.
  Future<void> resendConfirmation({
    required String email,
    String? redirectTo,
  }) => _db.auth.resend(
    type: OtpType.signup,
    email: email.trim(),
    emailRedirectTo: redirectTo,
  );

  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) => _db.auth.signInWithPassword(email: email.trim(), password: password);

  /// Emails a link to set a new password.
  Future<void> resetPassword(String email, {String? redirectTo}) =>
      _db.auth.resetPasswordForEmail(email.trim(), redirectTo: redirectTo);

  /// Opens Google's sign-in page; the app comes back through [redirectTo]
  /// (a deep link like `signalsafe://login-callback`).
  Future<bool> signInWithGoogle({String? redirectTo}) =>
      _db.auth.signInWithOAuth(OAuthProvider.google, redirectTo: redirectTo);

  Future<void> signOut() => _db.auth.signOut();

  /// Remembers on the account (not the phone) that the welcome tour was
  /// seen, so it shows once per person even across devices.
  Future<void> markOnboarded() =>
      _db.auth.updateUser(UserAttributes(data: {'onboarded': true}));

  /// Removes the login and every personal row. Community reports stay,
  /// without an author.
  Future<void> deleteAccount() async {
    await _db.rpc<void>('delete_my_account');
    await _db.auth.signOut();
  }
}

class ProfileRepository {
  ProfileRepository(this._db);
  final SupabaseClient _db;

  Future<ProfileRow?> mine() async {
    final row = await _db.from('profiles').select().maybeSingle();
    return row == null ? null : ProfileRow.fromRow(row);
  }

  /// Pass only what changed, e.g. `update(preferredOperator: 'airtel')`.
  Future<void> update({
    String? name,
    String? handle,
    String? preferredOperator,
    bool? darkMode,
    Map<String, bool>? notifyPrefs,
  }) async {
    final changes = profileChanges(
      name: name,
      handle: handle,
      preferredOperator: preferredOperator,
      darkMode: darkMode,
      notifyPrefs: notifyPrefs,
    );
    if (changes.isEmpty) return;
    final id = _db.auth.currentUser?.id;
    if (id == null) return;
    await _db.from('profiles').update(changes).eq('id', id);
  }
}

class SavedPlacesRepository {
  SavedPlacesRepository(this._db);
  final SupabaseClient _db;

  Future<List<SavedPlaceRow>> all() async {
    final rows = await _db.from('saved_places').select().order('created_at');
    return rows.map(SavedPlaceRow.fromRow).toList();
  }

  Future<SavedPlaceRow> add(SavedPlaceRow place) async {
    final row = await _db
        .from('saved_places')
        .insert(place.toInsert())
        .select()
        .single();
    return SavedPlaceRow.fromRow(row);
  }

  Future<void> rename(String id, String? customName) =>
      _db.from('saved_places').update({'custom_name': customName}).eq('id', id);

  Future<void> remove(String id) =>
      _db.from('saved_places').delete().eq('id', id);
}

class TripsRepository {
  TripsRepository(this._db);
  final SupabaseClient _db;

  Future<List<TripRow>> all({String? kind}) async {
    var query = _db.from('trips').select();
    if (kind != null) query = query.eq('kind', kind);
    final rows = await query.order('created_at', ascending: false);
    return rows.map(TripRow.fromRow).toList();
  }

  Future<TripRow> save(TripRow trip) async {
    final row = await _db
        .from('trips')
        .insert(trip.toInsert())
        .select()
        .single();
    return TripRow.fromRow(row);
  }

  Future<void> rename(String id, String name) =>
      _db.from('trips').update({'name': name}).eq('id', id);

  Future<void> setOfflinePrepared(String id, bool prepared) =>
      _db.from('trips').update({'offline_prepared': prepared}).eq('id', id);

  Future<void> remove(String id) => _db.from('trips').delete().eq('id', id);
}

class RecentSearchesRepository {
  RecentSearchesRepository(this._db);
  final SupabaseClient _db;

  /// Newest first; the database keeps at most 20.
  Future<List<String>> all({int limit = 10}) async {
    final rows = await _db
        .from('recent_searches')
        .select('query')
        .order('searched_at', ascending: false)
        .limit(limit);
    return [for (final r in rows) r['query'] as String];
  }

  /// Adds the search, or moves it to the top if it's already there.
  Future<void> record(String query) async {
    if (query.trim().isEmpty) return;
    await _db.rpc<void>('record_search', params: {'search_query': query});
  }

  Future<void> removeQuery(String query) async {
    final id = _db.auth.currentUser?.id;
    if (id == null) return;
    await _db
        .from('recent_searches')
        .delete()
        .eq('user_id', id)
        .eq('query', query);
  }

  Future<void> clear() async {
    final id = _db.auth.currentUser?.id;
    if (id == null) return;
    await _db.from('recent_searches').delete().eq('user_id', id);
  }
}

class ContactsRepository {
  ContactsRepository(this._db);
  final SupabaseClient _db;

  Future<List<ContactRow>> all() async {
    final rows = await _db
        .from('emergency_contacts')
        .select()
        .order('preferred', ascending: false)
        .order('created_at');
    return rows.map(ContactRow.fromRow).toList();
  }

  Future<ContactRow> add(ContactRow contact) async {
    if (contact.preferred) await _clearPreferred();
    final row = await _db
        .from('emergency_contacts')
        .insert(contact.toInsert())
        .select()
        .single();
    return ContactRow.fromRow(row);
  }

  Future<void> update(ContactRow contact) async {
    if (contact.preferred) await _clearPreferred(except: contact.id);
    await _db
        .from('emergency_contacts')
        .update(contact.toInsert())
        .eq('id', contact.id!);
  }

  Future<void> remove(String id) =>
      _db.from('emergency_contacts').delete().eq('id', id);

  // Only one preferred contact is allowed, so unset the old one first.
  Future<void> _clearPreferred({String? except}) async {
    var query = _db
        .from('emergency_contacts')
        .update({'preferred': false})
        .eq('preferred', true);
    if (except != null) query = query.neq('id', except);
    await query;
  }
}

class CommunityRepository {
  CommunityRepository(this._db);
  final SupabaseClient _db;

  /// Reports inside a map box, newest first.
  Future<List<ReportRow>> inView({
    required LatLng southWest,
    required LatLng northEast,
    Duration within = const Duration(days: 7),
    int maxRows = 200,
  }) async {
    final rows = await _db.rpc<List<dynamic>>(
      'reports_in_view',
      params: {
        'min_lng': southWest.longitude,
        'min_lat': southWest.latitude,
        'max_lng': northEast.longitude,
        'max_lat': northEast.latitude,
        'since': DateTime.now().toUtc().subtract(within).toIso8601String(),
        'max_rows': maxRows,
      },
    );
    return rows
        .map((r) => ReportRow.fromRow((r as Map).cast<String, dynamic>()))
        .toList();
  }

  /// Posts a report as the signed-in user. Throws if the hourly limit
  /// (10 reports) is reached.
  Future<void> post({
    required LatLng point,
    required String level,
    required String operator,
    required String tech,
    String comment = '',
  }) => _db
      .from('reports')
      .insert(
        newReport(
          point: point,
          level: level,
          operator: operator,
          tech: tech,
          comment: comment,
        ),
      );

  /// 'agree', 'disagree' or 'outdated'. Voting again changes your vote.
  Future<void> vote(String reportId, String vote) =>
      _db.from('report_votes').upsert({
        'report_id': reportId,
        'vote': vote,
      }, onConflict: 'report_id,user_id');

  Future<void> clearVote(String reportId) =>
      _db.from('report_votes').delete().eq('report_id', reportId);

  Future<void> remove(String reportId) =>
      _db.from('reports').delete().eq('id', reportId);

  /// Calls [onChange] whenever any report is posted, re-counted or removed,
  /// so the Community tab can refresh live. Cancel the returned channel
  /// with `unsubscribe()` when the screen goes away.
  RealtimeChannel watch(void Function() onChange) => _db
      .channel('public:reports')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'reports',
        callback: (_) => onChange(),
      )
      .subscribe();
}

class HelpPointsRepository {
  HelpPointsRepository(this._db);
  final SupabaseClient _db;

  /// Closest first. [kinds] like `['hospital', 'police', 'fuel']`.
  Future<List<HelpPointRow>> nearest(
    LatLng here, {
    List<String>? kinds,
    double maxKm = 25,
    int maxRows = 10,
  }) async {
    final rows = await _db.rpc<List<dynamic>>(
      'nearest_pois',
      params: {
        'lat': here.latitude,
        'lng': here.longitude,
        'kinds': ?kinds,
        'max_km': maxKm,
        'max_rows': maxRows,
      },
    );
    return _parse(rows);
  }

  /// Help points within [corridorKm] of the road, in driving order.
  Future<List<HelpPointRow>> alongRoute(
    List<LatLng> line, {
    List<String>? kinds,
    double corridorKm = 5,
    int maxRows = 50,
  }) async {
    final rows = await _db.rpc<List<dynamic>>(
      'pois_along_route',
      params: {
        'route': routeToGeoJson(line),
        'kinds': ?kinds,
        'corridor_km': corridorKm,
        'max_rows': maxRows,
      },
    );
    return _parse(rows);
  }

  List<HelpPointRow> _parse(List<dynamic> rows) => rows
      .map((r) => HelpPointRow.fromRow((r as Map).cast<String, dynamic>()))
      .toList();
}

class LiveShareRepository {
  LiveShareRepository(this._db);
  final SupabaseClient _db;

  /// Starts sharing and returns the token for the link.
  Future<String> start({
    required String destinationName,
    String? tripId,
    Duration lasts = const Duration(hours: 8),
  }) async {
    final row = await _db
        .from('live_shares')
        .insert({
          'destination_name': destinationName,
          'trip_id': ?tripId,
          'expires_at': DateTime.now().toUtc().add(lasts).toIso8601String(),
        })
        .select('token')
        .single();
    return row['token'] as String;
  }

  Future<void> updateLocation(String token, LatLng here) => _db
      .from('live_shares')
      .update({
        'last_location': toWkt(here),
        'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      })
      .eq('token', token);

  /// Ends sharing now (the link stops working immediately).
  Future<void> stop(String token) => _db
      .from('live_shares')
      .update({'expires_at': DateTime.now().toUtc().toIso8601String()})
      .eq('token', token);

  /// What someone who opened the link sees. Null if expired or unknown.
  Future<LiveShareView?> view(String token) async {
    final rows = await _db.rpc<List<dynamic>>(
      'get_live_share',
      params: {'share_token': token},
    );
    if (rows.isEmpty) return null;
    return LiveShareView.fromRow((rows.first as Map).cast<String, dynamic>());
  }
}
