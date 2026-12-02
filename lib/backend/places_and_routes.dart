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

import 'backend.dart';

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

/// A real road route from A to B.
class PlannedRoute {
  const PlannedRoute({
    required this.distanceKm,
    required this.durationMin,
    required this.points,
    required this.steps,
  });

  factory PlannedRoute.fromJson(Map<String, dynamic> j) => PlannedRoute(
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
class PlacesAndRoutes {
  PlacesAndRoutes(this._call);

  /// The function call, swappable in tests.
  final Future<dynamic> Function(String name, Map<String, dynamic> body) _call;

  factory PlacesAndRoutes.supabase(SupabaseClient db) =>
      PlacesAndRoutes((name, body) async {
        final res = await db.functions.invoke(name, body: body);
        return res.data;
      });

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
    final data = await _call('search', {
      'q': q,
      'limit': limit,
      'lat': ?near?.latitude,
      'lng': ?near?.longitude,
      'lang': ?lang,
    });
    final list = (data as Map)['places'] as List? ?? const [];
    final source = data['source'] as String?;
    return [
      for (final p in list)
        PlaceHit.fromJson(p as Map<String, dynamic>, source: source),
    ];
  }

  /// Up to three road routes from [from] to [to], best first.
  Future<List<PlannedRoute>> route(
    LatLng from,
    LatLng to, {
    bool bike = false,
    bool alternatives = true,
  }) async {
    final data = await _call('route', {
      'from': {'lat': from.latitude, 'lng': from.longitude},
      'to': {'lat': to.latitude, 'lng': to.longitude},
      'mode': bike ? 'bike' : 'car',
      'alternatives': alternatives,
    });
    final list = (data as Map)['routes'] as List? ?? const [];
    return [
      for (final r in list) PlannedRoute.fromJson(r as Map<String, dynamic>),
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

/// Null in demo mode: screens keep using the catalog then.
final placesAndRoutesProvider = Provider<PlacesAndRoutes?>((ref) {
  final db = ref.watch(supabaseProvider);
  return db == null ? null : PlacesAndRoutes.supabase(db);
});
