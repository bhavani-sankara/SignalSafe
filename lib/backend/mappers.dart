// Turns database rows into the app's own models and back.
//
// The screens only know the models in core/models.dart. These small,
// pure functions translate, so the screens never change when the database
// does. Everything here is easy to unit test: no network, no Flutter.

import 'package:latlong2/latlong.dart';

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
/// stores names and coordinates so trips survive catalog changes. The ids
/// ride along in route_snapshot so we can map them back exactly.
TripRow tripToRow(SavedTrip t, Catalog catalog) {
  final from = catalog.place(t.originId);
  final to = catalog.place(t.destinationId);
  return TripRow(
    id: isServerId(t.id) ? t.id : null,
    name: t.name,
    kind: t.kind,
    originName: from.name,
    origin: from.point,
    destinationName: to.name,
    destination: to.point,
    routeId: t.routeId,
    routeSnapshot: {'originId': t.originId, 'destinationId': t.destinationId},
    offlinePrepared: t.offlinePrepared,
  );
}

/// Null when the trip's places aren't in this version of the catalog.
SavedTrip? tripFromRow(TripRow row, Catalog catalog) {
  String? placeId(String key, String name, LatLng point) {
    final saved = row.routeSnapshot?[key];
    if (saved is String && catalog.places.any((p) => p.id == saved)) {
      return saved;
    }
    // Older rows without the snapshot: match by name, then by position.
    for (final p in catalog.places) {
      if (p.name == name) return p.id;
    }
    const near = Distance();
    for (final p in catalog.places) {
      if (near(p.point, point) < 200) return p.id;
    }
    return null;
  }

  final origin = placeId('originId', row.originName, row.origin);
  final destination = placeId(
    'destinationId',
    row.destinationName,
    row.destination,
  );
  if (origin == null || destination == null) return null;
  return SavedTrip(
    id: row.id!,
    name: row.name,
    routeId: row.routeId ?? catalog.routes.first.id,
    originId: origin,
    destinationId: destination,
    offlinePrepared: row.offlinePrepared,
    kind: row.kind,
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
  agreement: row.agreement,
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
