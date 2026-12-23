// Real roads on the map: turns routes from the route function into the
// JourneyRoute shape the map screens already draw, and puts searched places
// and planned routes into the session.
//
// Signal along a real route is asked from the SignalProvider, one question
// per stretch, so whichever signal approach the team picks shows up here
// without changes.

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../backend/places_and_routes.dart';
import '../../core/models.dart';
import '../../core/geo.dart' show splitByWeight;
import '../../core/region.dart';
import '../../core/session.dart';
import '../../signal/signal_provider.dart';
import '../../signal/history.dart';

const _distance = Distance();
const _levels = ['good', 'moderate', 'weak', 'none'];
const _rank = {'good': 3, 'moderate': 2, 'weak': 1, 'none': 0};

/// Road names from turn instructions, longest stretch first:
/// "Turn right onto NH765" → NH765.
List<String> mainRoads(List<RouteStep> steps, {int max = 3}) {
  final km = <String, double>{};
  final pattern = RegExp(
    r'\b(?:onto|on|along)\s+(.+?)\s*$',
    caseSensitive: false,
  );
  for (final s in steps) {
    final m = pattern.firstMatch(s.text);
    final name = m?.group(1)?.trim();
    if (name == null || name.isEmpty) continue;
    km[name] = (km[name] ?? 0) + s.distanceKm;
  }
  final names = km.keys.toList()..sort((a, b) => km[b]!.compareTo(km[a]!));
  return names.take(max).toList();
}

/// Splits [points] into about [count] stretches of similar length.
List<List<LatLng>> stretches(List<LatLng> points, {int count = 8}) {
  if (points.length < 2) return [points];
  final cum = <double>[0];
  for (var i = 1; i < points.length; i++) {
    cum.add(cum.last + _distance(points[i - 1], points[i]));
  }
  final total = cum.last;
  final n = math.max(1, math.min(count, points.length - 1));
  final out = <List<LatLng>>[];
  var start = 0;
  for (var k = 1; k <= n; k++) {
    final target = total * k / n;
    var end = start + 1;
    while (end < points.length - 1 && cum[end] < target) {
      end++;
    }
    if (k == n) end = points.length - 1;
    if (end > start) out.add(points.sublist(start, end + 1));
    start = end;
    if (start >= points.length - 1) break;
  }
  return out;
}

double _lengthKm(List<LatLng> line) {
  var m = 0.0;
  for (var i = 1; i < line.length; i++) {
    m += _distance(line[i - 1], line[i]);
  }
  return m / 1000;
}

/// One real route in the shape the map draws.
JourneyRoute journeyFromPlanned(
  PlannedRoute planned, {
  required String id,
  required SignalProvider? signal,
  List<String>? operators,
}) {
  final ops = operators ?? currentRegion().operatorIds;
  final preview =
      signal is MockSignalProvider && MockSignalProvider.previewRoutes;
  final parts = preview
      ? splitByWeight(planned.points, List.filled(16, 1.0))
      : stretches(planned.points, count: planned.distanceKm < 30 ? 4 : 8);
  final lengths = [for (final p in parts) _lengthKm(p)];
  final crowd=<Set<String>>[];
  final recorded = <Map<String,String>>[];
  final estimates = <Map<String,int>>[];
  final counts = {for (final op in [...ops,'all']) op:<String,int>{}};
  if (signal is HistoricalSignal) {
    final seen=<int>{};
    lengths.clear();
    for (final part in signal.portions(planned.points)) {
      final fresh=seen.add(part.grid);
      final levels=<String,String>{};
      final ml=<String,int>{};
      final udt=<String>{};
      for (final op in ops) {
        levels[op]=signal.lookup(part.grid,op,fresh?counts[op]:null,ml,part.point,udt);
        if (fresh && levels[op]!='unknown') {
          signal.lookup(part.grid,op,counts['all']);
        }
      }
      if (recorded.isNotEmpty && ops.every((op)=>crowd.last.contains(op)==udt.contains(op) && recorded.last[op]==levels[op] && estimates.last[op]==ml[op])) {
        lengths.last+=part.metres/1000;
      } else {
        crowd.add(udt);
        recorded.add(levels);
        estimates.add(ml);
        lengths.add(part.metres/1000);
      }
    }
    if (lengths.isEmpty) {
      lengths.add(0);
      recorded.add({for (final op in ops) op:'unknown'});
    }
  }
  final lineKm = lengths.fold<double>(0, (a, b) => a + b);
  final segments = <RouteSegment>[];
  var runKm = 0.0;
  final decimals = planned.distanceKm < 10 ? 1 : 0;
  // Round the cumulative time, so four short stretches on a two-minute
  // route still add up to two minutes.
  int elapsed(double km) => planned.distanceKm == 0
      ? 0
      : (km * planned.durationMin / planned.distanceKm).round();
  for (var i = 0; i < lengths.length; i++) {
    final share = lineKm == 0 ? 1 / lengths.length : lengths[i] / lineKm;
    final km = planned.distanceKm * share;
    final levels = recorded.isNotEmpty ? recorded[i] : <String, String>{
      for (final (index, op) in ops.indexed)
        op: preview
            ? signal.previewLevel(i, parts.length, index)
            : signal?.levelAt(parts[i][parts[i].length ~/ 2], op) ?? 'unknown',
    };
    final ml = estimates.isEmpty ? <String,int>{} : estimates[i];
    final udt=crowd.isEmpty?<String>{}:crowd[i];
    final measured = ops.where((op)=>!ml.containsKey(op) && !const {'unknown','claimed'}.contains(levels[op]));
    final candidates = measured.isEmpty ? ops : measured;
    var best = 'unknown';
    for (final op in candidates) {
      final level = levels[op]!;
      if ((_rank[level]??-1) > (_rank[best]??-1)) {
        best = level;
        if(udt.contains(op)){udt.add('all');}else{udt.remove('all');}
        if (ml.containsKey(op)) ml['all']=ml[op]!;
      }
    }
    levels['all'] = best=='unknown'&&levels.containsValue('claimed')?'claimed':best;
    segments.add(
      RouteSegment(
        label:
            'km ${runKm.toStringAsFixed(decimals)}–${(runKm + km).toStringAsFixed(decimals)}',
        km: km,
        min: elapsed(runKm + km) - elapsed(runKm),
        levels: levels,
        estimateAccuracy: ml,
        udt:udt,
      ),
    );
    runKm += km;
  }

  final stats = <String, Map<String, int>>{};
  for (final op in ['all', ...ops]) {
    final byLevel = {for (final l in _levels) l: 0.0};
    var estimated = 0.0;
    for (final s in segments) {
      if (s.estimateAccuracy.containsKey(op)) estimated+=s.km;
      final l = s.levelFor(op);
      byLevel[l] = (byLevel[l] ?? 0) + s.km;
    }
    final total = byLevel.values.fold<double>(0, (a, b) => a + b);
    stats[op] = {
      if (signal is HistoricalSignal) ...{
        ...counts[op]!,
        'measuredMetres': ((total-(byLevel['unknown']??0)-(byLevel['claimed']??0)-estimated)*1000).round(),
        'claimedMetres': ((byLevel['claimed']??0)*1000).round(),
        'udtMetres': (segments.where((s)=>s.udt.contains(op)).fold<double>(0,(km,s)=>km+s.km)*1000).round(),
        'estimatedMetres': (estimated*1000).round(),
        'unknown': total==0?100:((byLevel['unknown']??0)/total*100).round(),
      },
      for (final l in _levels)
        l: total == 0 ? 0 : (byLevel[l]! / total * 100).round(),
    };
  }
  final all = stats['all']!;
  final score = (all['good']! + all['moderate']! * 0.7 + all['weak']! * 0.3)
      .round();
  final roads = mainRoads(planned.steps);
  final noneKm = segments
      .where((s) => s.levelFor('all') == 'none')
      .fold<double>(0, (a, s) => a + s.km);

  return JourneyRoute(
    id: id,
    name: roads.isEmpty ? 'Route via local roads' : 'Via ${roads.first}',
    via: roads.skip(1).join(' · '),
    distanceKm: planned.distanceKm,
    durationMin: planned.durationMin,
    options: planned.options,
    provider: planned.provider,
    connectivityScore: score,
    recommended: false,
    outlook: signal is HistoricalSignal
        ? 'TRAI history and ML estimates · ${all['unknown']}% unknown'
        : noneKm < 1
        ? 'Some signal on at least one network the whole way.'
        : 'About ${noneKm.round()} km with no signal on any network.',
    maneuvers: [
      for (final step in planned.steps)
        if (step.text.trim().isNotEmpty)
          (text: step.text.trim(), km: step.distanceKm),
    ],
    points: planned.points,
    segments: segments,
    stats: stats,
  );
}

/// The best-connected route is marked recommended.
List<JourneyRoute> journeysFromPlanned(
  List<PlannedRoute> planned, {
  required SignalProvider? signal,
  List<String>? operators,
  String? searchId,
}) {
  // Every search gets its own ids. With plain 'live-0' a saved trip or an
  // offline map pointing at "route live-0" would quietly mean whichever
  // route was searched last.
  final stamp =
      searchId ?? DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final routes = [
    for (var i = 0; i < planned.length; i++)
      journeyFromPlanned(
        planned[i],
        id: 'live-$stamp-$i',
        signal: signal,
        operators: operators,
      ),
  ];
  if (routes.isEmpty || signal is HistoricalSignal) return routes;
  final best = routes.reduce(
    (a, b) => b.connectivityScore > a.connectivityScore ? b : a,
  );
  return [for (final r in routes) r.id == best.id ? _recommended(r) : r];
}

JourneyRoute _recommended(JourneyRoute r) => JourneyRoute(
  id: r.id,
  name: r.name,
  via: r.via,
  distanceKm: r.distanceKm,
  durationMin: r.durationMin,
  connectivityScore: r.connectivityScore,
  recommended: true,
  outlook: r.outlook,
  points: r.points,
  segments: r.segments,
  stats: r.stats,
  maneuvers: r.maneuvers,
  options: r.options,
  provider: r.provider,
);

/// A searched place in the app's Place shape. Ids are prefixed so they
/// never clash with the demo catalog.
Place placeFromHit(PlaceHit hit) => Place(
  id: 'osm:${hit.id}',
  name: hit.name,
  category: hit.category,
  point: hit.point,
  subtitle: hit.subtitle,
);

extension LiveCatalog on Catalog {
  /// This catalog with [place] added (once) and, if given, [routes] in place
  /// of the current routes.
  Catalog withLive({Place? place, List<JourneyRoute>? routes}) => Catalog(
    userName: userName,
    userHandle: userHandle,
    preferredOperator: preferredOperator,
    currentLocation: currentLocation,
    places: [...places.where((p) => place == null || p.id != place.id), ?place],
    towers: towers,
    blackspots: blackspots,
    routes: routes == null || routes.isEmpty ? this.routes : routes,
    reports: reports,
    alerts: alerts,
    instructions: instructions,
    savedPlaces: savedPlaces,
  );
}

/// Fetches real routes from the trip's start to [destination] and puts them
/// in the session, best-connected first. Throws when the route function
/// can't be reached, so the caller can say so; the session is then left as
/// it was.
Future<void> planLiveTrip(
  WidgetRef ref, {
  required Place destination,
  bool Function()? stillActive,
  bool asOrigin = false,
  Place? origin,
  TripOptions? options,
}) async {
  final api = ref.read(placesAndRoutesProvider);
  final session = ref.read(sessionProvider);
  if (api == null || session == null) return;
  final from = asOrigin ? destination : origin ?? session.origin;
  final to = asOrigin ? session.destination : destination;
  final settings = options ?? (asOrigin || to.id == session.destinationId
      ? session.route.options : TripOptions(mode: session.travelMode));
  final planned = await api
      .route(from.point, to.point, options: settings)
      .timeout(const Duration(seconds: 20));
  if (!ref.context.mounted) return;
  if (planned.isEmpty) throw const NoRouteFound();
  // Back can dismiss the requesting screen while the network is busy.
  if (!ref.context.mounted || stillActive?.call() == false) return;
  final provider=ref.read(signalProvider);
  if(provider is HistoricalSignal) {
    await provider.prepare(planned.map((r)=>r.points));
    if (!ref.context.mounted || stillActive?.call() == false) return;
  }
  final routes = journeysFromPlanned(planned, signal: provider);
  final op = session.operatorFilter;
  int weak(JourneyRoute r) => r.segments.where((s) =>
      const {'weak', 'none'}.contains(s.levelFor(op))).fold<int>(0, (sum, s) => sum + s.min);
  final choice = routes.reduce((a, b) {
    if (!settings.fastest && weak(a) != weak(b)) return weak(a) < weak(b) ? a : b;
    return a.durationMin <= b.durationMin ? a : b;
  });
  ref
      .read(sessionProvider.notifier)
      .update(
        (s) => s.copyWith(
          catalog: s.catalog.withLive(place: destination, routes: routes),
          originId: from.id,
          destinationId: asOrigin ? s.destinationId : destination.id,
          selectedRouteId: choice.id,
        ),
      );
}

extension TripCatalog on Catalog {
  /// This catalog ready to show [trip]: its own places added (once) and, if
  /// it carries its route, that route as the only one.
  Catalog withTrip(SavedTrip trip) {
    final add = [?trip.origin, ?trip.destination];
    final ids = {for (final p in add) p.id};
    return Catalog(
      userName: userName,
      userHandle: userHandle,
      preferredOperator: preferredOperator,
      currentLocation: currentLocation,
      places: [...places.where((p) => !ids.contains(p.id)), ...add],
      towers: towers,
      blackspots: blackspots,
      routes: trip.route == null ? routes : [trip.route!],
      reports: reports,
      alerts: alerts,
      instructions: instructions,
      savedPlaces: savedPlaces,
    );
  }
}

class NoRouteFound implements Exception {
  const NoRouteFound();
}
