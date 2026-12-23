import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/places_and_routes.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/staged_sheet.dart';

/// A null selection opens passenger transit, separate from road navigation.
class TravelModes extends StatelessWidget {
  const TravelModes({
    super.key,
    required this.selected,
    required this.onChanged,
    this.underlined = false,
  });

  final bool underlined;
  final RoadMode? selected;
  final ValueChanged<RoadMode?>? onChanged;

  static const height = 48.0;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    Widget tab(RoadMode? mode, IconData icon) {
      final active = selected == mode;
      final label = mode?.label ?? 'Bus';
      final color = active
          ? (underlined ? pal.beacon : pal.onSecondaryContainer)
          : pal.muted;
      return Semantics(
        button: true,
        selected: active,
        enabled: onChanged != null,
        label: mode?.label ?? 'Bus and public transit',
        excludeSemantics: true,
        onTap: onChanged == null ? null : () => onChanged!(mode),
        child: Material(
          animationDuration: Motion.of(context, Motion.quick),
          color: active && !underlined ? pal.secondaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: onChanged == null ? null : () => onChanged!(mode),
            child: Container(
              constraints: const BoxConstraints(minWidth: 48),
              padding: EdgeInsets.symmetric(horizontal: underlined ? 2 : 6),
              height: height,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (underlined && active)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: FractionallySizedBox(
                        widthFactor: 0.62,
                        child: Container(height: 3, color: pal.beacon),
                      ),
                    ),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: color),
                      const SizedBox(height: 2),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.1,
                              color: color,
                              fontWeight: active
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final tabs = [
      tab(RoadMode.car, Icons.directions_car_rounded),
      tab(RoadMode.motorcycle, Icons.two_wheeler_rounded),
      tab(RoadMode.scooter, Icons.moped_rounded),
      tab(RoadMode.bicycle, Icons.directions_bike_rounded),
      tab(null, Icons.directions_bus_rounded),
    ];
    return LayoutBuilder(
      builder: (context, bounds) {
        if (underlined && bounds.maxWidth >= 48 * tabs.length) {
          return Row(
            children: [
              for (final item in tabs) Expanded(child: item),
            ],
          );
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: bounds.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: tabs,
            ),
          ),
        );
      },
    );
  }
}

Uri mapsDirections(Place start, Place end, TripOptions? road) {
  String coords(Place p) => [p.point.latitude, p.point.longitude].join(',');
  return Uri.https('www.google.com', '/maps/dir/', {
    'api': '1',
    'origin': coords(start),
    'destination': coords(end),
    'travelmode': switch (road?.mode) {
      RoadMode.car => 'driving',
      RoadMode.motorcycle || RoadMode.scooter => 'two-wheeler',
      RoadMode.bicycle => 'bicycling',
      null => 'transit',
    },
    if (road != null && road.stops.isNotEmpty)
      'waypoints': road.stops.map(coords).join('|'),
  });
}

Future<void> showTransit(
  BuildContext context,
  PlacesAndRoutes api,
  Place start,
  Place end, {
  required bool hasStops,
}) async {
  final result = api
      .transit(start.point, end.point)
      .timeout(const Duration(seconds: 15))
      .then(
        (trip) => (trip: trip, failed: false),
        onError: (Object _) => (trip: null as TransitPreview?, failed: true),
      );
  await showStagedSheet<void>(
    context: context,
    title: 'Bus and public transit',
    subtitle: '${start.name} → ${end.name}',
    builder: (context) => FutureBuilder<({TransitPreview? trip, bool failed})>(
      future: result,
      builder: (context, snapshot) {
        final trip = snapshot.data?.trip;
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            if (hasStops)
              const Text('Transit uses only the start and destination.'),
            if (snapshot.connectionState != ConnectionState.done) ...[
              const Text('Checking public transport…'),
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ] else if (trip == null)
              Text(
                snapshot.data?.failed == true
                    ? 'Couldn’t load public transport right now.'
                    : 'No public transport itinerary available for this trip.',
              )
            else ...[
              Text(
                'About ${formatDuration(trip.durationMin)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                trip.estimated
                    ? 'Estimated from mapped transit lines. Check service and departure times with the operator.'
                    : 'May include rail and walking. Check departure times with the operator.',
              ),
              for (final step in trip.steps)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    step.ride
                        ? Icons.directions_transit
                        : Icons.directions_walk,
                    color: step.ride
                        ? context.palette.beacon
                        : context.palette.muted,
                  ),
                  title: Text(step.text),
                ),
              const GeoapifyCredit(),
            ],
            const SizedBox(height: 18),
            OutlinedButton.icon(
              icon: const Icon(Icons.open_in_new_rounded),
              label: const Text('Check transit in Google Maps'),
              onPressed: () async {
                try {
                  if (await launchUrl(
                    mapsDirections(start, end, null),
                    mode: LaunchMode.externalApplication,
                  )) {
                    return;
                  }
                } on Exception {
                  // No browser or maps app available.
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Couldn’t open Google Maps.')),
                  );
                }
              },
            ),
            Text(
              'Opening Google Maps shares both locations with Google.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        );
      },
    ),
  );
}

class GeoapifyCredit extends StatelessWidget {
  const GeoapifyCredit({super.key});
  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => launchUrl(Uri.https('www.geoapify.com', '/')),
    child: const Text(
      'Powered by Geoapify · © OpenStreetMap contributors',
      style: TextStyle(fontSize: 12),
    ),
  );
}
