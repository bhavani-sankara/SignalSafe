// "Near X" descriptions: "400 m NE of Sri Bhramaramba temple" instead of
// raw coordinates. Used in SOS messages, live shares and reports.
//
// Online, the database picks the landmark (describe_location). Offline, the
// same rules run here on the phone over landmarks saved with a trip, and the
// app keeps the last description it got while it still had signal.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import 'backend.dart';

class Landmark {
  const Landmark({
    required this.name,
    required this.kind,
    required this.point,
    this.notable = 1,
  });

  final String name;
  final String kind;
  final LatLng point;

  /// 0 (barely known) to 3 (everyone knows it).
  final int notable;
}

/// A description and when it was worked out.
class PlaceDescription {
  const PlaceDescription(this.text, this.at);
  final String text;
  final DateTime at;
}

const _compass = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];

/// Compass word for a bearing in degrees (0 = north, clockwise).
String compassWord(double degrees) =>
    _compass[(((degrees % 360 + 360) % 360 + 22.5) ~/ 45) % 8];

/// "400 m", "1.2 km", "12 km": rounded the way people say distances.
String sayDistance(double metres) {
  if (metres < 1000) return '${(metres / 50).round() * 50} m';
  if (metres < 10000) return '${(metres / 1000).toStringAsFixed(1)} km';
  return '${(metres / 1000).round()} km';
}

const _towns = {'village', 'town', 'city'};

/// The same choice the database makes, on the phone, for offline use.
/// Within 1.5 km, better-known places win (distance ÷ (1 + notable)²);
/// otherwise the nearest village or town within 15 km. Null if nothing fits.
String? describeOffline(LatLng spot, Iterable<Landmark> landmarks) {
  const distance = Distance();
  Landmark? best;
  double? bestD;
  (bool, double, double)? bestKey;
  for (final l in landmarks) {
    if (l.kind == 'recovery') continue;
    final d = distance(l.point, spot);
    final near = d <= 1500;
    if (!near && !(_towns.contains(l.kind) && d <= 15000)) continue;
    final key = (!near, d / ((1 + l.notable) * (1 + l.notable)), d);
    if (bestKey == null || _less(key, bestKey)) {
      best = l;
      bestD = d;
      bestKey = key;
    }
  }
  if (best == null) return null;
  if (bestD! < 75) return 'At ${best.name}';
  final bearing = distance.bearing(best.point, spot);
  return '${sayDistance(bestD)} ${compassWord(bearing)} of ${best.name}';
}

bool _less((bool, double, double) a, (bool, double, double) b) {
  if (a.$1 != b.$1) return !a.$1; // near beats far
  if (a.$2 != b.$2) return a.$2 < b.$2;
  return a.$3 < b.$3;
}

/// Asks the database to describe a spot. Null when nothing's nearby.
class LandmarkLookup {
  LandmarkLookup(this._rpc);

  final Future<dynamic> Function(String fn, Map<String, dynamic> params) _rpc;

  Future<String?> describe(LatLng spot) async {
    final rows = await _rpc('describe_location', {
      'lat': spot.latitude,
      'lng': spot.longitude,
    });
    if (rows is! List || rows.isEmpty) return null;
    return (rows.first as Map)['description'] as String?;
  }
}

/// Null in demo mode.
final landmarkLookupProvider = Provider<LandmarkLookup?>((ref) {
  final db = ref.watch(supabaseProvider);
  return db == null ? null : LandmarkLookup((fn, p) => db.rpc(fn, params: p));
});

/// The last description we managed to get, for "last seen near X, 12 min
/// ago" when there's no signal at SOS time.
final lastDescriptionProvider =
    NotifierProvider<LastDescription, PlaceDescription?>(LastDescription.new);

class LastDescription extends Notifier<PlaceDescription?> {
  @override
  PlaceDescription? build() => null;

  void remember(String text) => state = PlaceDescription(text, DateTime.now());
}
