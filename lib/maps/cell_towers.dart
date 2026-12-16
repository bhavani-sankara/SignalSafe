import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  if (data['remark'] != null) {
    throw const FormatException('Incomplete Overpass response');
  }
  final towers = <CellTower>[];
  final seen = <String>{};
  for (final item in data['elements'] as List<dynamic>) {
    if (item is! Map<String, dynamic>) continue;
    final center = item['center'];
    final lat = item['lat'] ?? (center is Map ? center['lat'] : null);
    final lon = item['lon'] ?? (center is Map ? center['lon'] : null);
    if (lat is! num ||
        lon is! num ||
        !lat.isFinite ||
        !lon.isFinite ||
        lat.abs() > 90 ||
        lon.abs() > 180) {
      continue;
    }
    final id = "${item['type']}/${item['id']}";
    if (!seen.add(id)) continue;
    final tags = item['tags'];
    final name = tags is Map ? tags['name'] : null;
    final operatorName = tags is Map ? tags['operator'] : null;
    towers.add(
      CellTower(
        id,
        LatLng(lat.toDouble(), lon.toDouble()),
        name is String && name.trim().isNotEmpty ? name : 'Cell tower',
        operatorName is String ? operatorName : null,
      ),
    );
  }
  return towers;
}

// One-degree buckets keep panning local even on the nationwide snapshot.
typedef _Index = Map<(int, int), List<CellTower>>;

_Index _indexTowers(String raw) {
  final index = <(int, int), List<CellTower>>{};
  for (final row in jsonDecode(raw)['sites'] as List) {
    final point = LatLng(
      (row[0] as num).toDouble(),
      (row[1] as num).toDouble(),
    );
    final key = (point.latitude.floor(), point.longitude.floor());
    (index[key] ??= []).add(
      CellTower(row[2], point, row[3] ?? 'Cell tower', row[4]),
    );
  }
  return index;
}

Future<_Index> _loadIndex() async {
  final raw = await rootBundle.loadString('assets/map/india-towers.json');
  return compute(_indexTowers, raw);
}

/// Read mapped sites locally first. Outside mapped areas query Overpass.
class CellTowerLookup {
  CellTowerLookup([this._client]);

  final http.Client? _client;
  Future<_Index>? _index;
  final _cache = <String, (DateTime, List<CellTower>)>{};
  final _pending = <String, Future<List<CellTower>>>{};

  String key(LatLng point) =>
      '${(point.latitude * 50).round()},${(point.longitude * 50).round()}';

  Future<List<CellTower>> nearby(LatLng point) async {
    // Include adjacent buckets for users near a degree boundary.
    if (point.latitude >= 6 &&
        point.latitude <= 38 &&
        point.longitude >= 67 &&
        point.longitude <= 98) {
      try {
        final index = await (_index ??= _loadIndex());
        final y = point.latitude.floor();
        final x = point.longitude.floor();
        final found = <(double, CellTower)>[];
        const distance = Distance();
        for (var i = y - 1; i <= y + 1; i++) {
          for (var j = x - 1; j <= x + 1; j++) {
            for (final site in index[(i, j)] ?? const <CellTower>[]) {
              if ((point.latitude - site.point.latitude).abs() > .14 ||
                  (point.longitude - site.point.longitude).abs() > .18) {
                continue;
              }
              final meters = distance(point, site.point);
              if (meters <= 15000) found.add((meters, site));
            }
          }
        }
        if (found.isNotEmpty) {
          found.sort((a, b) => a.$1.compareTo(b.$1));
          return [for (final item in found.take(200)) item.$2];
        }
      } catch (error) {
        _index = null;
        debugPrint('Tower index unavailable: ${error.runtimeType}');
      }
    }
    final area = key(point);
    final cached = _cache[area];
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 30)) {
      return cached.$2;
    }
    return _pending.putIfAbsent(area, () async {
      try {
        final lat = (point.latitude * 50).round() / 50;
        final lon = (point.longitude * 50).round() / 50;
        final query =
            '[out:json][timeout:15];'
            '(nwr["tower:type"="communication"]["communication:mobile_phone"!="no"](around:4000,$lat,$lon);'
            'nwr["communication:mobile_phone"="yes"](around:4000,$lat,$lon););'
            'out center 200;';
        final url = Uri.https('overpass-api.de', '/api/interpreter', {
          'data': query,
        });
        const headers = {
          'Accept': 'application/json',
          if (!kIsWeb) 'User-Agent': 'SignalSafe/1.0 (+https://github.com/bhavani-sankara/SignalSafe)',
        };
        final response =
            await (_client?.get(url, headers: headers) ??
                    http.get(url, headers: headers))
                .timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) {
          throw StateError('Tower lookup unavailable');
        }
        final towers = parseCellTowers(utf8.decode(response.bodyBytes));
        if (_cache.length >= 24) _cache.remove(_cache.keys.first);
        _cache[area] = (DateTime.now(), towers);
        return towers;
      } finally {
        _pending.remove(area);
      }
    });
  }
}
