// The search / route client, against a fake server function.

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/places_and_routes.dart';

void main() {
  final calls = <(String, Map<String, dynamic>)>[];
  late dynamic reply;
  final api = PlacesAndRoutes((name, body) async {
    calls.add((name, body));
    return reply;
  });

  setUp(calls.clear);

  test('search sends where you are and reads the places', () async {
    reply = {
      'places': [
        {
          'id': 'N1',
          'name': 'Srisailam',
          'subtitle': 'Nandyal, Andhra Pradesh, India',
          'category': 'town',
          'lat': 16.0733,
          'lng': 78.8687,
        },
      ],
      'source': 'Geoapify',
    };
    final hits = await api.search(
      ' srisail ',
      near: const LatLng(17.44, 78.35),
    );
    expect(calls.single.$1, 'search');
    expect(calls.single.$2, {
      'q': 'srisail',
      'limit': 8,
      'lat': 17.44,
      'lng': 78.35,
    });
    expect(hits.single.name, 'Srisailam');
    expect(hits.single.point, const LatLng(16.0733, 78.8687));
    expect(hits.single.source, 'Geoapify');
  });

  test('no call for one letter, and no location when unknown', () async {
    expect(await api.search('s'), isEmpty);
    expect(calls, isEmpty);
    reply = {'places': []};
    await api.search('london');
    expect(calls.single.$2.containsKey('lat'), isFalse);
  });

  test('routes come back as lines with steps', () async {
    reply = {
      'routes': [
        {
          'distanceKm': 182.3,
          'durationMin': 217,
          'points': [
            [17.44, 78.35],
            [16.07, 78.87],
          ],
          'steps': [
            {'text': 'Head south', 'distanceKm': 1.2},
          ],
        },
      ],
    };
    final routes = await api.route(
      const LatLng(17.44, 78.35),
      const LatLng(16.07, 78.87),
    );
    expect(calls.single.$2['mode'], 'car');
    expect(routes.single.durationMin, 217);
    expect(routes.single.points.last, const LatLng(16.07, 78.87));
    expect(routes.single.steps.single.text, 'Head south');
  });

  test('nearest help by road, fastest first', () async {
    reply = {
      'byRoad': true,
      'help': [
        {
          'id': 'b',
          'kind': 'hospital',
          'name': 'Area Hospital',
          'subtitle': '',
          'lat': 16.388,
          'lng': 78.761,
          'distance_m': 6000,
          'roadKm': 6.4,
          'driveMin': 8,
        },
        {
          'id': 'c',
          'kind': 'police',
          'name': 'Outpost',
          'subtitle': '',
          'lat': 16.4,
          'lng': 78.7,
          'distance_m': 1000,
        },
      ],
    };
    final help = await api.nearestHelp(
      const LatLng(16.39, 78.76),
      kinds: ['hospital', 'police'],
    );
    expect(calls.single.$1, 'nearest-help');
    expect(help.first.driveMin, 8);
    expect(help.last.driveMin, isNull);
    expect(help.last.straightKm, 1.0);
  });

  test('distance labels', () {
    const a = LatLng(17.44, 78.35);
    expect(distanceLabel(a, const LatLng(17.4445, 78.35)), '500 m');
    expect(distanceLabel(a, const LatLng(17.47, 78.35)), '3.3 km');
    expect(distanceLabel(a, const LatLng(16.07, 78.87)), '161 km');
  });
}
