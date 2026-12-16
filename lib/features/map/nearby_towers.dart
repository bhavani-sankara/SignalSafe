import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../backend/help_points.dart' show NearbyHelp;
import '../../core/geo.dart' show distance;
import '../../core/models.dart';
import '../../maps/cell_towers.dart';

// Share cached and in-flight Overpass queries with the map layer.
final towerLookupProvider = Provider<CellTowerLookup>(
  (ref) => CellTowerLookup(),
);

final nearbyTowersProvider = FutureProvider.autoDispose
    .family<List<NearbyHelp>, LatLng>((ref, here) async {
      final towers = await ref.watch(towerLookupProvider).nearby(here);
      final closest = [...towers]
        ..sort(
          (a, b) => distance(here, a.point).compareTo(distance(here, b.point)),
        );
      return [
        for (final tower in closest.take(10))
          (
            place: Place(
              id: 'tower-${tower.id}',
              point: tower.point,
              name: tower.name,
              category: 'tower',
              subtitle: tower.operatorName ?? 'Operator unknown',
            ),
            roadKm: null,
            driveMin: null,
          ),
      ];
    });
