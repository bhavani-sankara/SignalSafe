import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../theme/app_theme.dart';
import 'route_signal.dart';

class CoverageKey extends StatelessWidget {
  const CoverageKey({super.key, required this.route, required this.op});
  final JourneyRoute route;
  final String op;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final stats = route.stats[op];
    final measured = (stats?['measuredMetres'] ?? 0) / 1000;
    final predicted = (stats?['estimatedMetres'] ?? 0) / 1000;
    final claimed = (stats?['claimedMetres'] ?? 0) / 1000;
    final unknown = route.segments
        .where((s) => (s.levels[op] ?? 'unknown') == 'unknown')
        .fold<double>(0, (km, s) => km + s.km);
    Widget source(
      String name,
      double km, {
      bool dashed = false,
      bool grey = false,
    }) {
      final color = grey ? routeSignalColor('unknown', pal) : pal.text;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            SizedBox(
              width: 20,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (var i = 0; i < (dashed ? 3 : 1); i++)
                    Container(width: dashed ? 5 : 20, height: 3, color: color),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                style: TextStyle(color: pal.muted, fontSize: 14),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              km > 0 && km < 0.05 ? '<0.1 km' : '${km.toStringAsFixed(1)} km',
              style: TextStyle(
                fontFeatures: const [FontFeature.tabularFigures()],
                color: pal.text,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 6,
          children: [
            for (final item in [
              ('good', 'Good'),
              ('moderate', 'Fair'),
              ('weak', 'Weak'),
              ('none', 'No signal'),
            ])
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: routeSignalColor(item.$1, pal),
                    ),
                    child: const SizedBox.square(dimension: 9),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    item.$2,
                    style: TextStyle(color: pal.text, fontSize: 12),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: pal.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Coverage by source',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: pal.text,
                ),
              ),
              const SizedBox(height: 6),
              source('Measured', measured),
              source('Predicted', predicted, dashed: true),
              if (route.segments.any(
                (s) => s.estimateAccuracy[op] == RouteSegment.regionalEstimate,
              ))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Dashed sections include approximate regional predictions. Local signal may vary.',
                    style: TextStyle(color: pal.muted, fontSize: 13),
                  ),
                ),
              if (claimed > 0) source('Operator map only', claimed, grey: true),
              if (unknown > 0) source('Unknown', unknown, grey: true),
            ],
          ),
        ),
      ],
    );
  }
}
