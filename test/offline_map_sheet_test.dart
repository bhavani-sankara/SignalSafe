import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/features/map/offline_map_sheet.dart';
import 'package:signalsafe/maps/offline_maps.dart';

// The download itself is tested against a real PMTiles file in
// offline_maps_test.dart; here a fake stands in so the sheet's steps can be
// driven frame by frame.
class FakeMaps extends OfflineMaps {
  FakeMaps({this.failPlan = false, this.failDownload = false})
    : super(tilesUrl: 'fake', folder: () async => Directory('/nonexistent'));

  bool failPlan;
  bool failDownload;
  bool tooLong = false;
  MapPackPlan next = plan1;
  final saves = <String, SavedMap>{};

  static const plan1 = MapPackPlan(
    tileIds: [1, 2, 3, 4],
    estimatedBytes: 38 * 1024 * 1024,
    minZoom: 0,
    maxZoom: 14,
    fullDetail: true,
    west: 78,
    south: 16,
    east: 79,
    north: 17.5,
  );

  @override
  Future<MapPackPlan> plan(
    List<LatLng> route, {
    double corridorKm = 5,
    int maxZoom = defaultMaxZoom,
  }) async {
    if (failPlan) throw const SocketException('no signal');
    if (tooLong) throw const MapTooBig();
    return next;
  }

  @override
  Future<SavedMap> download(
    MapPackPlan plan, {
    required String id,
    required String name,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
    DateTime? now,
  }) async {
    for (var i = 1; i <= plan.tileIds.length; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (isCancelled?.call() ?? false) throw const MapDownloadCancelled();
      if (failDownload && i == 3) throw const SocketException('dropped');
      onProgress?.call(i, plan.tileIds.length);
    }
    return saves[id] = SavedMap(
      id: id,
      name: name,
      file: File('/x/$id.pmtiles'),
      sizeBytes: 31 * 1024 * 1024,
      savedAt: now,
      tileCount: plan.tileIds.length,
    );
  }

  @override
  Future<List<SavedMap>> saved() async => saves.values.toList();

  @override
  Future<void> delete(String id) async => saves.remove(id);
}

void main() {
  Future<void> open(WidgetTester tester, FakeMaps maps) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OfflineMapSheet(
            maps: maps,
            id: tripMapId('gachibowli', 'srisailam', 'nh765'),
            name: 'Gachibowli to Srisailam',
            route: const [LatLng(17.4, 78.4), LatLng(16.07, 78.87)],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('shows the size first, downloads, then offers delete', (
    tester,
  ) async {
    final maps = FakeMaps();
    await open(tester, maps);
    expect(find.text('About 38 MB download'), findsOneWidget);
    expect(find.text(mapAttribution), findsOneWidget);
    expect(tripMapId('a', 'b', 'c'), 'trip_a_b_c');

    await tester.tap(find.text('Download map'));
    await tester.pump(const Duration(milliseconds: 25));
    expect(find.textContaining('Downloading…'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Map saved on this phone · 31 MB'), findsOneWidget);
    expect(maps.saves.keys, ['trip_gachibowli_srisailam_nh765']);

    await tester.tap(find.text('Delete map'));
    await tester.pump();
    await tester.pump();
    expect(maps.saves, isEmpty);
    expect(find.text('Download map'), findsOneWidget);
  });

  testWidgets('an already saved map opens as saved', (tester) async {
    final maps = FakeMaps();
    final id = tripMapId('gachibowli', 'srisailam', 'nh765');
    maps.saves[id] = SavedMap(
      id: id,
      name: 'Gachibowli to Srisailam',
      file: File('/x/$id.pmtiles'),
      sizeBytes: 31 * 1024 * 1024,
      savedAt: null,
      tileCount: 4,
    );
    await open(tester, maps);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Map saved on this phone · 31 MB'), findsOneWidget);
  });

  testWidgets('cancel goes back to the size step', (tester) async {
    final maps = FakeMaps();
    await open(tester, maps);
    await tester.tap(find.text('Download map'));
    await tester.pump(const Duration(milliseconds: 15));
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Download map'), findsOneWidget);
    expect(maps.saves, isEmpty);
  });

  testWidgets('no server or a dropped download is said plainly', (
    tester,
  ) async {
    final maps = FakeMaps(failPlan: true);
    await open(tester, maps);
    expect(
      find.textContaining('Couldn\'t reach the map server'),
      findsOneWidget,
    );

    maps.failPlan = false;
    maps.failDownload = true;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Download map'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Nothing was saved'), findsOneWidget);
    expect(maps.saves, isEmpty);
  });

  testWidgets('a long trip says it saves less street detail', (tester) async {
    final maps = FakeMaps()
      ..next = const MapPackPlan(
        tileIds: [1, 2],
        estimatedBytes: 12 * 1024 * 1024,
        minZoom: 0,
        maxZoom: 12,
        fullDetail: false,
        west: 70,
        south: 10,
        east: 80,
        north: 20,
      );
    await open(tester, maps);
    expect(find.text('About 12 MB download'), findsOneWidget);
    expect(
      find.textContaining('closest street detail is left out'),
      findsOneWidget,
    );
  });

  testWidgets('a trip too long for one download says so, no retry', (
    tester,
  ) async {
    final maps = FakeMaps()..tooLong = true;
    await open(tester, maps);
    expect(find.textContaining('too long to save'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });
}
