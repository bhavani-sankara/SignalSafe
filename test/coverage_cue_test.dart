import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/signal/coverage_risk.dart';

void main() {
  RouteSegment s(double km, String level) =>
      RouteSegment(km: km, min: 1, label: '', levels: {'airtel': level});
  JourneyRoute road() => JourneyRoute(
    id: 'road',
    name: '',
    via: '',
    distanceKm: 10,
    durationMin: 10,
    connectivityScore: 0,
    recommended: false,
    outlook: '',
    points: [],
    segments: [
      s(.2, 'claimed'),
      s(.04, 'weak'),
      s(.56, 'unknown'),
      s(.5, 'weak'),
      s(8.7, 'good'),
    ],
    stats: {
      'all': {'measuredMetres': 9240},
    },
  );
  final now = DateTime.utc(2026);
  late JourneyRoute route;
  late CoverageCueGate gate;
  setUp(() {
    route = road();
    gate = CoverageCueGate();
  });
  CoverageRisk? cue({
    double turn = 3,
    int speed = 60,
    double progress = 0,
    int minutes = 0,
    bool enabled = true,
    String op = 'airtel',
  }) => gate.take(
    route: route,
    op: op,
    progress: progress,
    nextTurnKm: turn,
    speedKmh: speed,
    now: now.add(Duration(minutes: minutes)),
    enabled: enabled,
  );
  test(
    'speech skips tiny dips and only warns once for a continuous weak stretch',
    () {
      expect(cue()!.ahead, closeTo(.8, .001));
      expect(cue(progress: .02, minutes: 3), isNull);
      expect(cue(progress: .2, minutes: 4), isNull);
    },
  );
  test('turn, mute, speed and available networks gate warnings', () {
    expect(cue(turn: .2), isNull);
    expect(cue(turn: .6), isNull);
    expect(cue(enabled: false), isNull);
    expect(cue(speed: 0), isNull);
    expect(cue(speed: 20), isNull);
    expect(cue(op: 'all'), isNull);
    expect(cue(op: 'jio'), isNull);
    expect(cue(), isNotNull);
  });
  test('reroute keeps cooldown and then admits another section', () {
    expect(cue(), isNotNull);
    route = road();
    expect(cue(minutes: 1), isNull);
    expect(cue(minutes: 2), isNotNull);
  });
}
