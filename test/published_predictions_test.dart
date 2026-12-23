import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/signal/published_predictions.dart';
import 'package:signalsafe/signal/prediction_strip.dart';

void main() {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  const road = LatLng(17.31, 78.4);
  PublishedPredictions feed(List<List<Object>> rows, {int age = 0}) =>
      PublishedPredictions.parse(
        jsonEncode({'schema': 1, 'made': now - age, 'points': rows}),
      );
  test('forecasts respect distance, operator and service uncertainty', () {
    final predictions = feed([
      [1731000, 7840000, 'airtel', '4G', -1170],
      [1731000, 7840000, 'jio', '4G', -1020],
      [1731000, 7840000, 'jio', '5G', -930],
    ]);
    expect(predictions.at(road, 'airtel'), 'weak');
    expect(predictions.at(road, 'jio'), 'good');
    expect(predictions.at(road, 'all'), 'good');
    expect(predictions.at(road, 'vi'), isNull);
    expect(predictions.at(const LatLng(17.312, 78.4), 'airtel'), isNull);
    expect(feed([]).at(road, 'all'), isNull);
  });
  test('rejects stale, future and malformed snapshots', () {
    expect(() => feed([], age: 8 * 86400), throwsFormatException);
    expect(() => feed([], age: -600), throwsFormatException);
    expect(
      () => feed([
        [1731000, 7840000, 'jio', '4G', 0],
      ]),
      throwsFormatException,
    );
  });
  test('sparse route does not extend a prediction down the whole road', () {
    final data = feed([
      [1731000, 7840000, 'airtel', '4G', -1100],
    ]);
    final parts = predictionParts(
      const [LatLng(17.30, 78.4), LatLng(17.32, 78.4)],
      'airtel',
      data,
    );
    expect(parts.map((p) => p.level), [null, 'moderate', null]);
    expect(parts[1].metres, lessThan(400));
    expect(parts[0].metres, greaterThan(800));
  });
}
