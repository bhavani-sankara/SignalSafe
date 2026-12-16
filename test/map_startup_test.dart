import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/maps/map_style.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'startup and the first map share a complete copy of bundled assets',
    () async {
      final support = await Directory.systemTemp.createTemp('signalsafe-map-');
      addTearDown(() => support.delete(recursive: true));
      var requests = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          expect(call.method, 'getApplicationSupportDirectory');
          requests++;
          return support.path;
        },
      );

      final (base, style) = await (
        mapAssetsBase(),
        buildMapStyle(MapLook.light, const MapTiles.online()),
      ).wait;
      expect(requests, 1);
      expect(style, contains('$base/fonts'));
      expect(style, contains('$base/sprites'));
      final directory = Directory.fromUri(Uri.parse('$base/'));
      expect(File('${directory.path}/.complete').existsSync(), isTrue);
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final assets = manifest.listAssets().where(
        (key) =>
            key.startsWith('assets/map/sprites/') ||
            (key.startsWith('assets/map/fonts/') && key.endsWith('.pbf')),
      );
      expect(assets, isNotEmpty);
      for (final key in assets) {
        final file = File(
          '${directory.path}/${key.substring('assets/map/'.length)}',
        );
        expect(
          await file.readAsBytes(),
          await File(key).readAsBytes(),
          reason: key,
        );
      }
    },
  );
}
