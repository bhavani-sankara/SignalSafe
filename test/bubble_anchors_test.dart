import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/core/geo.dart';

void main() {
  // Three routes from A to B: one bowing west, one straight, one bowing east.
  List<LatLng> route(double bow) => [
    for (var i = 0; i <= 20; i++)
      LatLng(17 + i * 0.05, 78 + bow * (1 - ((i - 10) / 10) * ((i - 10) / 10))),
  ];

  test('bubbles sit where routes split, on the outer side', () {
    final west = route(-0.3), middle = route(0), east = route(0.3);
    final a = bubbleAnchors([west, middle, east]);
    expect(a, hasLength(3));
    expect(a[0].east, isFalse);
    expect(a[2].east, isTrue);
    // The bowed routes put their bubble near the widest point.
    expect(a[0].point.longitude, lessThan(77.8));
    expect(a[2].point.longitude, greaterThan(78.2));
  });

  test('no two bubbles share a spot', () {
    final a = bubbleAnchors([route(-0.1), route(0), route(0.1)]);
    for (var i = 0; i < a.length; i++) {
      for (var j = i + 1; j < a.length; j++) {
        expect(a[i].point == a[j].point, isFalse);
      }
    }
  });

  test('a single route gets its midpoint', () {
    final a = bubbleAnchors([route(0)]);
    expect(a.single.point.latitude, closeTo(17.5, 1e-9));
  });
}
