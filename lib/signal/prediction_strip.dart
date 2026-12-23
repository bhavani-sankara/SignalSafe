import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../core/models.dart';
import '../theme/app_theme.dart';
import 'published_predictions.dart';

typedef ForecastPart = ({String? level, double metres});

/// Sample by road distance, including sparse straight-line sections.
List<ForecastPart> predictionParts(
  List<LatLng> points,
  String op,
  PublishedPredictions data,
) {
  final parts = <ForecastPart>[];
  if (data.isEmpty) return parts;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    final length = const Distance()(a, b);
    if (length <= 0) continue;
    final steps = (length / 100).ceil();
    for (var s = 0; s < steps; s++) {
      final t = (s + .5) / steps;
      final level = data.at(
        LatLng(
          a.latitude + (b.latitude - a.latitude) * t,
          a.longitude + (b.longitude - a.longitude) * t,
        ),
        op,
      );
      final previous = parts.isNotEmpty && parts.last.level == level
          ? parts.removeLast().metres
          : 0.0;
      parts.add((level: level, metres: previous + length / steps));
    }
  }
  return parts;
}

final _partsProvider = Provider.autoDispose
    .family<List<ForecastPart>, (JourneyRoute, String)>((ref, args) {
      final data = ref.watch(predictionFeedProvider).asData?.value;
      if (data == null) return const [];
      return predictionParts(args.$1.points, args.$2, data);
    });

class PredictionStrip extends ConsumerWidget {
  const PredictionStrip({
    super.key,
    required this.route,
    required this.op,
    required this.label,
  });
  final JourneyRoute route;
  final String op, label;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parts = ref.watch(_partsProvider((route, op)));
    if (!parts.any((p) => p.level != null)) return const SizedBox.shrink();
    final pal = context.palette;
    final colors = {
      'good': pal.good,
      'moderate': pal.moderate,
      'weak': pal.weak,
    };
    final lengths = <String, double>{};
    for (final part in parts) {
      final key = part.level ?? 'unavailable';
      lengths[key] = (lengths[key] ?? 0) + part.metres;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            op == 'all' ? 'Best available forecast' : '$label forecast',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: Row(
              children: [
                for (final part in parts)
                  Expanded(
                    flex: math.max(1, part.metres.round()),
                    child: ColoredBox(
                      color: colors[part.level] ?? pal.border,
                      child: const SizedBox(height: 9),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              for (final key in ['good', 'moderate', 'weak', 'unavailable'])
                if (lengths.containsKey(key))
                  Text(
                    '${(lengths[key]! / 1000).toStringAsFixed(1)} km ${key == "unavailable" ? "without forecast" : key}',
                    style: TextStyle(color: pal.muted, fontSize: 12),
                  ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            'Model estimates checked against separate drives. Grey means no published estimate.',
            style: TextStyle(color: pal.muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
