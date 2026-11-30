// A trip's offline pack: help points, landmarks and recent reports along the
// route, fetched once while there's signal (offline_pack in the database).
//
// With the pack on the phone, a dead zone still gets:
//   • "nearest help" along the road, in driving order;
//   • a "near X" line for the SOS message (describeOffline);
//   • what other drivers reported on this road lately.
//
// The pack is plain JSON ([raw]), so it can be stored as-is on the phone.
// Saving it per trip arrives with the phone storage (local_store.dart).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import 'backend.dart';
import 'landmarks.dart';

class PackHelp {
  const PackHelp({
    required this.id,
    required this.kind,
    required this.name,
    required this.subtitle,
    required this.point,
    required this.along,
  });

  final String id;
  final String kind;
  final String name;
  final String subtitle;
  final LatLng point;

  /// 0 = start of the route, 1 = the end.
  final double along;
}

class OfflinePack {
  OfflinePack(this.raw);

  /// Exactly what the database sent. Store this.
  final Map<String, dynamic> raw;

  DateTime get madeAt => DateTime.parse(raw['made_at'] as String);

  late final List<PackHelp> help = [
    for (final h in raw['help'] as List? ?? const [])
      PackHelp(
        id: h['id'] as String,
        kind: h['kind'] as String,
        name: h['name'] as String,
        subtitle: h['subtitle'] as String? ?? '',
        point: LatLng(
          (h['lat'] as num).toDouble(),
          (h['lng'] as num).toDouble(),
        ),
        along: (h['along'] as num).toDouble(),
      ),
  ];

  /// Rows come compact: [name, kind, notable, lat, lng].
  late final List<Landmark> landmarks = [
    for (final m in raw['landmarks'] as List? ?? const [])
      Landmark(
        name: m[0] as String,
        kind: m[1] as String,
        notable: (m[2] as num).toInt(),
        point: LatLng((m[3] as num).toDouble(), (m[4] as num).toDouble()),
      ),
  ];

  /// "400 m NE of Sri Bhramaramba temple", with no signal.
  String? describe(LatLng spot) => describeOffline(spot, landmarks);

  /// Help points ahead of you (past [along] on the route), nearest first.
  List<PackHelp> helpAhead(double along, {Set<String>? kinds}) => [
    for (final h in help)
      if (h.along >= along && (kinds == null || kinds.contains(h.kind))) h,
  ];
}

class OfflinePacks {
  OfflinePacks(this._rpc);

  final Future<dynamic> Function(String fn, Map<String, dynamic> params) _rpc;

  /// Downloads the pack for a route line. Call it while there's signal,
  /// e.g. when a trip is saved or "Prepare offline" is tapped.
  Future<OfflinePack> fetch(List<LatLng> route, {double corridorKm = 2}) async {
    final data = await _rpc('offline_pack', {
      'route': [
        for (final p in route) [p.longitude, p.latitude],
      ],
      'corridor_km': corridorKm,
    });
    return OfflinePack(Map<String, dynamic>.from(data as Map));
  }
}

/// Null in demo mode.
final offlinePacksProvider = Provider<OfflinePacks?>((ref) {
  final db = ref.watch(supabaseProvider);
  return db == null ? null : OfflinePacks((fn, p) => db.rpc(fn, params: p));
});
