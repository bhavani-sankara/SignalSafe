import 'dart:convert';
import 'dart:io';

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

  group('pickTiles', () {
    test('uses the trip map on the phone when it covers the view', () {
      final tiles = pickTiles(
        center: const LatLng(16.8, 78.5),
        saved: [trip],
        worldUrl: 'https://maps.example.com/world.pmtiles',
      );
      expect(tiles, isA<VectorTiles>());
      tiles as VectorTiles;
      expect(tiles.onDevice, isTrue);
      expect(tiles.pmtilesUrl, 'file:///maps/trip.pmtiles');
    });

    test('uses the world map online outside saved trips', () {
      final tiles = pickTiles(
        center: const LatLng(28.6, 77.2),
        saved: [trip],
        worldUrl: 'https://maps.example.com/world.pmtiles',
      );
      expect(
        tiles,
        const MapTiles.vector('https://maps.example.com/world.pmtiles'),
      );
    });

    test('falls back to development tiles only when no world map is set', () {
      expect(
        pickTiles(center: const LatLng(28.6, 77.2), saved: [], worldUrl: ''),
        isA<DevelopmentTiles>(),
      );
      // A saved trip still wins where it covers the view.
      expect(
        pickTiles(
          center: const LatLng(16.8, 78.5),
          saved: [trip],
          worldUrl: '',
        ),
        isA<VectorTiles>(),
      );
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
      expect(style['glyphs'], '{{GLYPHS}}');
      expect(style['sprite'], '{{SPRITES}}/${look.name}');
      expect(style['sources']['protomaps']['url'], '{{TILES}}');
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
}
