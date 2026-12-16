// The map's look and where its tiles come from.
//
// The styles are Signal Safe's own, for OpenMapTiles vector tiles (built by
// tool/map-style, saved in assets/map/). They draw the same tiles online
// (OpenFreeMap) and offline (a trip map saved on the phone), so the map looks
// the same with or without signal.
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

/// Where the map's tiles come from: OpenFreeMap online, or a trip map saved
/// on the phone.
final class MapTiles {
  const MapTiles.online([this.url = mapTilesUrl]) : onDevice = false;

  /// A trip map file on the phone.
  MapTiles.onDevice(String path)
    : url = Uri.file(path).toString(),
      onDevice = true;

  /// The tile server's TileJSON (`https://…/planet`), or `file:///…/trip.pmtiles`.
  final String url;

  /// True when the tiles come from a trip map saved on the phone.
  final bool onDevice;

  /// What the style's source points at.
  String get sourceUrl => onDevice ? 'pmtiles://$url' : url;

  @override
  bool operator ==(Object other) => other is MapTiles && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Picks the tiles for a map looking at [center].
///
/// A trip map on the phone wins wherever it has map at [center]: it needs no
/// signal and holds the same tiles as the server. Elsewhere the tiles come
/// online from OpenFreeMap (MapLibre keeps recently seen tiles in its cache).
///
/// [hasDetail] says whether a trip map really has map at a point, not just
/// inside the box round the trip (see [OfflineMaps.hasDetailAt]). Without it
/// the box decides.
Future<MapTiles> pickTiles({
  required LatLng? center,
  required List<SavedMap> saved,
  String onlineUrl = mapTilesUrl,
  Future<bool> Function(SavedMap map, LatLng point)? hasDetail,
}) async {
  if (center != null && !kIsWeb) {
    for (final m in saved) {
      if (!m.covers(center)) continue;
      if (hasDetail != null && !await hasDetail(m, center)) continue;
      return MapTiles.onDevice(m.file.path);
    }
  }
  return MapTiles.online(onlineUrl);
}

// Only the two bundled online styles are shared. Offline styles contain
// paths specific to a downloaded region and must follow its file lifecycle.
final _onlineStyles = <MapLook, Future<String>>{};

Future<String> onlineMapStyle(MapLook look) =>
    _onlineStyles.putIfAbsent(look, () async {
      try {
        return await buildMapStyle(look, const MapTiles.online());
      } catch (_) {
        _onlineStyles.remove(look);
        rethrow;
      }
    });

/// Builds the MapLibre style document for [look] drawn from [tiles].
Future<String> buildMapStyle(
  MapLook look,
  MapTiles tiles, {
  AssetBundle? bundle,
}) async {
  final (base, json) = await (
    mapAssetsBase(bundle: bundle),
    (bundle ?? rootBundle).loadString('assets/map/style-${look.name}.json'),
  ).wait;
  return json
      .replaceAll('{{TILES}}', tiles.sourceUrl)
      .replaceAll('{{GLYPHS}}', '$base/fonts')
      .replaceAll('{{SPRITES}}', '$base/sprites');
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
    // Bound simultaneous reads and writes on first install. Only mark the
    // assets complete after every worker has finished successfully.
    final pending = keys.iterator;
    final folders = <String, Future<Directory>>{};
    Future<void> copyFiles() async {
      while (pending.moveNext()) {
        final key = pending.current;
        final file = File('${dir.path}/${key.substring('assets/map/'.length)}');
        await folders.putIfAbsent(
          file.parent.path,
          () => file.parent.create(recursive: true),
        );
        final data = await bundle.load(key);
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
      }
    }
    await Future.wait(List.generate(4, (_) => copyFiles()));
    await done.writeAsString('$_assetsVersion');
  }
  return Uri.directory(dir.path).toString().replaceFirst(RegExp(r'/$'), '');
}
