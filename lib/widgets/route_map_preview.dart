import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../core/geo.dart';
import '../core/models.dart';
import '../maps/app_map.dart';
import '../maps/map_style.dart' show MapLook;
import '../theme/app_theme.dart';

/// A small, still piece of the real map fitted to [route], with the route
/// drawn on top and its weak/no-signal stretches in amber. Not interactive,
/// so it only loads a handful of tiles once and taps fall through to the
/// card underneath.
class RouteMapPreview extends StatefulWidget {
  const RouteMapPreview({
    super.key,
    required this.route,
    required this.op,
    this.height = 150,
  });

  final JourneyRoute route;
  final String op;
  final double height;

  @override
  State<RouteMapPreview> createState() => _RouteMapPreviewState();
}

class _RouteMapPreviewState extends State<RouteMapPreview> {
  final _map = AppMapController();

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final op = widget.op;
    final height = widget.height;
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pts = route.points;
    final slices = splitByWeight(
      route.points,
      route.segments.map((s) => s.km).toList(),
    );
    bool low(int i) {
      final l = route.segments[i].levelFor(op);
      return l == 'none' || l == 'weak';
    }

    return SizedBox(
      height: height,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: AppMap(
            controller: _map,
            interactive: false,
            look: dark ? MapLook.dark : MapLook.light,
            initialCenter: LatLng(
              (pts.first.latitude + pts.last.latitude) / 2,
              (pts.first.longitude + pts.last.longitude) / 2,
            ),
            initialZoom: 8,
            onReady: () => _map.fitPoints(
              pts,
              padding: const EdgeInsets.fromLTRB(28, 48, 28, 20),
              duration: Duration.zero,
            ),
            lines: [
              MapLine(points: pts, color: Colors.white, width: 8),
              for (var i = 0; i < slices.length; i++)
                if (slices[i].length > 1)
                  MapLine(
                    points: slices[i],
                    color: low(i) ? pal.moderate : pal.route,
                    width: 4.5,
                  ),
            ],
            markers: [
              MapMarker(
                point: pts.first,
                size: const Size(16, 16),
                child: _dot(pal.beacon),
              ),
              MapMarker(
                point: pts.last,
                size: const Size(28, 32),
                alignment: Alignment.bottomCenter,
                child: Icon(
                  PhosphorIconsFill.mapPin,
                  size: 28,
                  color: pal.destination,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dot(Color c) => Container(
    decoration: BoxDecoration(
      color: c,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 3),
    ),
  );
}

