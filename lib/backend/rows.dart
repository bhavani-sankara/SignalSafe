// Plain Dart shapes for the backend's tables, with the conversions both ways.
//
// The database returns geography columns as binary, so every table also has
// plain `lat`/`lng` columns we read, and we write locations as WKT text
// (`SRID=4326;POINT(lng lat)`), which Postgres turns into geography.

import 'package:latlong2/latlong.dart';

/// Location → the text Postgres accepts for a geography point.
/// Note the order: longitude first, like x before y.
String toWkt(LatLng p) => 'SRID=4326;POINT(${p.longitude} ${p.latitude})';

LatLng _point(Map<String, dynamic> row, [String prefix = '']) => LatLng(
  (row['${prefix}lat'] as num).toDouble(),
  (row['${prefix}lng'] as num).toDouble(),
);

DateTime _time(Object? v) => DateTime.parse(v as String).toLocal();

class ProfileRow {
  const ProfileRow({
    required this.id,
    required this.name,
    required this.handle,
    required this.preferredOperator,
    required this.darkMode,
    required this.notifyPrefs,
  });

  factory ProfileRow.fromRow(Map<String, dynamic> row) => ProfileRow(
    id: row['id'] as String,
    name: row['name'] as String? ?? '',
    handle: row['handle'] as String? ?? '',
    preferredOperator: row['preferred_operator'] as String? ?? 'jio',
    darkMode: row['dark_mode'] as bool? ?? false,
    notifyPrefs: Map<String, bool>.from(
      (row['notify_prefs'] as Map?)?.cast<String, bool>() ?? const {},
    ),
  );

  final String id;
  final String name;
  final String handle;
  final String preferredOperator;
  final bool darkMode;
  final Map<String, bool> notifyPrefs;
}

/// Only the fields you pass are sent, so a partial update never wipes others.
Map<String, dynamic> profileChanges({
  String? name,
  String? handle,
  String? preferredOperator,
  bool? darkMode,
  Map<String, bool>? notifyPrefs,
}) => {
  'name': ?name,
  'handle': ?handle,
  'preferred_operator': ?preferredOperator,
  'dark_mode': ?darkMode,
  'notify_prefs': ?notifyPrefs,
};

class SavedPlaceRow {
  const SavedPlaceRow({
    this.id,
    required this.listType,
    required this.name,
    required this.point,
    this.customName,
  });

  factory SavedPlaceRow.fromRow(Map<String, dynamic> row) => SavedPlaceRow(
    id: row['id'] as String,
    listType: row['list_type'] as String,
    name: row['name'] as String,
    customName: row['custom_name'] as String?,
    point: _point(row),
  );

  final String? id;

  /// 'home', 'work' or 'favourite'.
  final String listType;
  final String name;
  final String? customName;
  final LatLng point;

  /// What the chip shows: your own label if you gave one.
  String get label => customName ?? name;

  Map<String, dynamic> toInsert() => {
    'list_type': listType,
    'name': name,
    'custom_name': ?customName,
    'location': toWkt(point),
  };
}

class TripRow {
  const TripRow({
    this.id,
    required this.name,
    required this.kind,
    required this.originName,
    required this.origin,
    required this.destinationName,
    required this.destination,
    this.routeId,
    this.routeSnapshot,
    this.offlinePrepared = false,
    this.createdAt,
  });

  factory TripRow.fromRow(Map<String, dynamic> row) => TripRow(
    id: row['id'] as String,
    name: row['name'] as String,
    kind: row['kind'] as String,
    originName: row['origin_name'] as String,
    origin: _point(row, 'origin_'),
    destinationName: row['destination_name'] as String,
    destination: _point(row, 'destination_'),
    routeId: row['route_id'] as String?,
    routeSnapshot: (row['route_snapshot'] as Map?)?.cast<String, dynamic>(),
    offlinePrepared: row['offline_prepared'] as bool? ?? false,
    createdAt: row['created_at'] == null ? null : _time(row['created_at']),
  );

  final String? id;
  final String name;

  /// 'saved' or 'recent'.
  final String kind;
  final String originName;
  final LatLng origin;
  final String destinationName;
  final LatLng destination;
  final String? routeId;
  final Map<String, dynamic>? routeSnapshot;
  final bool offlinePrepared;
  final DateTime? createdAt;

  Map<String, dynamic> toInsert() => {
    'name': name,
    'kind': kind,
    'origin_name': originName,
    'origin': toWkt(origin),
    'destination_name': destinationName,
    'destination': toWkt(destination),
    'route_id': ?routeId,
    'route_snapshot': ?routeSnapshot,
    'offline_prepared': offlinePrepared,
  };
}

class ContactRow {
  const ContactRow({
    this.id,
    required this.name,
    required this.phone,
    this.preferred = false,
  });

  factory ContactRow.fromRow(Map<String, dynamic> row) => ContactRow(
    id: row['id'] as String,
    name: row['name'] as String,
    phone: row['phone'] as String,
    preferred: row['preferred'] as bool? ?? false,
  );

  final String? id;
  final String name;
  final String phone;
  final bool preferred;

  Map<String, dynamic> toInsert() => {
    'name': name,
    'phone': phone,
    'preferred': preferred,
  };
}

class ReportRow {
  const ReportRow({
    required this.id,
    required this.point,
    required this.level,
    required this.operator,
    required this.tech,
    required this.comment,
    required this.createdAt,
    required this.agreeCount,
    required this.disagreeCount,
    required this.agreement,
    this.myVote,
    this.mine = false,
  });

  /// From `reports_in_view`.
  factory ReportRow.fromRow(Map<String, dynamic> row) => ReportRow(
    id: row['id'] as String,
    point: _point(row),
    level: row['level'] as String,
    operator: row['operator'] as String,
    tech: row['tech'] as String,
    comment: row['comment'] as String? ?? '',
    createdAt: _time(row['created_at']),
    agreeCount: row['agree_count'] as int? ?? 0,
    disagreeCount: row['disagree_count'] as int? ?? 0,
    agreement: (row['agreement'] as num?)?.toDouble() ?? 0.5,
    myVote: row['my_vote'] as String?,
    mine: row['mine'] as bool? ?? false,
  );

  final String id;
  final LatLng point;
  final String level;
  final String operator;
  final String tech;
  final String comment;
  final DateTime createdAt;
  final int agreeCount;
  final int disagreeCount;
  final double agreement;

  /// 'agree', 'disagree', 'outdated' or null if you haven't voted.
  final String? myVote;
  final bool mine;

  int minutesAgo([DateTime? now]) =>
      (now ?? DateTime.now()).difference(createdAt).inMinutes.clamp(0, 1 << 30);
}

/// What the app may send when posting a report (the database fills the rest).
Map<String, dynamic> newReport({
  required LatLng point,
  required String level,
  required String operator,
  required String tech,
  String comment = '',
}) => {
  'location': toWkt(point),
  'level': level,
  'operator': operator,
  'tech': tech,
  'comment': comment.trim(),
};

class HelpPointRow {
  const HelpPointRow({
    required this.id,
    required this.kind,
    required this.name,
    required this.subtitle,
    required this.point,
    this.distanceM,
    this.alongFraction,
    this.details = const {},
  });

  /// From `nearest_pois` / `pois_along_route`.
  factory HelpPointRow.fromRow(Map<String, dynamic> row) => HelpPointRow(
    id: row['id'] as String,
    kind: row['kind'] as String,
    name: row['name'] as String,
    subtitle: row['subtitle'] as String? ?? '',
    point: _point(row),
    distanceM: (row['distance_m'] as num?)?.toDouble(),
    alongFraction: (row['along_fraction'] as num?)?.toDouble(),
    details: (row['details'] as Map?)?.cast<String, dynamic>() ?? const {},
  );

  final String id;
  final String kind;
  final String name;
  final String subtitle;
  final LatLng point;
  final double? distanceM;
  final double? alongFraction;
  final Map<String, dynamic> details;
}

/// A route line as the backend wants it: GeoJSON order, [lng, lat].
List<List<double>> routeToGeoJson(List<LatLng> line) => [
  for (final p in line) [p.longitude, p.latitude],
];

class LiveShareView {
  const LiveShareView({
    required this.firstName,
    required this.destinationName,
    required this.expiresAt,
    this.point,
    this.lastSeenAt,
  });

  /// From `get_live_share`.
  factory LiveShareView.fromRow(Map<String, dynamic> row) => LiveShareView(
    firstName: row['first_name'] as String,
    destinationName: row['destination_name'] as String? ?? '',
    point: row['lat'] == null ? null : _point(row),
    lastSeenAt: row['last_seen_at'] == null ? null : _time(row['last_seen_at']),
    expiresAt: _time(row['expires_at']),
  );

  final String firstName;
  final String destinationName;
  final LatLng? point;
  final DateTime? lastSeenAt;
  final DateTime expiresAt;
}
