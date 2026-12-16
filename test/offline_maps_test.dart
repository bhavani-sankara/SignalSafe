import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:pmtiles/pmtiles.dart';
import 'package:signalsafe/maps/offline_maps.dart';
import 'package:signalsafe/maps/pmtiles_writer.dart';
import 'package:signalsafe/maps/tile_math.dart';

const hyderabad = LatLng(17.385, 78.4867);
const srisailam = LatLng(16.0726, 78.8681);

List<int> fakeTile(int id) => utf8.encode('tile $id');

/// A pretend OpenFreeMap: a TileJSON at /planet and tiles inside a box at
/// zooms 0-[maxZoom]. Tiles whose id is divisible by 7 are "sea": identical
/// bytes, so the writer should store them once. Counts requests, how many
/// run at once, and the User-Agent each one sent.
class FakeTileServer {
  FakeTileServer({
    required this.west,
    required this.south,
    required this.east,
    required this.north,
    this.maxZoom = 10,
  });

  final double west, south, east, north;
  final int maxZoom;
  int requests = 0;
  int inFlight = 0;
  int mostInFlight = 0;
  final agents = <String?>{};

  /// Tile ids that fail this many more times before working.
  final failures = <int, int>{};
  bool down = false;
  List<int> Function(int id)? bytesFor;

  static const tileJson = 'https://tiles.example.org/planet';

  late final client = MockClient((req) async {
    requests++;
    agents.add(req.headers['User-Agent']);
    inFlight++;
    mostInFlight = max(mostInFlight, inFlight);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      if (down) return http.Response('', 503);
      if (req.url.toString() == tileJson) {
        return http.Response(
          jsonEncode({
            'tilejson': '3.0.0',
            'tiles': ['https://tiles.example.org/planet/v1/{z}/{x}/{y}.pbf'],
            'minzoom': 0,
            'maxzoom': maxZoom,
            'vector_layers': [
              {'id': 'transportation'},
            ],
          }),
          200,
        );
      }
      final p = req.url.pathSegments;
      final z = int.parse(p[2]), x = int.parse(p[3]);
      final y = int.parse(p[4].replaceAll('.pbf', ''));
      final id = ZXY(z, x, y).toTileId();
      final left = failures[id] ?? 0;
      if (left > 0) {
        failures[id] = left - 1;
        return http.Response('', 502);
      }
      final inside =
          z <= maxZoom &&
          x >= tileX(west, z) &&
          x <= tileX(east, z) &&
          y >= tileY(north, z) &&
          y <= tileY(south, z);
      if (!inside) return http.Response('', 404);
      final body =
          bytesFor?.call(id) ??
          (id % 7 == 0 ? utf8.encode('sea') : fakeTile(id));
      return http.Response.bytes(body, 200);
    } finally {
      inFlight--;
    }
  });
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
    late FakeTileServer server;

    setUp(() async {
      server = FakeTileServer(west: 77.5, south: 15.5, east: 79.5, north: 18);
      maps = OfflineMaps(
        tilesUrl: FakeTileServer.tileJson,
        folder: () async => Directory('${tmp.path}/maps'),
        client: server.client,
        retryDelay: Duration.zero,
      );
    });
    tearDown(() => maps.close());

    test(
      'plans a trip from the server description, fetching a sample',
      () async {
        final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
        expect(plan.maxZoom, 10); // capped at what the server has
        expect(plan.fullDetail, isTrue);
        expect(plan.tileIds, isNotEmpty);
        expect(plan.tileIds, orderedEquals([...plan.tileIds]..sort()));
        expect(plan.sample, isNotEmpty);
        expect(plan.sample.length, lessThan(plan.tileIds.length));
        expect(plan.estimatedBytes, greaterThan(0));
        expect(plan.sizeLabel, startsWith('About '));
        expect(plan.west, lessThan(78.4867));
        expect(plan.north, greaterThan(17.385));
        // Only the TileJSON and the sample, not the whole trip.
        expect(server.requests, 1 + plan.sample.length);
      },
    );

    test('estimate weights overview and street tiles separately', () async {
      int size(int id) => ZXY.fromTileId(id).z == 10 ? 100 : 2000;
      server.bytesFor = (id) => List.filled(size(id), 0)
        ..[0] = 0x1f
        ..[1] = 0x8b;
      final plan = await maps.plan([hyderabad, srisailam]);
      expect(
        plan.estimatedBytes,
        plan.tileIds.map(size).reduce((a, b) => a + b),
      );
      expect(server.mostInFlight, lessThanOrEqualTo(maxParallelRequests));
    });

    test(
      'a long trip drops street detail to stay within 3,000 tiles',
      () async {
        server = FakeTileServer(
          west: 60,
          south: 5,
          east: 100,
          north: 40,
          maxZoom: 14,
        );
        final long = OfflineMaps(
          tilesUrl: FakeTileServer.tileJson,
          folder: () async => Directory('${tmp.path}/maps'),
          client: server.client,
        );
        addTearDown(long.close);
        // Hyderabad to Delhi: about 1,250 km.
        final plan = await long.plan([hyderabad, const LatLng(28.61, 77.21)]);
        expect(plan.tileIds.length, lessThanOrEqualTo(maxTilesPerDownload));
        expect(plan.maxZoom, lessThan(14));
        expect(plan.maxZoom, greaterThanOrEqualTo(minDetailZoom));
        expect(plan.fullDetail, isFalse);

        // A short trip keeps full detail.
        final short = await long.plan([hyderabad, const LatLng(17.45, 78.38)]);
        expect(short.maxZoom, 14);
        expect(short.fullDetail, isTrue);

        // Too long even at the least useful detail: says so.
        await expectLater(
          long.plan([hyderabad, const LatLng(51.5, -0.12)], corridorKm: 50),
          throwsA(isA<MapTooBig>()),
        );
      },
    );

    test('downloads a trip into its own map file, 4 tiles at a time', () async {
      final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
      final before = server.requests;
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
      // The sample from planning isn't downloaded again.
      expect(
        server.requests - before,
        plan.tileIds.length - plan.sample.length,
      );
      expect(server.mostInFlight, lessThanOrEqualTo(maxParallelRequests));
      expect(server.mostInFlight, greaterThan(1));
      expect(server.agents, {mapUserAgent});

      final a = await PmTilesArchive.fromFile(saved.file, strict: true);
      expect(a.header.tileCompression, Compression.gzip);
      for (final id in plan.tileIds) {
        final want = id % 7 == 0 ? utf8.encode('sea') : fakeTile(id);
        expect((await a.tile(id)).bytes(), want, reason: 'tile $id');
      }
      final meta = await a.metadata as Map;
      expect(meta['name'], 'Hyderabad → Srisailam');
      expect(meta['attribution'], mapAttribution);
      expect(meta['vector_layers'], [
        {'id': 'transportation'},
      ]);
      await a.close();

      final list = await maps.saved();
      expect(list.single.name, 'Hyderabad → Srisailam');
      expect(list.single.savedAt, DateTime.utc(2026, 12, 1));
      expect(await maps.fileFor('trip/42'), isNotNull);

      await maps.delete('trip/42');
      expect(await maps.saved(), isEmpty);
    });

    test(
      'a tile that fails is retried; one that keeps failing saves nothing',
      () async {
        final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
        final flaky = plan.tileIds.firstWhere(
          (id) => !plan.sample.containsKey(id),
        );
        server.failures[flaky] = 2;
        final saved = await maps.download(plan, id: 'a', name: 'a');
        expect(saved.tileCount, plan.tileIds.length);

        server.failures[flaky] = 99;
        await expectLater(
          maps.download(plan, id: 'b', name: 'b'),
          throwsA(isA<MapServerError>()),
        );
        expect(await maps.fileFor('b'), isNull);
        final left = Directory('${tmp.path}/maps')
            .listSync()
            .map((f) => f.path);
        expect(left.where((p) => p.contains('/b.')), isEmpty);
      },
    );

    test('cancelling at the final progress event discards the map', () async {
      final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
      var cancelled = false;
      await expectLater(
        maps.download(plan, id: 'late', name: 'late',
          onProgress: (done, total) => cancelled = done == total,
          isCancelled: () => cancelled,
        ),
        throwsA(isA<MapDownloadCancelled>()),
      );
      expect(await maps.fileFor('late'), isNull);
    });

    test('stops at 50 MB and saves nothing', () async {
      final rnd = Random(1);
      // Incompressible 2 MB tiles: 26 of them pass the limit.
      server.bytesFor = (_) =>
          List.generate(2 * 1024 * 1024, (_) => rnd.nextInt(256));
      final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
      expect(plan.tileIds.length, greaterThan(26));
      await expectLater(
        maps.download(plan, id: 'big', name: 'big'),
        throwsA(isA<MapTooBig>()),
      );
      expect(await maps.fileFor('big'), isNull);
    });

    test(
      'a trip map only counts where it has map, not its whole box',
      () async {
        final plan = await maps.plan([hyderabad, srisailam], corridorKm: 5);
        final saved = await maps.download(plan, id: 'trip', name: 'trip');
        expect(saved.maxZoom, plan.maxZoom);

        // On the route: the trip map has it.
        expect(await maps.hasDetailAt(saved, hyderabad), isTrue);
        expect(await maps.hasDetailAt(saved, srisailam), isTrue);
        // Inside the box round the diagonal route but far from the road: the
        // file has nothing there, so the online map should draw it instead.
        const offRoute = LatLng(17.3, 78.9);
        expect(saved.covers(offRoute), isTrue);
        expect(await maps.hasDetailAt(saved, offRoute), isFalse);
        // Outside the box altogether.
        expect(
          await maps.hasDetailAt(saved, const LatLng(28.6, 77.2)),
          isFalse,
        );

        // The same answers after reading the map back from the folder.
        final listed = (await maps.saved()).single;
        expect(listed.maxZoom, plan.maxZoom);
        expect(await maps.hasDetailAt(listed, offRoute), isFalse);
        expect(await maps.hasDetailAt(listed, hyderabad), isTrue);
      },
    );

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
      expect(await maps.fileFor('x'), isNull);
      expect(Directory('${tmp.path}/maps').listSync(), isEmpty);
    });

    test('an unreachable server can be retried', () async {
      server.down = true;
      await expectLater(maps.plan([hyderabad]), throwsA(isA<MapServerError>()));
      server.down = false;
      expect((await maps.plan([hyderabad])).tileIds, isNotEmpty);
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
