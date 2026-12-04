import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/maps/map_style.dart';
import 'package:signalsafe/maps/offline_maps.dart';

SavedMap _saved(String id, MapBounds bounds) => SavedMap(
  id: id,
  name: id,
  file: File('/maps/$id.pmtiles'),
  sizeBytes: 1,
  savedAt: null,
  tileCount: 1,
  bounds: bounds,
);

void main() {
  final trip = _saved('trip', (west: 78, south: 16, east: 79, north: 17.5));

  const online = 'https://tiles.example.org/planet';

  group('pickTiles', () {
    test('uses the trip map on the phone when it covers the view', () async {
      final tiles = await pickTiles(
        center: const LatLng(16.8, 78.5),
        saved: [trip],
        onlineUrl: online,
      );
      expect(tiles.onDevice, isTrue);
      expect(tiles.url, 'file:///maps/trip.pmtiles');
      expect(tiles.sourceUrl, 'pmtiles://file:///maps/trip.pmtiles');
    });

    test('uses OpenFreeMap online outside saved trips', () async {
      final tiles = await pickTiles(
        center: const LatLng(28.6, 77.2),
        saved: [trip],
        onlineUrl: online,
      );
      expect(tiles, const MapTiles.online(online));
      expect(tiles.onDevice, isFalse);
      // The style points straight at the TileJSON.
      expect(tiles.sourceUrl, online);
    });

    test('online tiles are OpenFreeMap unless a build says otherwise', () {
      expect(const MapTiles.online().url, openFreeMapUrl);
      expect(mapTilesUrl, openFreeMapUrl);
    });

    test('skips a trip map with nothing at the view, inside its box', () async {
      // The box round a diagonal trip is mostly empty: only the strip along
      // the road is saved. Drawing the trip file there would be blank.
      final tiles = await pickTiles(
        center: const LatLng(16.8, 78.5),
        saved: [trip],
        onlineUrl: online,
        hasDetail: (_, _) async => false,
      );
      expect(tiles, const MapTiles.online(online));
    });

    test('takes the next saved trip that has map at the view', () async {
      final other = _saved('other', (west: 78, south: 16, east: 79, north: 18));
      final tiles = await pickTiles(
        center: const LatLng(16.8, 78.5),
        saved: [trip, other],
        onlineUrl: online,
        hasDetail: (m, _) async => m.id == 'other',
      );
      expect(tiles.url, 'file:///maps/other.pmtiles');
    });
  });

  test('a saved map without known bounds covers nothing', () {
    final m = SavedMap(
      id: 'x',
      name: 'x',
      file: File('/maps/x.pmtiles'),
      sizeBytes: 1,
      savedAt: null,
      tileCount: 1,
    );
    expect(m.covers(const LatLng(0, 0)), isFalse);
  });

  for (final look in MapLook.values) {
    test('the ${look.name} style only asks for fonts the app ships', () {
      final style = jsonDecode(
        File('assets/map/style-${look.name}.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(style['glyphs'], '{{GLYPHS}}/{fontstack}/{range}.pbf');
      expect(style['sprite'], '{{SPRITES}}/${look.name}');
      expect(style['sources']['openmaptiles']['url'], '{{TILES}}');
      final fonts = <String>{};
      void collect(Object? v) {
        if (v is String && v.startsWith('NotoSans')) fonts.add(v);
        if (v is List) v.forEach(collect);
      }

      for (final layer in style['layers'] as List) {
        collect((layer['layout'] as Map?)?['text-font']);
      }
      expect(fonts, isNotEmpty);
      for (final f in fonts) {
        expect(
          File('assets/map/fonts/$f/0-255.pbf').existsSync(),
          isTrue,
          reason: '$f is missing',
        );
      }
      expect(
        File('assets/map/sprites/${look.name}@2x.png').existsSync(),
        isTrue,
      );
    });
  }

  for (final look in MapLook.values) {
    test('the ${look.name} style only uses icons the app ships', () {
      final style = jsonDecode(
        File('assets/map/style-${look.name}.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final icons = (jsonDecode(
        File('assets/map/sprites/${look.name}.json').readAsStringSync(),
      ) as Map<String, dynamic>).keys.toSet();
      final big = (jsonDecode(
        File('assets/map/sprites/${look.name}@2x.json').readAsStringSync(),
      ) as Map<String, dynamic>).keys.toSet();
      expect(big, icons);

      final used = <String>{};
      for (final layer in style['layers'] as List) {
        final image = (layer['layout'] as Map?)?['icon-image'];
        if (image is String) used.add(image);
        // ['match', ['get', 'class'], in, out, in, out, …, fallback]
        if (image is List && image.first == 'match') {
          for (var i = 3; i < image.length; i += 2) {
            used.add(image[i] as String);
          }
          used.add(image.last as String);
        }
        // Road number shields: one icon per number length.
        if (image is List && image.first == 'concat') {
          for (var n = 1; n <= 5; n++) {
            used.add('generic_shield-${n}char');
          }
        }
      }
      expect(used, containsAll(['hospital', 'police', 'fuel', 'pharmacy']));
      expect(icons, containsAll(used));
    });
  }

  group('label colours', () {
    double luminance(String hex) {
      final v = int.parse(hex.substring(1), radix: 16);
      double c(int x) {
        final s = x / 255;
        return s <= 0.03928
            ? s / 12.92
            : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
      }

      return 0.2126 * c(v >> 16 & 0xFF) +
          0.7152 * c(v >> 8 & 0xFF) +
          0.0722 * c(v & 0xFF);
    }

    Map<String, dynamic> layer(String look, String id) {
      final style = jsonDecode(
        File('assets/map/style-$look.json').readAsStringSync(),
      );
      return (style['layers'] as List).cast<Map<String, dynamic>>().firstWhere(
        (l) => l['id'] == id,
      );
    }

    test('dark map place names stand out from the navy (contrast 12:1+)', () {
      final bg = luminance(
        layer('dark', 'background')['paint']['background-color'] as String,
      );
      for (final id in ['place-city', 'place-town', 'place-village']) {
        final text = luminance(
          layer('dark', id)['paint']['text-color'] as String,
        );
        expect((text + 0.05) / (bg + 0.05), greaterThan(12), reason: id);
      }
      final hood = luminance(
        layer('dark', 'place-neighbourhood')['paint']['text-color'] as String,
      );
      expect((hood + 0.05) / (bg + 0.05), greaterThan(7));
    });

    test('light map labels are unchanged', () {
      expect(layer('light', 'place-city')['paint']['text-color'], '#3C4043');
      expect(layer('light', 'place-city')['paint']['text-halo-width'], 1.4);
    });
  });
}
