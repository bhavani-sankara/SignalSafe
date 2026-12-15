// Turns database rows into the app's own models and back.
//
// The screens only know the models in core/models.dart. These small,
// pure functions translate, so the screens never change when the database
// does. Everything here is easy to unit test: no network, no Flutter.

import 'package:latlong2/latlong.dart';

import '../core/local_store.dart' show routeSnapshotOrNull, tripPlaceFromJson;
import '../core/models.dart';
import 'rows.dart';

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

/// True for ids the database made. Anything else (like 'c1712345') was made
/// on the phone and hasn't been saved to the account yet.
bool isServerId(String id) => _uuid.hasMatch(id);

// ── Contacts ────────────────────────────────────────────────────────────────

EmergencyContact contactFromRow(ContactRow row) => EmergencyContact(
  id: row.id!,
  name: row.name,
  phone: row.phone,
  preferred: row.preferred,
);

ContactRow contactToRow(EmergencyContact c) => ContactRow(
  id: isServerId(c.id) ? c.id : null,
  name: c.name,
  phone: c.phone,
  preferred: c.preferred,
);

// ── Trips ───────────────────────────────────────────────────────────────────

/// The app's trips point at places by id ('gachibowli'), but the database
/// stores names and coordinates so trips survive catalog changes. The ids,
/// the trip's own copies of both places and its route ride along in
/// route_snapshot, so a trip shows the route that was saved, not whatever
/// was searched last. The route's line is stored as GeoJSON-style
/// `[[lng, lat], …]` under `line`, which the push alerts read too.
///
/// Null for a trip from an older version whose places are gone (it pointed
/// at a search result and kept no copy): there's nothing true to save.
TripRow? tripToRow(SavedTrip t, Catalog catalog) {
  final from = t.originIn(catalog);
  final to = t.destinationIn(catalog);
  if (from == null || to == null) return null;
  final route = t.routeIn(catalog);
  return TripRow(
    id: isServerId(t.id) ? t.id : null,
    name: t.name,
    kind: t.kind,
    originName: from.name,
    origin: from.point,
    destinationName: to.name,
    destination: to.point,
    routeId: t.routeId,
    routeSnapshot: {
      'originId': t.originId,
      'destinationId': t.destinationId,
      'origin': from.toJson(),
      'destination': to.toJson(),
      if (route != null) ...{
        'route': route.toJson()..remove('points'),
        'line': [
          for (final p in route.points) [p.longitude, p.latitude],
        ],
      },
    },
    offlinePrepared: t.offlinePrepared,
  );
}

/// The trip in [row]. Its places come from the snapshot when it has them,
/// else from the catalog, else from the row's own names and coordinates.
SavedTrip? tripFromRow(TripRow row, Catalog catalog) {
  final snap = row.routeSnapshot ?? const <String, dynamic>{};

  Place resolve(String key, String name, LatLng point, String side) {
    final own = tripPlaceFromJson(snap[key.replaceAll('Id', '')]);
    if (own != null) return own;
    final saved = snap[key];
    if (saved is String) {
      final p = catalog.placeOrNull(saved);
      if (p != null) return p;
    }
    // Older rows without the snapshot: match by name, then by position.
    for (final p in catalog.places) {
      if (p.name == name) return p;
    }
    const near = Distance();
    for (final p in catalog.places) {
      if (near(p.point, point) < 200) return p;
    }
    return Place(
      id: saved is String ? saved : 'trip:${row.id}:$side',
      name: name,
      category: 'place',
      point: point,
      subtitle: '',
    );
  }

  final origin = resolve('originId', row.originName, row.origin, 'from');
  final destination = resolve(
    'destinationId',
    row.destinationName,
    row.destination,
    'to',
  );

  JourneyRoute? route;
  final r = snap['route'];
  final line = snap['line'];
  if (r is Map && line is List) {
    route = routeSnapshotOrNull({
      ...r.cast<String, dynamic>(),
      'points': [
        for (final p in line)
          if (p is List && p.length >= 2) [p[1], p[0]],
      ],
    });
  }

  return SavedTrip(
    id: row.id!,
    name: row.name,
    routeId: route?.id ?? row.routeId ?? catalog.routes.first.id,
    originId: origin.id,
    destinationId: destination.id,
    offlinePrepared: row.offlinePrepared,
    kind: row.kind,
    origin: origin,
    destination: destination,
    route: route,
  );
}

// ── Community reports ───────────────────────────────────────────────────────

SignalReport reportFromRow(ReportRow row, [DateTime? now]) => SignalReport(
  id: row.id,
  point: row.point,
  level: row.level,
  operator: row.operator,
  tech: row.tech,
  comment: row.comment,
  minutesAgo: row.minutesAgo(now),
  agreeCount: row.agreeCount,
  disagreeCount: row.disagreeCount,
  mine: row.mine,
  myVote: row.myVote,
);

/// A box around everything the app knows about (places and routes), with a
/// little margin, so one query fetches every report the map could show.
({LatLng southWest, LatLng northEast}) catalogBounds(
  Catalog catalog, {
  double padDegrees = 0.5,
}) {
  final points = [
    catalog.currentLocation,
    for (final p in catalog.places) p.point,
    for (final r in catalog.routes) ...r.points,
  ];
  var minLat = points.first.latitude, maxLat = minLat;
  var minLng = points.first.longitude, maxLng = minLng;
  for (final p in points) {
    if (p.latitude < minLat) minLat = p.latitude;
    if (p.latitude > maxLat) maxLat = p.latitude;
    if (p.longitude < minLng) minLng = p.longitude;
    if (p.longitude > maxLng) maxLng = p.longitude;
  }
  return (
    southWest: LatLng(minLat - padDegrees, minLng - padDegrees),
    northEast: LatLng(maxLat + padDegrees, maxLng + padDegrees),
  );
}

// ── Help points ─────────────────────────────────────────────────────────────

Place placeFromHelpPoint(HelpPointRow row) => Place(
  id: row.id,
  name: row.name,
  category: row.kind,
  point: row.point,
  subtitle: row.subtitle,
);

// ── Profile ─────────────────────────────────────────────────────────────────

Map<String, bool> notifyToMap(NotifyPrefs n) => {
  'blackspots': n.blackspots,
  'lossRestore': n.lossRestore,
  'recovery': n.recovery,
  'safety': n.safety,
};

NotifyPrefs notifyFromMap(Map<String, bool> m) => NotifyPrefs(
  blackspots: m['blackspots'] ?? true,
  lossRestore: m['lossRestore'] ?? true,
  recovery: m['recovery'] ?? true,
  safety: m['safety'] ?? true,
);

// ── Reports waiting in the outbox ───────────────────────────────────────────

Map<String, dynamic> reportToJson(SignalReport r) => {
  'id': r.id,
  'lat': r.point.latitude,
  'lng': r.point.longitude,
  'level': r.level,
  'operator': r.operator,
  'tech': r.tech,
  'comment': r.comment,
};

SignalReport reportFromJson(Map<String, dynamic> j) => SignalReport(
  id: j['id'] as String,
  point: LatLng((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble()),
  level: j['level'] as String,
  operator: j['operator'] as String,
  tech: j['tech'] as String,
  comment: j['comment'] as String? ?? '',
  minutesAgo: 0,
  mine: true,
);

// ── Saved places ────────────────────────────────────────────────────────────
//
// The screens show saved places as chips ({'id', 'label'}) that point at a
// place by id. A place you found by searching isn't in the bundled catalog,
// so the chip also carries its own name and coordinates ('name', 'lat',
// 'lng') and the catalog adds it back (Catalog.withSavedPlaces).

const _distance = Distance();

/// The chip for [row]: the catalog place at the same spot if there is one
/// (within 150 m), else the saved place itself.
Map<String, String>? savedPlaceFromRow(SavedPlaceRow row, Catalog catalog) {
  Place? best;
  var bestM = 150.0;
  for (final p in catalog.places) {
    final m = _distance(p.point, row.point);
    if (m <= bestM) {
      bestM = m;
      best = p;
    }
  }
  final name = best?.name ?? row.name;
  final label = switch (row.listType) {
    'home' => 'Home · ${row.customName ?? name}',
    'work' => 'Work · ${row.customName ?? name}',
    _ => row.customName ?? name,
  };
  if (best != null) return {'id': best.id, 'label': label};
  return {
    'id': 'saved:${row.id ?? '${row.point.latitude},${row.point.longitude}'}',
    'label': label,
    'name': row.name,
    'lat': '${row.point.latitude}',
    'lng': '${row.point.longitude}',
  };
}

/// The other way: a chip from the screens → a row to save. "Home · …" and
/// "Work · …" become Home and Work; anything else is a favourite.
SavedPlaceRow? savedPlaceToRow(Map<String, String> chip, Catalog catalog) {
  final place =
      catalog.places.where((p) => p.id == chip['id']).firstOrNull ??
      savedChipPlace(chip);
  if (place == null) return null;
  final label = chip['label'] ?? place.name;
  final type = label.startsWith('Home')
      ? 'home'
      : label.startsWith('Work')
      ? 'work'
      : 'favourite';
  final shown = type == 'favourite'
      ? label
      : (label.contains(' · ') ? label.split(' · ').last : place.name);
  return SavedPlaceRow(
    listType: type,
    name: place.name,
    point: place.point,
    customName: shown == place.name ? null : shown,
  );
}
