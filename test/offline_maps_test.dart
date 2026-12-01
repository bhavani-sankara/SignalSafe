import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:pmtiles/pmtiles.dart';
import 'package:signalsafe/maps/offline_maps.dart';
import 'package:signalsafe/maps/pmtiles_writer.dart';
import 'package:signalsafe/maps/tile_math.dart';

const hyderabad = LatLng(17.385, 78.4867);
const srisailam = LatLng(16.0726, 78.8681);

List<int> fakeTile(int id) => utf8.encode('tile $id');

/// A pretend "world" covering a box at zooms 0-[maxZoom]. Tiles whose id is
/// divisible by 7 are "sea": identical bytes, so the writer should store
/// them once.
Future<File> makeWorld(
  Directory dir, {
  required double west,
  required double south,
  required double east,
  required double north,
  int maxZoom = 10,
}) async {
  final w = await PmTilesWriter.create(File('${dir.path}/world.scratch'));
  for (var z = 0; z <= maxZoom; z++) {
    for (var x = tileX(west, z); x <= tileX(east, z); x++) {
      for (var y = tileY(north, z); y <= tileY(south, z); y++) {
        final id = ZXY(z, x, y).toTileId();
        await w.add(id, id % 7 == 0 ? utf8.encode('sea') : fakeTile(id));
      }
    }
  }
  final file = File('${dir.path}/world.pmtiles');
  await w.finish(
    file,
    PmTilesInfo(
      tileCompression: 1,
      tileType: 1,
      minZoom: 0,
      maxZoom: maxZoom,
      west: west,
      south: south,
      east: east,
      north: north,
      metadata: const {
        'name': 'test world',
        'vector_layers': [
          {'id': 'roads'},
        ],
      },
    ),
  );
  return file;
}

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('maps_test'));
  tearDown(() async => tmp.delete(recursive: true));

  group('tile math', () {
    test('finds the same tiles as the standard slippy-map formula', () {
      expect(tileAt(hyderabad, 14), (z: 14, x: 11764, y: 7388));
      expect(tileAt(const LatLng(51.5007, -0.1246), 10), (
        z: 10,
        x: 511,
        y: 340,
      ));
      expect(tileAt(const LatLng(-33.8568, 151.2153), 12), (
        z: 12,
        x: 3768,
        y: 2457,
      ));
      expect(tileAt(const LatLng(0, 0), 0), (z: 0, x: 0, y: 0));
    });

    test('wraps the antimeridian and clamps the poles', () {
      expect(tileX(180, 3), 0);
      expect(tileX(-180, 3), 0);
      expect(tileX(179.99, 3), 7);
      expect(tileY(90, 4), 0);
      expect(tileY(-90, 4), 15);
    });

    test('a corridor covers every point of the route at every zoom', () {
      final route = [hyderabad, const LatLng(16.9, 78.6), srisailam];
      final tiles = corridorTiles(route, corridorKm: 3, maxZoom: 14).toSet();
      for (final p in densify(route, 500)) {
        for (var z = 0; z <= 14; z++) {
          expect(tiles, contains(tileAt(p, z)), reason: '$p at z$z');
        }
      }
      expect(tiles.where((t) => t.z == 0), hasLength(1));
    });

    test('stays a narrow band, not the whole bounding box', () {
      // A diagonal ~200 km trip: the box round it would be ~80x80 = 6400
      // tiles at z14. The 5 km band is a small fraction of that.
      final z14 = corridorTiles([hyderabad, srisailam], minZoom: 14).length;
      expect(z14, greaterThan(300));
      expect(z14, lessThan(2000));
    });

    test('a wider corridor is a superset', () {
      final narrow = corridorTiles(
        [hyderabad, srisailam],
        corridorKm: 2,
        maxZoom: 12,
      ).toSet();
      final wide = corridorTiles(
        [hyderabad, srisailam],
        corridorKm: 8,
        maxZoom: 12,
      ).toSet();
      expect(wide.containsAll(narrow), isTrue);
      expect(wide.length, greaterThan(narrow.length));
    });

    test('a trip across the date line takes the short way round', () {
      // Fiji: 179.9°E to 179.9°W is a short hop, not a trip round the world.
      final tiles = corridorTiles(
        const [LatLng(-17, 179.9), LatLng(-17, -179.9)],
        corridorKm: 2,
        minZoom: 10,
        maxZoom: 10,
      );
      final xs = tiles.map((t) => t.x).toSet();
      expect(xs, containsAll([0, 1023]));
      expect(xs.length, lessThan(6));
    });
  });

  group('PMTiles writer', () {
    test('round-trips through the pmtiles reader', () async {
      final w = await PmTilesWriter.create(File('${tmp.path}/a.scratch'));
      // Out of order on purpose, plus a duplicate id.
      for (final id in [9, 3, 4, 5, 1, 2, 3]) {
        await w.add(
          id,
          id == 4 || id == 5 ? utf8.encode('same') : fakeTile(id),
        );
      }
      final out = File('${tmp.path}/a.pmtiles');
      await w.finish(
        out,
        const PmTilesInfo(
          tileCompression: 1,
          tileType: 1,
          minZoom: 0,
          maxZoom: 2,
          west: 78,
          south: 16,
          east: 79,
          north: 18,
          metadata: {'name': 'A'},
        ),
      );
      expect(File('${tmp.path}/a.scratch').existsSync(), isFalse);

      final a = await PmTilesArchive.fromFile(out, strict: true);
      expect(a.header.numberOfAddressedTiles, 6);
      expect(a.header.numberOfTileContents, 5); // 4 and 5 share bytes
      expect(a.header.numberOfTileEntries, 5); // ...and one run entry
      expect(a.header.clustered, Clustered.clustered);
      expect(a.header.tileType, TileType.mvt);
      expect(a.header.minPosition.latitude, closeTo(16, 1e-6));
      expect(a.header.maxPosition.longitude, closeTo(79, 1e-6));
      expect(await a.metadata, {'name': 'A'});
      for (final id in [1, 2, 3, 9]) {
        expect((await a.tile(id)).bytes(), fakeTile(id));
      }
      expect(utf8.decode((await a.tile(5)).bytes()), 'same');
      expect(await a.lookup(6), isNull);
      await a.close();
    });

    test('moves the index into leaf pages when there are many tiles', () async {
      final w = await PmTilesWriter.create(File('${tmp.path}/b.scratch'));
      // Uneven gaps and sizes, like a real map, so the index doesn't
      // squeeze into the 16 KB root.
      final rnd = Random(1);
      final sizes = <int>[];
      var id = 0;
      final ids = <int>[];
      for (var i = 0; i < 30000; i++) {
        id += 1 + rnd.nextInt(40);
        ids.add(id);
        sizes.add(1 + rnd.nextInt(5000));
        await w.add(id, List.filled(sizes.last, i % 251));
      }
      final out = File('${tmp.path}/b.pmtiles');
      await w.finish(
        out,
        const PmTilesInfo(
          tileCompression: 1,
          tileType: 1,
          minZoom: 0,
          maxZoom: 8,
          west: 0,
          south: 0,
          east: 1,
          north: 1,
        ),
      );
      final a = await PmTilesArchive.fromFile(out, strict: true);
      expect(a.header.leafDirectoriesLength, greaterThan(0));
      for (final i in [0, 1, 4095, 4096, 17000, 29999]) {
        final bytes = (await a.tile(ids[i])).bytes();
        expect(bytes.length, sizes[i]);
        expect(bytes.first, i % 251);
      }
      if (ids[6] > ids[5] + 1) expect(await a.lookup(ids[5] + 1), isNull);
      await a.close();
    });
  });

  group('OfflineMaps', () {
    late OfflineMaps maps;
    late File world;

    setUp(() async {
      world = await makeWorld(
        tmp,
        west: 77.5,
        south: 15.5,
        east: 79.5,
        north: 18,
      );
      maps = OfflineMaps(
        worldUrl: world.path,
        folder: () async => Directory('${tmp.path}/maps'),
      );
    });
    tearDown(() => maps.close());

    test(
      'plans a trip from the world index without downloading tiles',
      () async {
        final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
        expect(plan.maxZoom, 10); // capped at what the world has
        expect(plan.missing, 0);
        expect(plan.tileIds, isNotEmpty);
        expect(plan.tileIds, orderedEquals([...plan.tileIds]..sort()));
        expect(plan.bytes, greaterThan(plan.tileIds.length * 3));
        expect(plan.west, lessThan(78.4867));
        expect(plan.north, greaterThan(17.385));
      },
    );

    test('counts tiles the world does not have', () async {
      // Runs off the east edge of the test world.
      final plan = await maps.plan([srisailam, const LatLng(16, 80.5)]);
      expect(plan.missing, greaterThan(0));
    });

    test('downloads a trip into its own map file', () async {
      final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
      final progress = <int>[];
      final saved = await maps.download(
        plan,
        id: 'trip/42',
        name: 'Hyderabad → Srisailam',
        onProgress: (done, total) => progress.add(done),
        now: DateTime.utc(2026, 12, 1),
      );
      expect(saved.id, 'trip_42');
      expect(saved.tileCount, plan.tileIds.length);
      expect(progress.last, plan.tileIds.length);
      expect(saved.sizeBytes, lessThan(world.lengthSync()));

      final a = await PmTilesArchive.fromFile(saved.file, strict: true);
      for (final id in plan.tileIds) {
        final want = id % 7 == 0 ? utf8.encode('sea') : fakeTile(id);
        expect((await a.tile(id)).bytes(), want, reason: 'tile $id');
      }
      final meta = await a.metadata as Map;
      expect(meta['name'], 'Hyderabad → Srisailam');
      expect(meta['attribution'], mapAttribution);
      expect(meta['vector_layers'], [
        {'id': 'roads'},
      ]);
      await a.close();

      final list = await maps.saved();
      expect(list.single.name, 'Hyderabad → Srisailam');
      expect(list.single.savedAt, DateTime.utc(2026, 12, 1));
      expect(await maps.fileFor('trip/42'), isNotNull);

      await maps.delete('trip/42');
      expect(await maps.saved(), isEmpty);
    });

    test('a trip map only counts where it has map, not its whole box', () async {
      final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
      final saved = await maps.download(plan, id: 'trip', name: 'trip');
      expect(saved.maxZoom, plan.maxZoom);

      // On the route: the trip map has it.
      expect(await maps.hasDetailAt(saved, hyderabad), isTrue);
      expect(await maps.hasDetailAt(saved, srisailam), isTrue);
      // Inside the box round the diagonal route but far from the road: the
      // file has nothing there, so the world map should draw it instead.
      const offRoute = LatLng(17.3, 78.9);
      expect(saved.covers(offRoute), isTrue);
      expect(await maps.hasDetailAt(saved, offRoute), isFalse);
      // Outside the box altogether.
      expect(await maps.hasDetailAt(saved, const LatLng(28.6, 77.2)), isFalse);

      // The same answers after reading the map back from the folder.
      final listed = (await maps.saved()).single;
      expect(listed.maxZoom, plan.maxZoom);
      expect(await maps.hasDetailAt(listed, offRoute), isFalse);
      expect(await maps.hasDetailAt(listed, hyderabad), isTrue);
    });

    test('tells listeners when a trip map is saved or deleted', () async {
      var changes = 0;
      final sub = maps.changes.listen((_) => changes++);
      final plan = await maps.plan([hyderabad]);
      await maps.download(plan, id: 'a', name: 'a');
      await maps.delete('a');
      await maps.delete('a'); // nothing left to delete: no change
      await pumpEventQueue();
      expect(changes, 2);
      await sub.cancel();
    });

    test('a cancelled download leaves nothing behind', () async {
      final plan = await maps.plan([hyderabad, srisailam]);
      await expectLater(
        maps.download(plan, id: 'x', name: 'x', isCancelled: () => true),
        throwsA(isA<MapDownloadCancelled>()),
      );
      final left = Directory('${tmp.path}/maps').listSync();
      expect(left, isEmpty);
    });

    test('a broken world link can be retried', () async {
      var calls = 0;
      final flaky = OfflineMaps(
        worldUrl: world.path,
        folder: () async => Directory('${tmp.path}/maps'),
        open: (p) async {
          if (calls++ == 0) throw const SocketException('no signal');
          return PmTilesArchive.fromFile(File(p));
        },
      );
      await expectLater(
        flaky.plan([hyderabad]),
        throwsA(isA<SocketException>()),
      );
      expect((await flaky.plan([hyderabad])).tileIds, isNotEmpty);
      await flaky.close();
    });
  });

  test('tile hash is standard 32-bit FNV-1a on every platform', () {
    expect(fnv1a32(utf8.encode('')), 0x811c9dc5);
    expect(fnv1a32(utf8.encode('a')), 0xe40c292c);
    expect(fnv1a32(utf8.encode('foobar')), 0xbf9cf968);
  });

  test('formats sizes for people', () {
    expect(formatBytes(900), '900 B');
    expect(formatBytes(4 * 1024 * 1024 + 300000), '4.3 MB');
    expect(formatBytes(38 * 1024 * 1024), '38 MB');
    expect(formatBytes(120 * 1024 * 1024 * 1024), '120.0 GB');
  });
}
