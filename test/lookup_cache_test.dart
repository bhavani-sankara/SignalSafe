// Recent searches and routes, remembered in memory and on the phone.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/lookup_cache.dart';
import 'package:signalsafe/backend/places_and_routes.dart';
import 'package:signalsafe/core/models.dart';

void main() {
  var now = DateTime(2026, 12, 3, 20);
  DateTime clock() => now;

  setUp(() => now = DateTime(2026, 12, 3, 20));

  group('LookupCache', () {
    test('answers until the entry is older than asked for', () async {
      final c = LookupCache(clock: clock);
      c.put('a', {'x': 1});
      expect(await c.get('a', const Duration(minutes: 5)), {'x': 1});
      now = now.add(const Duration(minutes: 6));
      expect(await c.get('a', const Duration(minutes: 5)), isNull);
    });

    test('drops the least recently saved past the limit', () async {
      final c = LookupCache(maxEntries: 2, clock: clock);
      c
        ..put('a', 1)
        ..put('b', 2)
        ..put('a', 1) // saved again: now the newest
        ..put('c', 3);
      const day = Duration(days: 1);
      expect(c.peek('b', day), isNull);
      expect(c.peek('a', day), 1);
      expect(c.peek('c', day), 3);
    });

    test('survives a restart through its file', () async {
      final file = MemoryCacheFile();
      final first = LookupCache(file: file, clock: clock)
        ..put('a', {'x': 1})
        ..put('a', {'x': 2});
      await first.flush();
      expect(jsonDecode(file.text!)['entries'], hasLength(1));

      final second = LookupCache(file: file, clock: clock);
      expect(second.peek('a', const Duration(days: 1)), isNull); // not read yet
      expect(await second.get('a', const Duration(days: 1)), {'x': 2});
    });

    test('a broken file means starting empty, not crashing', () async {
      final c = LookupCache(file: MemoryCacheFile('{not json'), clock: clock);
      expect(await c.get('a', const Duration(days: 1)), isNull);
      c.put('a', 1);
      expect(await c.get('a', const Duration(days: 1)), 1);
    });

    test('clear forgets everything, on the phone too', () async {
      final file = MemoryCacheFile();
      final c = LookupCache(file: file, clock: clock)..put('a', 1);
      await c.clear();
      expect(file.text, isNull);
      expect(c.peek('a', const Duration(days: 1)), isNull);
    });
  });

  group('PlacesAndRoutes with caches', () {
    late List<String> calls;
    late PlacesAndRoutes api;
    late LookupCache searches, routes;
    dynamic searchReply;

    setUp(() {
      calls = [];
      searches = LookupCache(clock: clock);
      routes = LookupCache(clock: clock);
      searchReply = {
        'places': [
          {
            'id': 'N1',
            'name': 'Charminar',
            'subtitle': 'Hyderabad',
            'category': 'attraction',
            'lat': 17.3616,
            'lng': 78.4747,
          },
        ],
        'source': 'Geoapify',
      };
      api = PlacesAndRoutes(
        (name, body) async {
          calls.add(name);
          if (name == 'search') return searchReply;
          return {
            'mode': body['mode'],
            'routes': [
              {
                'distanceKm': 20.4,
                'durationMin': 48,
                'points': [
                  [17.44, 78.349],
                  [17.3616, 78.4747],
                ],
                'steps': [
                  {'text': 'Head east', 'distanceKm': 20.4},
                ],
              },
            ],
          };
        },
        searches: searches,
        routes: routes,
      );
    });

    const here = LatLng(17.4401, 78.3489);

    test('the same search again needs no call', () async {
      await api.search('Charminar', near: here);
      // Different case and spacing, a few hundred metres away: same search.
      final again = await api.search(
        ' charminar ',
        near: const LatLng(17.442, 78.351),
      );
      expect(calls, ['search']);
      expect(again.single.name, 'Charminar');
      expect(again.single.source, 'Geoapify');
    });

    test('a known search shows on the keystroke itself', () async {
      expect(api.searchedBefore('charminar', near: here), isNull);
      await api.search('charminar', near: here);
      expect(
        api.searchedBefore('Charminar', near: here)!.single.name,
        'Charminar',
      );
    });

    test('the same text in another city is a new search', () async {
      await api.search('station', near: here);
      await api.search('station', near: const LatLng(28.61, 77.21)); // Delhi
      expect(calls, ['search', 'search']);
    });

    test('searches are asked again after three days', () async {
      await api.search('charminar', near: here);
      now = now.add(const Duration(days: 3, minutes: 1));
      await api.search('charminar', near: here);
      expect(calls, ['search', 'search']);
    });

    test('the same trip again needs no call, GPS wobble included', () async {
      const to = LatLng(17.3616, 78.4747);
      await api.route(here, to);
      final again = await api.route(const LatLng(17.4402, 78.3491), to);
      expect(calls, ['route']);
      expect(again.single.durationMin, 48);
      for (final mode in RoadMode.values) {
        final options = TripOptions(mode: mode);
        await api.route(here, to, options: options);
        final cached = await api.route(here, to, options: options);
        expect(cached.single.options.mode, mode);
      }
      expect(calls, List.filled(RoadMode.values.length, 'route'));
    });

    test('two taps while the first is on its way share one call', () async {
      const to = LatLng(17.3616, 78.4747);
      final both = await Future.wait([
        api.route(here, to),
        api.route(here, to),
      ]);
      expect(calls, ['route']);
      expect(both[1].single.distanceKm, 20.4);
    });

    test('failures are not remembered', () async {
      var fail = true;
      final flaky = PlacesAndRoutes((name, body) async {
        calls.add(name);
        if (fail) throw Exception('offline');
        return searchReply;
      }, searches: searches);
      await expectLater(flaky.search('charminar', near: here), throwsException);
      fail = false;
      await flaky.search('charminar', near: here);
      expect(calls, ['search', 'search']);
    });
  });
}
