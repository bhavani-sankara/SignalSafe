// The map's look and where its tiles come from.
//
// The styles are Protomaps' open-source basemap layers in Signal Safe's own
// colours (built by tool/map-style, saved in assets/map/). They draw the same
// vector tiles online (the world file on our own server) and offline (a trip
// map saved on the phone), so the map looks the same with or without signal.
//
// Fonts and icons ship inside the app, so labels still draw with no signal.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import 'offline_maps.dart';

/// Light for the day map, dark for dark mode and night navigation.
enum MapLook { light, dark }

/// Where the map's tiles come from.
sealed class MapTiles {
  const MapTiles();

  /// Our vector tiles: a trip map on the phone or the world file online.
  const factory MapTiles.vector(String pmtilesUrl, {bool onDevice}) =
      VectorTiles;

  /// No world map server is set up in this build (no MAP_TILES_URL), so the
  /// map falls back to OpenStreetMap's own picture tiles. Their usage policy
  /// does not allow this in a released app: development only.
  const factory MapTiles.developmentOnly() = DevelopmentTiles;
}

final class VectorTiles extends MapTiles {
  const VectorTiles(this.pmtilesUrl, {this.onDevice = false});

  /// `https://…/world.pmtiles` or `file:///…/trip.pmtiles`.
  final String pmtilesUrl;

  /// True when the tiles come from a trip map saved on the phone.
  final bool onDevice;

  @override
  bool operator ==(Object other) =>
      other is VectorTiles && other.pmtilesUrl == pmtilesUrl;

  @override
  int get hashCode => pmtilesUrl.hashCode;
}

final class DevelopmentTiles extends MapTiles {
  const DevelopmentTiles();

  @override
  bool operator ==(Object other) => other is DevelopmentTiles;

  @override
  int get hashCode => 0;
}

/// Picks the tiles for a map looking at [center].
///
/// A trip map on the phone wins wherever it has map at [center]: it needs no
/// signal and holds the same data as the world file. Elsewhere the world file
/// online is used (MapLibre keeps recently seen tiles in its own cache).
///
/// [hasDetail] says whether a trip map really has map at a point, not just
/// inside the box round the trip (see [OfflineMaps.hasDetailAt]). Without it
/// the box decides.
Future<MapTiles> pickTiles({
  required LatLng? center,
  required List<SavedMap> saved,
  String worldUrl = mapTilesUrl,
  Future<bool> Function(SavedMap map, LatLng point)? hasDetail,
}) async {
  if (center != null && !kIsWeb) {
    for (final m in saved) {
      if (!m.covers(center)) continue;
      if (hasDetail != null && !await hasDetail(m, center)) continue;
      return MapTiles.vector(
        Uri.file(m.file.path).toString(),
        onDevice: true,
      );
    }
  }
  if (worldUrl.isNotEmpty) return MapTiles.vector(worldUrl);
  return const MapTiles.developmentOnly();
}

/// Builds the MapLibre style document for [look] drawn from [tiles].
Future<String> buildMapStyle(
  MapLook look,
  MapTiles tiles, {
  AssetBundle? bundle,
}) async {
  switch (tiles) {
    case VectorTiles(:final pmtilesUrl):
      final base = await mapAssetsBase(bundle: bundle);
      final json = await (bundle ?? rootBundle).loadString(
        'assets/map/style-${look.name}.json',
      );
      return json
          .replaceAll('{{TILES}}', 'pmtiles://$pmtilesUrl')
          .replaceAll('{{GLYPHS}}', '$base/fonts/{fontstack}/{range}.pbf')
          .replaceAll('{{SPRITES}}', '$base/sprites');
    case DevelopmentTiles():
      return _developmentStyle(look);
  }
}

String _developmentStyle(MapLook look) {
  final dark = look == MapLook.dark;
  // Night: invert-ish and pull toward navy with raster paint, close enough to
  // the real dark style for development.
  final paint = dark
      ? '"raster-brightness-min":0.95,"raster-brightness-max":0.12,'
            '"raster-saturation":-0.55,"raster-hue-rotate":200,'
            '"raster-contrast":0.1'
      : '"raster-saturation":-0.25';
  return '{"version":8,"sources":{"osm":{"type":"raster","tileSize":256,'
      '"tiles":["https://tile.openstreetmap.org/{z}/{x}/{y}.png"],'
      '"maxzoom":19,"attribution":"© OpenStreetMap contributors"}},'
      '"layers":[{"id":"background","type":"background","paint":'
      '{"background-color":"${dark ? '#14202F' : '#F4F3F0'}"}},'
      '{"id":"osm","type":"raster","source":"osm","paint":{$paint}}]}';
}

Future<String>? _assetsBase;

/// The URL the style reads fonts and icons from.
///
/// On the web that is the app's own asset folder. On phones MapLibre reads
/// files, not Flutter assets, so the fonts and icons are copied once into the
/// app's support folder.
Future<String> mapAssetsBase({AssetBundle? bundle}) =>
    _assetsBase ??= _resolveAssetsBase(bundle ?? rootBundle)
        .catchError((Object e) {
          _assetsBase = null;
          throw e;
        });

/// Bump when the fonts or icons in assets/map change, so phones copy again.
const _assetsVersion = 1;

Future<String> _resolveAssetsBase(AssetBundle bundle) async {
  if (kIsWeb) return Uri.base.resolve('assets/assets/map').toString();
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}/map-assets-v$_assetsVersion');
  final done = File('${dir.path}/.complete');
  if (!await done.exists()) {
    final manifest = await AssetManifest.loadFromAssetBundle(bundle);
    final keys = manifest.listAssets().where(
      (k) =>
          (k.startsWith('assets/map/fonts/') && k.endsWith('.pbf')) ||
          k.startsWith('assets/map/sprites/'),
    );
    for (final key in keys) {
      final data = await bundle.load(key);
      final file = File('${dir.path}/${key.substring('assets/map/'.length)}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    await done.writeAsString('$_assetsVersion');
  }
  return Uri.directory(dir.path).toString().replaceFirst(RegExp(r'/$'), '');
}
