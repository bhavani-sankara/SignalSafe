// Offline maps for a trip, anywhere in the world.
//
// Online, the map draws OpenFreeMap's free vector tiles of the whole planet
// (https://openfreemap.org): no account, no key, no cost. Before a trip, the
// phone works out which map squares (tiles) sit along the route, downloads
// just those from OpenFreeMap, and packs them into one small PMTiles file of
// its own. With no signal, the map reads that file instead.
//
// OpenFreeMap allows offline downloads like this as long as each one is at
// most 3,000 tiles and 50 MB, uses at most 4 requests at a time, and names
// the app in its User-Agent. The limits below keep every download inside
// those rules.
//
// The map widget (lib/maps/app_map.dart) draws these tiles with MapLibre;
// this file is only about getting the right tiles onto the phone.
// More: docs/offline-maps.md

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pmtiles/pmtiles.dart';

import 'pmtiles_writer.dart';
import 'tile_math.dart';

/// Must be shown on any map drawn from these tiles (OpenFreeMap's terms and
/// OpenStreetMap's licence).
const mapAttribution = 'OpenFreeMap © OpenMapTiles · Data from OpenStreetMap';

/// OpenFreeMap's description of its planet tiles (a TileJSON document).
const openFreeMapUrl = 'https://tiles.openfreemap.org/planet';

/// Where the online tiles come from: OpenFreeMap unless a build says
/// otherwise, for example a self-hosted copy:
///
///     flutter run --dart-define=MAP_TILES_URL=https://maps.example.com/planet
const mapTilesUrl = String.fromEnvironment(
  'MAP_TILES_URL',
  defaultValue: openFreeMapUrl,
);

/// How the app introduces itself to the tile server. OpenFreeMap asks every
/// app that downloads tiles for offline use to send its own User-Agent.
const mapUserAgent =
    'SignalSafe/1.0 (+https://github.com/bhavani-sankara/SignalSafe)';

/// OpenFreeMap's limits for one offline download.
const maxTilesPerDownload = 3000;
const maxBytesPerDownload = 50 * 1024 * 1024;
const maxParallelRequests = 4;

/// Street level. OpenFreeMap's tiles stop at 14; the map can still zoom in
/// further by stretching them.
const defaultMaxZoom = 14;

/// The least detail a trip map is allowed to drop to so a long trip fits in
/// one download. Below this the streets are gone, so it's not worth saving.
const minDetailZoom = 12;

/// What a trip download would contain, worked out before downloading.
class MapPackPlan {
  const MapPackPlan({
    required this.tileIds,
    required this.estimatedBytes,
    required this.minZoom,
    required this.maxZoom,
    required this.fullDetail,
    required this.west,
    required this.south,
    required this.east,
    required this.north,
    this.sample = const {},
  });

  /// Tiles to download, sorted.
  final List<int> tileIds;

  /// Roughly how much will be downloaded, from a few tiles fetched while
  /// planning (they are kept, so they aren't downloaded twice).
  final int estimatedBytes;
  final int minZoom, maxZoom;

  /// False when the trip was too long for street-level detail everywhere
  /// within one download, so [maxZoom] was lowered to fit.
  final bool fullDetail;
  final double west, south, east, north;

  /// Tiles already fetched while planning: tile id to compressed bytes.
  final Map<int, List<int>> sample;

  /// "About 38 MB", for the download button.
  String get sizeLabel => 'About ${formatBytes(estimatedBytes)}';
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

/// The trip is too long to save as one offline map within the tile server's
/// limits, even with less detail.
class MapTooBig implements Exception {
  const MapTooBig();
  @override
  String toString() => 'Map too big for one download';
}

/// The tile server couldn't be reached or kept failing.
class MapServerError implements Exception {
  const MapServerError(this.message);
  final String message;
  @override
  String toString() => 'Map server error: $message';
}

typedef OpenArchive = Future<PmTilesArchive> Function(String path);

/// What the tile server says about its tiles (the useful parts of TileJSON).
class _TileSource {
  _TileSource(this.template, this.minZoom, this.maxZoom, this.vectorLayers);

  final String template;
  final int minZoom, maxZoom;
  final Object? vectorLayers;

  Uri url(int z, int x, int y) => Uri.parse(
    template
        .replaceAll('{z}', '$z')
        .replaceAll('{x}', '$x')
        .replaceAll('{y}', '$y'),
  );
}

class OfflineMaps {
  OfflineMaps({
    required this.tilesUrl,
    required this.folder,
    http.Client? client,
    OpenArchive? open,
    this.retryDelay = const Duration(seconds: 1),
  }) : _client = client ?? http.Client(),
       _open = open ?? ((path) => PmTilesArchive.fromFile(File(path)));

  /// The tile server's TileJSON URL (OpenFreeMap's planet by default).
  final String tilesUrl;

  /// The folder trip maps are saved in.
  final Future<Directory> Function() folder;

  /// Wait before retrying a failed tile; doubles each time.
  final Duration retryDelay;

  final http.Client _client;
  final OpenArchive _open;
  Future<_TileSource>? _source;
  final _changes = StreamController<void>.broadcast();

  /// Fires after a trip map is saved or deleted, so maps on screen can switch
  /// to (or away from) it straight away.
  Stream<void> get changes => _changes.stream;

  static const _headers = {'User-Agent': mapUserAgent};

  Future<_TileSource> _tileSource() {
    return _source ??=
        () async {
          final res = await _client
              .get(Uri.parse(tilesUrl), headers: _headers)
              .timeout(const Duration(seconds: 20));
          if (res.statusCode != 200) {
            throw MapServerError('TileJSON ${res.statusCode}');
          }
          final j = jsonDecode(res.body) as Map<String, dynamic>;
          final tiles = (j['tiles'] as List?)?.cast<String>() ?? const [];
          if (tiles.isEmpty) {
            throw const MapServerError('TileJSON has no tiles');
          }
          return _TileSource(
            tiles.first,
            (j['minzoom'] as num?)?.toInt() ?? 0,
            (j['maxzoom'] as num?)?.toInt() ?? defaultMaxZoom,
            j['vector_layers'],
          );
        }().catchError((Object e) {
          _source = null; // try again next time, e.g. once signal is back
          throw e;
        });
  }

  /// Fetches one tile, gzipped as the saved file stores it. Null when the
  /// server has no tile there (open sea, the edge of the map).
  Future<List<int>?> _fetch(_TileSource src, int tileId) async {
    final t = ZXY.fromTileId(tileId);
    var wait = retryDelay;
    for (var attempt = 0; ; attempt++) {
      try {
        final res = await _client
            .get(src.url(t.z, t.x, t.y), headers: _headers)
            .timeout(const Duration(seconds: 30));
        if (res.statusCode == 200) {
          final body = res.bodyBytes;
          if (body.isEmpty) return null;
          // Already gzipped if the HTTP layer left it so; otherwise pack it.
          final gz = body.length > 2 && body[0] == 0x1f && body[1] == 0x8b;
          return gz ? body : gzip.encode(body);
        }
        if (res.statusCode == 204 || res.statusCode == 404) return null;
        if (attempt >= 3 || (res.statusCode < 500 && res.statusCode != 429)) {
          throw MapServerError('tile ${t.z}/${t.x}/${t.y}: ${res.statusCode}');
        }
      } on MapServerError {
        rethrow;
      } on Exception catch (e) {
        if (attempt >= 3) throw MapServerError('$e');
      }
      await Future<void>.delayed(wait);
      wait *= 2;
    }
  }

  /// Works out which tiles a trip along [route] needs and roughly how big the
  /// download is. Keeps under the server's per-download limits by lowering
  /// the most detailed zoom for long trips; throws [MapTooBig] if even that
  /// isn't enough.
  Future<MapPackPlan> plan(
    List<LatLng> route, {
    double corridorKm = 5,
    int maxZoom = defaultMaxZoom,
  }) async {
    if (route.isEmpty) throw ArgumentError('route is empty');
    final src = await _tileSource();
    final top = math.min(maxZoom, src.maxZoom);
    final bottom = math.min(src.minZoom, top);

    List<int>? ids;
    var z = top;
    for (; z >= math.min(minDetailZoom, top); z--) {
      final found = corridorTiles(
        route,
        corridorKm: corridorKm,
        minZoom: bottom,
        maxZoom: z,
      );
      if (found.length <= maxTilesPerDownload) {
        ids = found.map((t) => ZXY(t.z, t.x, t.y).toTileId()).toList()..sort();
        break;
      }
    }
    if (ids == null) throw const MapTooBig();

    // Overview tiles can be much larger than street tiles. Estimate each
    // zoom separately, spreading samples across its sorted spatial index.
    final levels = <int, List<int>>{};
    for (final id in ids) {
      (levels[ZXY.fromTileId(id).z] ??= []).add(id);
    }
    final weights = <int, double>{};
    for (final tiles in levels.values) {
      // One per level plus up to 16 extra samples across a large route.
      final count =
          1 + (math.min(16, ids.length ~/ 10) * tiles.length ~/ ids.length);
      for (var i = 0; i < count; i++) {
        final id = tiles[((i + .5) * tiles.length / count).floor()];
        weights[id] = tiles.length / count;
      }
    }
    final sample = <int, List<int>>{};
    final picks = weights.keys.toList();
    for (var i = 0; i < picks.length; i += maxParallelRequests) {
      await Future.wait(
        picks.skip(i).take(maxParallelRequests).map((id) async {
          final bytes = await _fetch(src, id);
          if (bytes != null) sample[id] = bytes;
        }),
      );
    }
    final estimate = sample.entries
        .fold<double>(
          0,
          (sum, tile) => sum + tile.value.length * weights[tile.key]!,
        )
        .round();

    final dLat = corridorKm / 111.32;
    final lats = route.map((p) => p.latitude);
    final lngs = route.map((p) => p.longitude);
    final midLat = (lats.reduce(math.min) + lats.reduce(math.max)) / 2;
    final dLng =
        corridorKm /
        (111.32 * math.max(0.01, math.cos(midLat * math.pi / 180)));
    return MapPackPlan(
      tileIds: ids,
      estimatedBytes: estimate,
      minZoom: bottom,
      maxZoom: z,
      fullDetail: z == top,
      sample: sample,
      west: math.max(-180, lngs.reduce(math.min) - dLng),
      south: math.max(-maxMapLatitude, lats.reduce(math.min) - dLat),
      east: math.min(180, lngs.reduce(math.max) + dLng),
      north: math.min(maxMapLatitude, lats.reduce(math.max) + dLat),
    );
  }

  /// Downloads the tiles in [plan] into one file on the phone, saved as [id].
  /// Downloading the same [id] again replaces the old map once the new one is
  /// complete. [onProgress] gets (tiles done, tiles total). Nothing is saved
  /// if a tile keeps failing, or if the download would pass 50 MB.
  Future<SavedMap> download(
    MapPackPlan plan, {
    required String id,
    required String name,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
    DateTime? now,
  }) async {
    if (plan.tileIds.length > maxTilesPerDownload) throw const MapTooBig();
    final safeId = mapFileId(id);
    final dir = await folder();
    final src = await _tileSource();
    final writer = await PmTilesWriter.create(
      File('${dir.path}/$safeId.scratch'),
    );
    final total = plan.tileIds.length;
    var done = 0;
    var bytes = 0;
    var next = 0;
    var stop = false;
    Object? failure;
    // The writer appends to one scratch file, so tiles go in one at a time.
    var writing = Future<void>.value();
    try {
      // A few workers share one queue: at most [maxParallelRequests] tiles
      // are in flight at once, as OpenFreeMap asks.
      Future<void> worker() async {
        while (!stop && next < total) {
          if (isCancelled?.call() ?? false) throw const MapDownloadCancelled();
          final tileId = plan.tileIds[next++];
          final tile = plan.sample[tileId] ?? await _fetch(src, tileId);
          if (stop) return;
          if (tile != null) {
            bytes += tile.length;
            if (bytes > maxBytesPerDownload) throw const MapTooBig();
            await (writing = writing.then((_) => writer.add(tileId, tile)));
          }
          done++;
          onProgress?.call(done, total);
        }
      }

      // Wait for every worker to stop before deciding, so none is still
      // writing when a failed download is cleaned up.
      await Future.wait([
        for (var i = 0; i < math.min(maxParallelRequests, total); i++)
          worker().catchError((Object e) {
            failure ??= e;
            stop = true;
          }),
      ]);
      if (failure != null) throw failure!;
      if (isCancelled?.call() ?? false) throw const MapDownloadCancelled();
      final file = File('${dir.path}/$safeId.pmtiles');
      final savedAt = (now ?? DateTime.now()).toUtc();
      await writer.finish(
        file,
        PmTilesInfo(
          tileCompression: 2, // gzip
          tileType: 1, // Mapbox vector tiles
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
            'signalsafe:source': tilesUrl,
            if (src.vectorLayers != null) 'vector_layers': src.vectorLayers,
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
    final f = File('${(await folder()).path}/${mapFileId(id)}.pmtiles');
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
    _client.close();
  }
}

String mapFileId(String id) {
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

/// Null on the web: trip maps are files on a phone.
final offlineMapsProvider = Provider<OfflineMaps?>((ref) {
  if (kIsWeb) return null;
  final maps = OfflineMaps(
    tilesUrl: mapTilesUrl,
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
  if (maps == null) return const [];
  final sub = maps.changes.listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return maps.saved();
});
