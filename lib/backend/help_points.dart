import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../core/models.dart';
import 'backend.dart';
import 'mappers.dart';
import 'places_and_routes.dart';

const helpKinds = ['hospital', 'police', 'fuel', 'mechanic', 'pharmacy'];
typedef HelpQuery = ({LatLng here, String? category});
typedef NearbyHelp = ({Place place, double? roadKm, int? driveMin});

/// Opening the map costs no routing quota. Only an explicit category
/// request asks for drive times. Both paths use the same 60 km search.
final nearbyHelpProvider = FutureProvider.autoDispose
    .family<List<NearbyHelp>, HelpQuery>((ref, query) async {
      final category = query.category;
      final kinds = category == null ? helpKinds : [category];
      final repo = ref.watch(helpPointsRepositoryProvider);
      final api = category == null ? null : ref.watch(placesAndRoutesProvider);
      if (api != null) {
        try {
          final points = await api
              .nearestHelp(query.here, kinds: kinds, max: 10)
              .timeout(const Duration(seconds: 8));
          return [
            for (final h in points)
              if (kinds.contains(h.kind))
                (
                  place: Place(
                    id: h.id,
                    name: h.name,
                    subtitle: h.subtitle,
                    category: h.kind,
                    point: h.point,
                  ),
                  roadKm: h.roadKm,
                  driveMin: h.driveMin,
                ),
          ];
        } on Exception {
          // A failed matrix lookup must not hide the real straight-line results.
          if (!ref.mounted || repo == null) rethrow;
        }
      }
      if (repo == null) throw StateError('Nearby help unavailable');
      final rows = await repo
          .nearest(query.here, kinds: kinds, maxKm: 60)
          .timeout(const Duration(seconds: 10));
      return [
        for (final row in rows)
          if (kinds.contains(row.kind))
            (place: placeFromHelpPoint(row), roadKm: null, driveMin: null),
      ];
    }, retry: (_, _) => null);
