// The one door the app reads signal through.
//
// How signal gets worked out (rules, tower data, crowdsourced readings, or a
// mix) is still being decided. Screens and the backend only ever ask this
// interface, so whichever approach wins replaces [MockSignalProvider] and
// nothing else has to change.
//
// Rule for new code: never read signal levels straight from the catalog in
// a widget; add a method here instead.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../core/models.dart';
import '../core/session.dart';

/// Strength words used everywhere: 'good', 'moderate', 'weak', 'none'.
typedef SignalLevel = String;

abstract interface class SignalProvider {
  /// How strong [op] is at [point] right now.
  SignalLevel levelAt(LatLng point, String op);

  /// Every network's strength at [point], keyed by operator id.
  Map<String, SignalLevel> levelsAt(LatLng point);

  /// Strength on each stretch of [route] for [op], in driving order.
  List<SignalLevel> alongRoute(JourneyRoute route, String op);
}

/// Today's behaviour, from the bundled mock catalog: "here" is the start of
/// the selected route, stretches are the route's segments.
class MockSignalProvider implements SignalProvider {
  MockSignalProvider(this._session);

  final Session _session;

  static const operators = ['jio', 'airtel', 'vi', 'bsnl'];

  @override
  SignalLevel levelAt(LatLng point, String op) =>
      _session.route.segments.first.levelFor(op);

  @override
  Map<String, SignalLevel> levelsAt(LatLng point) => {
    for (final op in operators) op: levelAt(point, op),
  };

  @override
  List<SignalLevel> alongRoute(JourneyRoute route, String op) => [
    for (final s in route.segments) s.levelFor(op),
  ];
}

/// Null until the session (mock catalog) has loaded.
final signalProvider = Provider<SignalProvider?>((ref) {
  final session = ref.watch(sessionProvider);
  return session == null ? null : MockSignalProvider(session);
});
