import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/offline_pack.dart';

void main() {
  final reply = {
    'version': 1,
    'made_at': '2026-12-01T03:00:00+05:30',
    'help': [
      {
        'id': 'h1',
        'kind': 'fuel',
        'name': 'HP Fuel',
        'subtitle': '',
        'lat': 17.0,
        'lng': 78.5,
        'along': 0.2,
      },
      {
        'id': 'h2',
        'kind': 'hospital',
        'name': 'Area Hospital Achampet',
        'subtitle': '24h',
        'lat': 16.388,
        'lng': 78.761,
        'along': 0.6,
      },
    ],
    'landmarks': [
      ['Sri Bhramaramba temple', 'place_of_worship', 3, 16.0733, 78.8687],
      ['Mannanur', 'village', 2, 16.35, 78.73],
    ],
    'reports': [],
  };

  test('fetch sends the line as [lng, lat] and reads the pack', () async {
    late Map<String, dynamic> sent;
    final packs = OfflinePacks((fn, p) async {
      expect(fn, 'offline_pack');
      sent = p;
      return reply;
    });
    final pack = await packs.fetch(const [
      LatLng(17.44, 78.35),
      LatLng(16.07, 78.87),
    ]);
    expect(sent['route'], [
      [78.35, 17.44],
      [78.87, 16.07],
    ]);
    expect(pack.help.length, 2);
    expect(pack.landmarks.first.notable, 3);
    expect(pack.madeAt.toUtc(), DateTime.utc(2026, 11, 30, 21, 30));
  });

  test('works with no signal: near-X and help ahead', () {
    final pack = OfflinePack(reply);
    expect(
      pack.describe(const LatLng(16.0765, 78.8687)),
      '350 m N of Sri Bhramaramba temple',
    );
    expect(pack.helpAhead(0.5).map((h) => h.name), ['Area Hospital Achampet']);
    expect(pack.helpAhead(0, kinds: {'fuel'}).single.name, 'HP Fuel');
  });
}
