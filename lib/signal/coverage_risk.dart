import '../core/models.dart';

const _carriers = ['airtel', 'bsnl', 'jio', 'vi'];

/// Unknown networks cannot substantiate a four-network warning.
bool weakAcrossNetworks(RouteSegment s) =>
    _carriers.every((op) => s.levels[op] == 'weak');

typedef CoverageRisk = ({RouteSegment gap, double ahead});

CoverageRisk? nextCoverageRisk(
  List<RouteSegment> segments,
  String op,
  double progress,
  int minutes, {
  double horizon = 5,
  double minimumKm = 0,
}) {
  final total = segments.fold<double>(0, (a, s) => a + s.km);
  if (total <= 0 || progress >= 1) return null;
  final here = progress.clamp(0.0, 1.0) * total;
  double offset = 0;
  bool weak(RouteSegment s) =>
      op == 'all' ? weakAcrossNetworks(s) : s.levels[op] == 'weak';
  for (var i = 0; i < segments.length; i++) {
    final s = segments[i];
    final start = offset;
    offset += s.km;
    if (start - here > horizon) return null;
    if (offset <= here || !weak(s)) continue;
    var end = offset;
    bool predicted(RouteSegment seg) => op == 'all'
        ? _carriers.any(seg.estimateAccuracy.containsKey)
        : seg.estimateAccuracy.containsKey(op);
    var ml = predicted(s);
    for (var j = i + 1; j < segments.length && weak(segments[j]); j++) {
      end += segments[j].km;
      ml = ml || predicted(segments[j]);
    }
    final distance = end - start.clamp(here, total);
    if (distance + 1e-8 < minimumKm) {
      while (i + 1 < segments.length && weak(segments[i + 1])) {
        offset += segments[++i].km;
      }
      continue;
    }
    final label = op == 'all'
        ? 'All four networks may be weak'
        : ml
        ? 'Predicted weak signal'
        : 'Weak in past measurements';
    return (
      ahead: (start - here).clamp(0.0, total),
      gap: RouteSegment(
        label: label,
        km: distance,
        min: (minutes * distance / total).ceil(),
        levels: {op: 'weak'},
        estimateAccuracy: ml ? {op: 0} : {},
      ),
    );
  }
  return null;
}

String riskDistance(double km) =>
    km < .1 ? '<0.1 km' : '${km.toStringAsFixed(km < 10 ? 1 : 0)} km';

/// Speak once per continuous weak section. Its end stays fixed while driving.
class CoverageCueGate {
  JourneyRoute? _route;
  final _heard = <(String, int)>{};
  DateTime? _last;
  CoverageRisk? take({
    required JourneyRoute route,
    required String op,
    required double progress,
    required double nextTurnKm,
    required int? speedKmh,
    required DateTime now,
    required bool enabled,
  }) {
    if (!enabled ||
        route.stats['all']?.containsKey('measuredMetres') != true ||
        !progress.isFinite ||
        progress < 0 ||
        progress >= 1 ||
        nextTurnKm <= .25 ||
        (speedKmh != null && speedKmh < 5))
      return null;
    if (!identical(route, _route)) {
      _route = route;
      _heard.clear();
    }
    if (_last != null && now.difference(_last!) < const Duration(minutes: 2))
      return null;
    final horizon = ((speedKmh ?? 50) / 60).clamp(.3, 2.0).toDouble();
    final risk = nextCoverageRisk(
      route.segments,
      op,
      progress,
      route.durationMin,
      horizon: horizon,
      minimumKm: .1,
    );
    if (risk == null ||
        risk.gap.km < .1 - 1e-8 ||
        risk.ahead < .05 ||
        nextTurnKm < risk.ahead ||
        nextTurnKm - .25 < (speedKmh ?? 50) * 10 / 3600)
      return null;
    final end =
        ((progress * route.distanceKm + risk.ahead + risk.gap.km) * 1000)
            .round();
    if (!_heard.add((op, end))) return null;
    _last = now;
    return risk;
  }
}
