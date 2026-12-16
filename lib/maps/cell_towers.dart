import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class CellTower {
  const CellTower(this.id, this.point, this.name, this.operatorName);
  final String id;
  final LatLng point;
  final String name;
  final String? operatorName;
}

List<CellTower> parseCellTowers(String body) {
  final data = jsonDecode(body) as Map<String, dynamic>;
  final towers = <CellTower>[];
  final seen = <String>{};
  for (final item in data['elements'] as List<dynamic>) {
    if (item is! Map<String, dynamic>) continue;
    final center = item['center'];
    final lat = item['lat'] ?? (center is Map ? center['lat'] : null);
    final lon = item['lon'] ?? (center is Map ? center['lon'] : null);
    if (lat is! num || lon is! num ||
        !lat.isFinite || !lon.isFinite ||
        lat.abs() > 90 || lon.abs() > 180) {
      continue;
    }
    final id = "${item['type']}/${item['id']}";
    if (!seen.add(id)) continue;
    final tags = item['tags'];
    final name = tags is Map ? tags['name'] : null;
    final operatorName = tags is Map ? tags['operator'] : null;
    towers.add(CellTower(
      id,
      LatLng(lat.toDouble(), lon.toDouble()),
      name is String && name.trim().isNotEmpty ? name : 'Cell tower',
      operatorName is String ? operatorName : null,
    ));
  }
  return towers;
}

/// Small, opt-in queries; no signal strength is inferred from these sites.
class CellTowerLookup {
  final _cache = <String, (DateTime, List<CellTower>)>{};
  final _pending = <String, Future<List<CellTower>>>{};

  String key(LatLng point) =>
      '${(point.latitude * 50).round()},${(point.longitude * 50).round()}';

  Future<List<CellTower>> nearby(LatLng point) {
    final area = key(point);
    final cached = _cache[area];
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 30)) {
      return Future.value(cached.$2);
    }
    return _pending.putIfAbsent(area, () async {
      try {
        final lat = (point.latitude * 50).round() / 50;
        final lon = (point.longitude * 50).round() / 50;
        final query = '[out:json][timeout:15];'
            '(nwr["tower:type"="communication"]["communication:mobile_phone"!="no"](around:4000,$lat,$lon);'
            'nwr["communication:mobile_phone"="yes"](around:4000,$lat,$lon););'
            'out center 200;';
        final response = await http.get(Uri.https(
          'overpass-api.de', '/api/interpreter', {'data': query},
        )).timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) {
          throw StateError('Tower lookup unavailable');
        }
        final towers = parseCellTowers(response.body);
        if (_cache.length >= 24) _cache.remove(_cache.keys.first);
        _cache[area] = (DateTime.now(), towers);
        return towers;
      } finally {
        _pending.remove(area);
      }
    });
  }
}
