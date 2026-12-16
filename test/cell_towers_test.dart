import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/maps/cell_towers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (city, point) in const [
    ('Pragathi Nagar', LatLng(17.52, 78.40)),
    ('Mumbai', LatLng(19.08, 72.88)),
    ('Delhi', LatLng(28.61, 77.21)),
  ]) {
    test('$city sites load offline and rank by distance', () async {
      final lookup = CellTowerLookup(
        MockClient((_) async => fail('Unexpected network request')),
      );
      final towers = await lookup.nearby(point);
      expect(towers, isNotEmpty);
      expect(towers.map((t) => t.id).toSet(), hasLength(towers.length));
      final distances = towers
          .map((t) => const Distance()(point, t.point))
          .toList();
      expect(distances, orderedEquals([...distances]..sort()));
      expect(distances.last, lessThanOrEqualTo(15000));
    });
  }

  test('Overpass failures are retryable and do not cache empty data', () async {
    var calls = 0;
    final lookup = CellTowerLookup(
      MockClient((request) async {
        expect(request.headers['User-Agent'], startsWith('SignalSafe/'));
        expect(request.headers['Accept'], 'application/json');
        calls++;
        if (calls == 1) return http.Response('Too busy', 502);
        if (calls == 2) {
          return http.Response('{"elements":[],"remark":"timeout"}', 200);
        }
        return http.Response(
          '{"elements":[{"type":"node","id":1,"lat":51.5,"lon":0}]}',
          200,
        );
      }),
    );
    const here = LatLng(51.5, 0);
    await expectLater(lookup.nearby(here), throwsStateError);
    await expectLater(lookup.nearby(here), throwsFormatException);
    expect((await lookup.nearby(here)).single.point, here);
    expect((await lookup.nearby(here)).single.point, here);
    expect(calls, 3);
  });

  test('parses nodes and way centers, skips invalid and duplicate sites', () {
    final towers = parseCellTowers('''
{"elements":[
{"type":"node","id":1,"lat":17.4,"lon":78.4,"tags":{"operator":"Jio"}},
{"type":"node","id":1,"lat":17.4,"lon":78.4},
{"type":"way","id":1,"center":{"lat":17.5,"lon":78.5},"tags":{"name":"Site"}},
{"type":"node","id":2,"lat":100,"lon":78}
]}
''');
    expect(towers.length, 2);
    expect(towers.first.operatorName, 'Jio');
    expect(towers.first.name, 'Cell tower');
    expect(towers.last.name, 'Site');
    expect(towers.last.point.latitude, 17.5);
  });

  test('empty results do not invent towers', () {
    expect(parseCellTowers('{"elements":[]}'), isEmpty);
  });
}
