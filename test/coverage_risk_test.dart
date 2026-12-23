import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/signal/coverage_risk.dart';

RouteSegment stretch(
  double km,
  String level, {
  bool ml = false,
  bool all = false,
}) => RouteSegment(
  km: km,
  min: 0,
  label: '',
  levels: {
    'airtel': level,
    if (all) ...{'jio': level, 'bsnl': level, 'vi': level},
  },
  estimateAccuracy: ml ? {'airtel': 85} : {},
);
void main() {
  final road = [
    stretch(7, 'good'),
    stretch(1, 'weak'),
    stretch(2, 'weak', ml: true),
    stretch(2, 'unknown'),
  ];
  test(
    'distance horizon respects unequal segments and combines adjacent warnings',
    () {
      expect(nextCoverageRisk(road, 'airtel', 0, 24), isNull);
      final alert = nextCoverageRisk(road, 'airtel', .25, 24)!;
      expect(alert.ahead, 4);
      expect(alert.gap.km, 3);
      expect(alert.gap.min, 6);
      expect(alert.gap.label, contains('Predicted'));
    },
  );
  test('inside warning only reports remaining weak distance and duration', () {
    final alert = nextCoverageRisk(road, 'airtel', .75, 24)!;
    expect(alert.ahead, 0);
    expect(alert.gap.km, 1);
    expect(alert.gap.min, 2);
    expect(nextCoverageRisk(road, 'airtel', .9, 24), isNull);
  });
  test('unknown operators never count as weak', () {
    expect(nextCoverageRisk(road, 'all', .5, 24), isNull);
    expect(
      nextCoverageRisk([stretch(1, 'unknown', all: true)], 'all', 0, 1),
      isNull,
    );
    final all = nextCoverageRisk(
      [stretch(.3, 'weak', all: true)],
      'all',
      0,
      1,
    )!;
    expect(all.gap.label, contains('four'));
    expect(all.gap.levelFor('all'), 'weak');
    expect(riskDistance(.04), '<0.1 km');
  });
}
