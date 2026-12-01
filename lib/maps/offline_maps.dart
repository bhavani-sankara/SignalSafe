// Offline maps for a trip, anywhere in the world.
//
// The whole planet lives on the server as one PMTiles file (Protomaps'
// OpenStreetMap build, ~120 GB). The phone never downloads all of it. Before a
// trip it works out which map squares (tiles) sit along the route, asks the
// server for just those bytes, and packs them into a small PMTiles file of its
// own. With no signal, the map reads that file instead of the server.
//
// The map widget (lib/maps/app_map.dart) draws these files with MapLibre;
// this file is only about getting the right tiles onto the phone.
// Setup and hosting: docs/offline-maps.md

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pmtiles/pmtiles.dart';

import 'pmtiles_writer.dart';
import 'tile_math.dart';

/// Must be shown on any map drawn from these tiles (OpenStreetMap's licence).
const mapAttribution = '© OpenStreetMap contributors · Protomaps';

/// Where the world map file lives. Set it at build time:
///
///     flutter run --dart-define=MAP_TILES_URL=https://maps.example.com/world.pmtiles
///
/// Empty means offline maps are switched off.
const mapTilesUrl = String.fromEnvironment('MAP_TILES_URL');

/// Protomaps' basemap stops at zoom 15; 14 is street level and keeps trip
/// downloads small. The map can still zoom in further by stretching z14.
const defaultMaxZoom = 14;

/// What a trip download would contain, worked out before downloading.
class MapPackPlan {
  const MapPackPlan({
    required this.tileIds,
    required this.bytes,
    required this.missing,
    required this.minZoom,
    required this.maxZoom,
    required this.west,
    required this.south,
    required this.east,
    required this.north,
  });

  /// Tiles that exist on the server, sorted.
  final List<int> tileIds;

  /// Download size in bytes. Slightly more than the saved file, because
  /// repeated tiles (open sea, empty fields) are only stored once.
  final int bytes;

  /// Tiles along the route that the server doesn't have (rare: usually the
  /// edge of the map).
  final int missing;
  final int minZoom, maxZoom;
  final double west, south, east, north;

  /// "38 MB", for the download button.
  String get sizeLabel => formatBytes(bytes);
}

/// A trip map already on the phone.
class SavedMap {
  const SavedMap({
    required this.id,
    required this.name,
    required this.file,
    required this.sizeBytes,
    required this.savedAt,
    required this.tileCount,
    this.bounds,
    this.maxZoom,
  });

  final String id;
  final String name;
  final File file;
  final int sizeBytes;
  final DateTime? savedAt;
  final int tileCount;

  /// The box round the trip (west, south, east, north), or null if unknown.
  ///
  /// A trip map only holds a strip either side of the route, so a point
  /// inside this box can still have no map: [OfflineMaps.hasDetailAt] checks.
  final MapBounds? bounds;

  /// The most detailed zoom level saved, or null if unknown.
  final int? maxZoom;

  /// Whether [point] is inside the box round the trip.
  bool covers(LatLng point) {
    final b = bounds;
    return b != null &&
        point.latitude >= b.south &&
        point.latitude <= b.north &&
        point.longitude >= b.west &&
        point.longitude <= b.east;
  }
}

/// A west/south/east/north box in degrees.
typedef MapBounds = ({double west, double south, double east, double north});

/// Thrown by [OfflineMaps.download] when [isCancelled] said stop.
class MapDownloadCancelled implements Exception {
  const MapDownloadCancelled();
  @override
  String toString() => 'Map download cancelled';
}

typedef OpenArchive = Future<PmTilesArchive> Function(String pathOrUrl);

class OfflineMaps {
  OfflineMaps({required this.worldUrl, required this.folder, OpenArchive? open})
    : _open = open ?? PmTilesArchive.from;

  /// The world map: an https URL, or a file path in tests.
  final String worldUrl;

  /// The folder trip maps are saved in.
  final Future<Directory> Function() folder;
  final OpenArchive _open;
  Future<PmTilesArchive>? _world;
  final _changes = StreamController<void>.broadcast();

  /// Fires after a trip map is saved or deleted, so maps on screen can switch
  /// to (or away from) it straight away.
  Stream<void> get changes => _changes.stream;

  Future<PmTilesArchive> _worldArchive() {
    return _world ??= _open(worldUrl).catchError((Object e) {
      _world = null; // try again next time, e.g. once signal is back
      throw e;
    });
  }

  /// Works out which tiles a trip along [route] needs and how big they are,
  /// without downloading any tile data (only the small index pages).
  Future<MapPackPlan> plan(
    List<LatLng> route, {
    double corridorKm = 5,
    int maxZoom = defaultMaxZoom,
  }) async {
    if (route.isEmpty) throw ArgumentError('route is empty');
    final world = await _worldArchive();
    final top = math.min(maxZoom, world.header.maxZoom);
    final bottom = math.min(world.header.minZoom, top);
    final ids = corridorTiles(
      route,
      corridorKm: corridorKm,
      minZoom: bottom,
      maxZoom: top,
    ).map((t) => ZXY(t.z, t.x, t.y).toTileId()).toList()..sort();

    final found = <int>[];
    var bytes = 0;
    // Look tiles up in batches, in id order, so neighbouring tiles share the
    // index pages the archive has already fetched.
    for (var i = 0; i < ids.length; i += 256) {
      final batch = ids.sublist(i, math.min(i + 256, ids.length));
      final entries = await Future.wait(batch.map(world.lookup));
      for (var j = 0; j < batch.length; j++) {
        final e = entries[j];
        if (e == null || e.isLeaf) continue;
        found.add(batch[j]);
        bytes += e.length;
      }
    }

    final dLat = corridorKm / 111.32;
    final lats = route.map((p) => p.latitude);
    final lngs = route.map((p) => p.longitude);
    final midLat = (lats.reduce(math.min) + lats.reduce(math.max)) / 2;
    final dLng =
        corridorKm /
        (111.32 * math.max(0.01, math.cos(midLat * math.pi / 180)));
    return MapPackPlan(
      tileIds: found,
      bytes: bytes,
      missing: ids.length - found.length,
      minZoom: bottom,
      maxZoom: top,
      west: math.max(-180, lngs.reduce(math.min) - dLng),
      south: math.max(-maxMapLatitude, lats.reduce(math.min) - dLat),
      east: math.min(180, lngs.reduce(math.max) + dLng),
      north: math.min(maxMapLatitude, lats.reduce(math.max) + dLat),
    );
  }

  /// Downloads the tiles in [plan] into one file on the phone, saved as [id].
  /// Downloading the same [id] again replaces the old map once the new one is
  /// complete. [onProgress] gets (tiles done, tiles total).
  Future<SavedMap> download(
    MapPackPlan plan, {
    required String id,
    required String name,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
    DateTime? now,
  }) async {
    final safeId = _safeId(id);
    final dir = await folder();
    final world = await _worldArchive();
    final writer = await PmTilesWriter.create(
      File('${dir.path}/$safeId.scratch'),
    );
    final total = plan.tileIds.length;
    var done = 0;
    try {
      for (var i = 0; i < total; i += 512) {
        if (isCancelled?.call() ?? false) throw const MapDownloadCancelled();
        final batch = plan.tileIds.sublist(i, math.min(i + 512, total));
        await for (final tile in world.tiles(batch)) {
          try {
            await writer.add(tile.id, tile.compressedBytes());
          } on Exception {
            // A tile that vanished or came back broken: skip it rather than
            // lose the whole download. The map shows a blank square there.
          }
          done++;
        }
        onProgress?.call(done, total);
      }
      final file = File('${dir.path}/$safeId.pmtiles');
      final savedAt = (now ?? DateTime.now()).toUtc();
      final raw = world.header.data;
      await writer.finish(
        file,
        PmTilesInfo(
          tileCompression: raw.getUint8(0x62),
          tileType: raw.getUint8(0x63),
          minZoom: plan.minZoom,
          maxZoom: plan.maxZoom,
          west: plan.west,
          south: plan.south,
          east: plan.east,
          north: plan.north,
          centerZoom: plan.minZoom,
          metadata: {
            'name': name,
            'attribution': mapAttribution,
            'signalsafe:id': id,
            'signalsafe:savedAt': savedAt.toIso8601String(),
            'signalsafe:source': worldUrl,
            ...await _sourceLayers(world),
          },
        ),
      );
      if (!_changes.isClosed) _changes.add(null);
      return SavedMap(
        id: safeId,
        name: name,
        file: file,
        sizeBytes: await file.length(),
        savedAt: savedAt,
        tileCount: writer.tileCount,
        maxZoom: plan.maxZoom,
        bounds: (
          west: plan.west,
          south: plan.south,
          east: plan.east,
          north: plan.north,
        ),
      );
    } catch (_) {
      await writer.abandon();
      rethrow;
    }
  }

  /// Trip maps on the phone, newest first.
  Future<List<SavedMap>> saved() async {
    final dir = await folder();
    if (!await dir.exists()) return const [];
    final maps = <SavedMap>[];
    await for (final f in dir.list()) {
      if (f is! File || !f.path.endsWith('.pmtiles')) continue;
      final id = f.uri.pathSegments.last.replaceAll('.pmtiles', '');
      try {
        final a = await PmTilesArchive.fromFile(f);
        try {
          final meta = await a.metadata;
          final m = meta is Map ? meta : const {};
          maps.add(
            SavedMap(
              id: id,
              name: '${m['name'] ?? id}',
              file: f,
              sizeBytes: await f.length(),
              savedAt: DateTime.tryParse('${m['signalsafe:savedAt']}'),
              tileCount: a.header.numberOfAddressedTiles,
              maxZoom: a.header.maxZoom,
              bounds: (
                west: a.header.minPosition.longitude,
                south: a.header.minPosition.latitude,
                east: a.header.maxPosition.longitude,
                north: a.header.maxPosition.latitude,
              ),
            ),
          );
        } finally {
          await a.close();
        }
      } on Exception {
        // Not a readable map (half-copied, or from an older version): skip.
      }
    }
    maps.sort(
      (a, b) => (b.savedAt ?? DateTime(0)).compareTo(a.savedAt ?? DateTime(0)),
    );
    return maps;
  }

  /// Whether [map] has street-level map at [point], not just the box round
  /// the trip. A diagonal route leaves most of its box empty, and showing the
  /// trip map there would draw a blank map even with signal.
  Future<bool> hasDetailAt(SavedMap map, LatLng point) async {
    if (!map.covers(point)) return false;
    final z = map.maxZoom;
    if (z == null) return true; // older file: trust the box
    try {
      final a = await _open(map.file.path);
      try {
        final t = tileAt(point, z);
        return await a.lookup(ZXY(t.z, t.x, t.y).toTileId()) != null;
      } finally {
        await a.close();
      }
    } on Exception {
      return false;
    }
  }

  /// The saved map file for [id], or null.
  Future<File?> fileFor(String id) async {
    final f = File('${(await folder()).path}/${_safeId(id)}.pmtiles');
    return await f.exists() ? f : null;
  }

  Future<void> delete(String id) async {
    final f = await fileFor(id);
    if (f != null) {
      await f.delete();
      if (!_changes.isClosed) _changes.add(null);
    }
  }

  Future<void> close() async {
    await _changes.close();
    final w = _world;
    _world = null;
    if (w != null) await (await w).close();
  }
}

/// Keeps the style's layer list, so a renderer can style the trip file the
/// same way as the world file.
Future<Map<String, Object?>> _sourceLayers(PmTilesArchive world) async {
  try {
    final meta = await world.metadata;
    if (meta is Map && meta['vector_layers'] != null) {
      return {'vector_layers': meta['vector_layers']};
    }
  } on Exception {
    // No metadata is fine.
  }
  return const {};
}

String _safeId(String id) {
  final s = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return s.isEmpty ? 'map' : s;
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  if (bytes < 1024 * 1024 * 1024) {
    final mb = bytes / (1024 * 1024);
    return '${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

/// Null when no world map URL was set at build time.
final offlineMapsProvider = Provider<OfflineMaps?>((ref) {
  if (mapTilesUrl.isEmpty) return null;
  final maps = OfflineMaps(
    worldUrl: mapTilesUrl,
    folder: () async {
      final base = await getApplicationSupportDirectory();
      return Directory('${base.path}/maps');
    },
  );
  ref.onDispose(maps.close);
  return maps;
});

/// The trip maps on the phone, kept up to date as maps are saved or deleted.
/// Always empty on the web, where the map only reads online.
final savedMapsProvider = FutureProvider<List<SavedMap>>((ref) async {
  final maps = ref.watch(offlineMapsProvider);
  if (maps == null || kIsWeb) return const [];
  final sub = maps.changes.listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return maps.saved();
});
