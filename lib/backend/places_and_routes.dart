// Place search and real road routes, through our own server functions
// (supabase/functions/search and supabase/functions/route).
//
// Why not call Geoapify / OpenRouteService straight from the phone? The
// routing key would have to ship inside the app, where anyone can pull it
// out. Going through our functions keeps keys on the server, and lets us
// swap in self-hosted versions later without an app update.
//
// Routes come back as plain lines. Colouring them by signal is the signal
// provider's job (lib/signal/signal_provider.dart), not this file's.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/models.dart' show TripOptions, Place, RoadMode;
import 'backend.dart';
import 'lookup_cache.dart';

/// One search suggestion.
class PlaceHit {
  const PlaceHit({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    required this.point,
    this.source,
  });

  factory PlaceHit.fromJson(Map<String, dynamic> j, {String? source}) =>
      PlaceHit(
        id: j['id'] as String,
        name: j['name'] as String,
        subtitle: j['subtitle'] as String? ?? '',
        category: j['category'] as String? ?? 'place',
        point: LatLng(
          (j['lat'] as num).toDouble(),
          (j['lng'] as num).toDouble(),
        ),
        source: source,
      );

  final String id;
  final String name;
  final String subtitle;
  final String category;
  final LatLng point;

  /// Which search service found it ('Geoapify', 'openrouteservice'). The
  /// search screen credits it, as their free plans require.
  final String? source;
}

/// One turn-by-turn instruction.
class RouteStep {
  const RouteStep(this.text, this.distanceKm);
  final String text;
  final double distanceKm;
}

/// Passenger instructions are time-sensitive and cannot be used to drive.
typedef TransitPreview = ({
  bool estimated,
  int durationMin,
  List<({String text, bool ride})> steps,
});

class ModeUnavailable implements Exception {
  const ModeUnavailable(this.mode);
  final RoadMode mode;
}

/// A real road route from A to B.
class PlannedRoute {
  const PlannedRoute({
    required this.distanceKm,
    required this.durationMin,
    required this.points,
    required this.steps,
    this.provider,
    this.options = const TripOptions(),
  });

  final TripOptions options;
  final String? provider;
  factory PlannedRoute.fromJson(
    Map<String, dynamic> j, {
    String? provider,
    TripOptions options = const TripOptions(),
  }) => PlannedRoute(
    provider: provider,
    options: options,
    distanceKm: (j['distanceKm'] as num).toDouble(),
    durationMin: (j['durationMin'] as num).toInt(),
    points: [
      for (final p in j['points'] as List)
        LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()),
    ],
    steps: [
      for (final s in j['steps'] as List? ?? const [])
        RouteStep(s['text'] as String, (s['distanceKm'] as num).toDouble()),
    ],
  );

  final double distanceKm;
  final int durationMin;
  final List<LatLng> points;
  final List<RouteStep> steps;
}

/// A hospital, police station, fuel pump… and how far it is by road.
class HelpNearby {
  const HelpNearby({
    required this.id,
    required this.kind,
    required this.name,
    required this.subtitle,
    required this.point,
    required this.straightKm,
    this.roadKm,
    this.driveMin,
  });

  factory HelpNearby.fromJson(Map<String, dynamic> j) => HelpNearby(
    id: j['id'] as String,
    kind: j['kind'] as String,
    name: j['name'] as String,
    subtitle: j['subtitle'] as String? ?? '',
    point: LatLng((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble()),
    straightKm: (j['distance_m'] as num).toDouble() / 1000,
    roadKm: (j['roadKm'] as num?)?.toDouble(),
    driveMin: (j['driveMin'] as num?)?.toInt(),
  );

  final String id;
  final String kind;
  final String name;
  final String subtitle;
  final LatLng point;
  final double straightKm;

  /// Null when routing was unavailable or the road can't reach it.
  final double? roadKm;
  final int? driveMin;
}

/// "Srisailam · 182 km", worked out on the phone so it costs no extra call.
String distanceLabel(LatLng from, LatLng to) {
  final m = const Distance()(from, to);
  if (m < 1000) return '${(m / 10).round() * 10} m';
  if (m < 10000) return '${(m / 1000).toStringAsFixed(1)} km';
  return '${(m / 1000).round()} km';
}

/// Why a call to our server functions failed, so screens can say what's
/// actually wrong instead of always blaming the person's internet.
enum CallFailure {
  /// The request never reached the server: no connection, DNS failure.
  offline,

  /// No answer in time: a weak connection or a slow server.
  slow,

  /// The server answered with an error: our side or a provider is down.
  server,
}

CallFailure callFailure(Object error) {
  if (error is TimeoutException) return CallFailure.slow;
  if (error is FunctionsFetchException) return CallFailure.offline;
  if (error is FunctionException) return CallFailure.server;
  // Anything else thrown on the way (a socket error from another client in
  // tests or future code) most likely means no connection.
  return CallFailure.offline;
}

/// Talks to the two functions. Throws when they can't be reached, so the
/// caller can fall back to what it has (the demo catalog, a cached route).
///
/// With caches given, answers are remembered (see lookup_cache.dart):
///   • Searches for [searchMaxAge]: places rarely move. Keyed by the text
///     (lower-cased, spaces tidied) and a ~5 km square around you, so
///     "station" in Hyderabad and in Delhi stay apart.
///   • Routes for [routeMaxAge]. openrouteservice has no live traffic, so the
///     same trip gives the same answer; the limit only catches road changes.
///     Keyed by start and end rounded to ~100 m, road mode and options.
/// The same question asked twice while the first is still on its way shares
/// that one call.
class PlacesAndRoutes {
  PlacesAndRoutes(this._call, {this.searches, this.routes});

  /// The function call, swappable in tests.
  final Future<dynamic> Function(String name, Map<String, dynamic> body) _call;

  final LookupCache? searches;
  final LookupCache? routes;

  static const searchMaxAge = Duration(days: 3);
  static const routeMaxAge = Duration(days: 1);

  final _inFlight = <String, Future<dynamic>>{};

  factory PlacesAndRoutes.supabase(
    SupabaseClient db, {
    LookupCache? searches,
    LookupCache? routes,
  }) => PlacesAndRoutes(
    (name, body) async {
      final res = await db.functions.invoke(name, body: body);
      return res.data;
    },
    searches: searches,
    routes: routes,
  );

  /// Asks [name] once per [key] at a time, through [cache] if there is one.
  Future<dynamic> _ask(
    String name,
    Map<String, dynamic> body, {
    required String key,
    required LookupCache? cache,
    required Duration maxAge,
    required bool Function(dynamic data) worthKeeping,
  }) async {
    final hit = await cache?.get(key, maxAge);
    if (hit != null) return hit;
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final call = _call(name, body);
    _inFlight[key] = call;
    try {
      final data = await call;
      if (cache != null && data is Map && worthKeeping(data)) {
        cache.put(key, data);
      }
      return data;
    } finally {
      _inFlight.remove(key);
    }
  }

  static String _searchKey(String q, LatLng? near, int limit, String? lang) {
    final text = q.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    // 0.05° is about 5 km.
    String r(double v) => (v * 20).round().toString();
    final area = near == null
        ? 'anywhere'
        : '${r(near.latitude)},${r(near.longitude)}';
    return '$text|$area|$limit|${lang ?? ''}';
  }

  static String _routeKey(LatLng from, LatLng to, RoadMode mode, bool alts) {
    // 0.001° is about 100 m: GPS wobble at the start still finds the route.
    String r(LatLng p) =>
        '${p.latitude.toStringAsFixed(3)},${p.longitude.toStringAsFixed(3)}';
    return '${r(from)}>${r(to)}|${mode.name}|${alts ? 'alt' : 'one'}';
  }

  /// Suggestions already in memory for exactly this search, or null. Lets
  /// the search screen show them on the keystroke itself, with no wait.
  List<PlaceHit>? searchedBefore(
    String query, {
    LatLng? near,
    int limit = 8,
    String? lang,
  }) {
    final q = query.trim();
    if (q.length < 2) return null;
    final data = searches?.peek(_searchKey(q, near, limit, lang), searchMaxAge);
    return data == null ? null : _places(data);
  }

  /// Suggestions for [query], nearest to [near] first. Works in any
  /// country. Call it ~300 ms after the last keystroke, not on every letter.
  Future<List<PlaceHit>> search(
    String query, {
    LatLng? near,
    int limit = 8,
    String? lang,
  }) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    final data = await _ask(
      'search',
      {
        'q': q,
        'limit': limit,
        'lat': ?near?.latitude,
        'lng': ?near?.longitude,
        'lang': ?lang,
      },
      key: _searchKey(q, near, limit, lang),
      cache: searches,
      maxAge: searchMaxAge,
      worthKeeping: (d) => d['places'] is List,
    );
    return _places(data);
  }

  static List<PlaceHit> _places(dynamic data) {
    final list = (data as Map)['places'] as List? ?? const [];
    final source = data['source'] as String?;
    return [
      for (final p in list)
        PlaceHit.fromJson(Map<String, dynamic>.from(p as Map), source: source),
    ];
  }

  Future<TransitPreview?> transit(LatLng from, LatLng to) async {
    final data = await _call('route', {
      'from': {'lat': from.latitude, 'lng': from.longitude},
      'to': {'lat': to.latitude, 'lng': to.longitude},
      'mode': 'transit',
      'alternatives': false,
    });
    if (data['mode'] != 'transit' || data['itinerary'] == null) return null;
    final itinerary = data['itinerary'] as Map;
    final steps = [
      for (final s in itinerary['steps'] as List)
        (text: s['text'] as String, ride: s['ride'] == true),
    ];
    if (!steps.any((s) => s.ride && s.text.trim().isNotEmpty)) return null;
    return (
      durationMin: itinerary['durationMin'] as int,
      estimated: itinerary['estimated'] == true,
      steps: steps,
    );
  }

  /// Up to three road routes from [from] to [to], best first.
  Future<List<PlannedRoute>> route(
    LatLng from,
    LatLng to, {
    bool alternatives = true,
    bool fresh = false,
    TripOptions options = const TripOptions(),
  }) async {
    final mode = options.mode;
    // Older functions silently interpret unknown modes as driving.
    bool confirmedMode(Map data) =>
        data['mode'] == mode.name ||
        (mode == RoadMode.car && data['mode'] == null);
    final stops = options.stops;
    final avoid = options.avoid.toList()..sort();
    final custom = stops.isNotEmpty || avoid.isNotEmpty;
    if (stops.isNotEmpty || !mode.supportsAlternatives) {
      alternatives = false;
    }
    final suffix = custom
        ? '|v1|${avoid.join(",")}|${stops.map((p) => "${p.point.latitude},${p.point.longitude}").join(";")}'
        : '';
    final data = await _ask(
      'route',
      {
        'from': {'lat': from.latitude, 'lng': from.longitude},
        'to': {'lat': to.latitude, 'lng': to.longitude},
        'mode': mode.name,
        'alternatives': alternatives,
        if (avoid.isNotEmpty) 'avoid': avoid,
        if (stops.isNotEmpty)
          'stops': [
            for (final p in stops)
              {'lat': p.point.latitude, 'lng': p.point.longitude},
          ],
      },
      // Rerouting uses an exact GPS origin instead of the rounded cache.
      key: fresh
          ? 'fresh|${from.latitude},${from.longitude}|${to.latitude},${to.longitude}|${mode.name}|$alternatives$suffix'
          : _routeKey(from, to, mode, alternatives) + suffix,
      cache: fresh ? null : routes,
      maxAge: routeMaxAge,
      // "No route" isn't kept: it may be a hiccup worth asking again.
      worthKeeping: (d) =>
          confirmedMode(d) &&
          (!custom || d['routeOptionsVersion'] == 1) &&
          d['routes'] is List &&
          (d['routes'] as List).isNotEmpty,
    );
    if (!confirmedMode(data as Map)) throw ModeUnavailable(mode);
    final list = data['routes'] as List? ?? const [];
    final snapped = data['snapped'] as List? ?? const [];
    if (custom &&
        (data['routeOptionsVersion'] != 1 || snapped.length != stops.length)) {
      throw StateError('Routing service did not confirm the trip options');
    }
    final confirmed = options.withStops([
      for (final (i, p) in stops.indexed)
        Place(
          id: p.id,
          name: p.name,
          category: p.category,
          subtitle: p.subtitle,
          point: LatLng(
            (snapped[i]['lat'] as num).toDouble(),
            (snapped[i]['lng'] as num).toDouble(),
          ),
        ),
    ]);
    return [
      for (final r in list)
        PlannedRoute.fromJson(
          Map<String, dynamic>.from(r as Map),
          options: confirmed,
          provider: data['provider'] as String?,
        ),
    ];
  }
}

extension NearestHelp on PlacesAndRoutes {
  /// The quickest help points to reach by road from [here], fastest first.
  /// Falls back to straight-line order when routing is unavailable.
  Future<List<HelpNearby>> nearestHelp(
    LatLng here, {
    List<String>? kinds,
    int max = 5,
  }) async {
    final data = await _call('nearest-help', {
      'lat': here.latitude,
      'lng': here.longitude,
      'kinds': ?kinds,
      'max': max,
    });
    final list = (data as Map)['help'] as List? ?? const [];
    return [
      for (final h in list) HelpNearby.fromJson(h as Map<String, dynamic>),
    ];
  }
}

/// Recent searches (about 100, a few hundred KB at most).
final searchCacheProvider = Provider<LookupCache>(
  (ref) => LookupCache(file: SupportCacheFile('searches.v1.json')),
);

/// Recent routes (each is up to three lines of 400 points, ~30 KB).
final routeCacheProvider = Provider<LookupCache>(
  (ref) =>
      LookupCache(file: SupportCacheFile('routes.v1.json'), maxEntries: 20),
);

/// Null in demo mode: screens keep using the catalog then.
final placesAndRoutesProvider = Provider<PlacesAndRoutes?>((ref) {
  final db = ref.watch(supabaseProvider);
  return db == null
      ? null
      : PlacesAndRoutes.supabase(
          db,
          searches: ref.watch(searchCacheProvider),
          routes: ref.watch(routeCacheProvider),
        );
});
