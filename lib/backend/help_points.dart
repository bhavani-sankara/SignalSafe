// Hospitals, police and recovery points along the selected route.
//
// With a backend this asks the database (pois_along_route), so new help
// points show up without an app update. In demo mode, or if the request
// fails, it falls back to the bundled catalog.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/models.dart';
import '../core/session.dart';
import 'backend.dart';
import 'mappers.dart';

const helpKinds = ['hospital', 'police', 'recovery'];

List<Place> _fromCatalog(Catalog c) =>
    c.places.where((p) => helpKinds.contains(p.category)).toList();

/// Keyed by route id. Closest to the start of the drive first.
final helpPointsProvider = FutureProvider.family<List<Place>, String>((
  ref,
  routeId,
) async {
  final catalog = await ref.watch(catalogProvider.future);
  final repo = ref.watch(helpPointsRepositoryProvider);
  if (repo == null) return _fromCatalog(catalog);
  try {
    final rows = await repo.alongRoute(
      catalog.routeById(routeId).points,
      kinds: helpKinds,
    );
    return rows.map(placeFromHelpPoint).toList();
  } catch (e) {
    debugPrint('Help points from catalog, backend failed: $e');
    return _fromCatalog(catalog);
  }
});
