import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/text_prompt.dart';
import '../map/live_routes.dart' show TripCatalog;
import '../map/map_screen.dart' show directionsRequestProvider;
import '../map/map_widgets.dart';

class TripsScreen extends ConsumerWidget {
  const TripsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SessionGate(
      builder: (context, session) {
        final journeys = session.trips
            .where((t) => t.kind == 'saved' || t.offlinePrepared)
            .toList();
        final pal = context.palette;
        final reduced = Motion.reduced(context);

        Widget enter(Widget w, int i) => reduced
            ? w
            : w
                  .animate(delay: (50 * i).ms)
                  .fadeIn(duration: 280.ms, curve: Motion.enter)
                  .slideY(
                    begin: 0.05,
                    end: 0,
                    duration: 320.ms,
                    curve: Motion.enter,
                  );

        return Scaffold(
          // Same title bar as Safety, Community and Profile (it used to be a
          // bigger, bolder one-off heading that jumped when switching tabs).
          appBar: AppBar(title: const Text('Trips')),
          body: SafeArea(
            bottom: false,
            child: MaxWidthContent(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 120),
                children: [
                  // ── Saved places as pills ───────────────────────────────
                  // Titled like "Saved trips" below, so a lone "Add place"
                  // pill on a fresh install doesn't float without context.
                  const SheetSectionTitle('Saved places'),
                  enter(
                    SizedBox(
                      height: 56,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                        children: [
                          for (final place in session.catalog.savedPlaces) ...[
                            _placePill(context, ref, place),
                            const SizedBox(width: 8),
                          ],
                          OutlinedButton.icon(
                            onPressed: () =>
                                context.push('/search?mode=destination'),
                            icon: const Icon(
                              PhosphorIconsRegular.plus,
                              size: 16,
                            ),
                            label: const Text('Add place'),
                          ),
                        ],
                      ),
                    ),
                    0,
                  ),

                  SheetSectionTitle(
                    'Saved trips',
                    subtitle: journeys.length > 1
                        ? '${journeys.length} saved'
                        : null,
                  ),

                  if (journeys.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: enter(_emptyJourneys(context, pal), 1),
                    )
                  else
                    for (final (i, trip) in journeys.indexed)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: enter(
                          _tripCard(context, ref, session, trip),
                          i + 1,
                        ),
                      ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _emptyJourneys(BuildContext context, SignalPalette pal) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: pal.secondaryContainer.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(PhosphorIconsRegular.path, color: pal.beacon, size: 28),
          const SizedBox(height: 12),
          Text(
            'No saved trips yet',
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            'Search for a place, check the route\'s signal, then tap Save to keep it here.',
            style: TextStyle(color: pal.muted, height: 1.4),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => context.go('/map'),
            icon: const Icon(PhosphorIconsRegular.mapTrifold, size: 18),
            label: const Text('Find a route'),
          ),
        ],
      ),
    );
  }

  Widget _placePill(
    BuildContext context,
    WidgetRef ref,
    Map<String, String> place,
  ) {
    final label = place['label']!.split(' · ');
    final isHome = label.first.toLowerCase() == 'home';
    final pal = context.palette;
    return Material(
      color: pal.surface,
      shape: const StadiumBorder(),
      elevation: 0,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () {
          ref
              .read(sessionProvider.notifier)
              .update((s) => s.copyWith(destinationId: place['id']));
          // Straight to the route, like tapping a saved trip.
          ref.read(directionsRequestProvider.notifier).open();
          context.go('/map');
        },
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 0, 16, 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            boxShadow: softShadow(context),
            color: pal.surface,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: isHome
                      ? pal.secondaryContainer
                      : pal.destination.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isHome
                      ? PhosphorIconsFill.houseLine
                      : PhosphorIconsFill.mapPin,
                  size: 15,
                  color: isHome ? pal.beacon : pal.destination,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                label.first,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tripCard(
    BuildContext context,
    WidgetRef ref,
    Session session,
    SavedTrip trip,
  ) {
    // Everything comes from the trip's own copy of its places and route,
    // never from the live map, which only knows the latest search.
    final catalog = session.catalog;
    final route = trip.routeIn(catalog);
    final from = trip.originIn(catalog)?.name.split(',').first ?? 'Start';
    final to = trip.destinationIn(catalog)?.name.split(',').first ?? 'Destination';
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final op = session.preferredOperator;

    return Material(
      color: dark ? pal.elevated : pal.surface,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _details(context, ref, trip),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: pal.border.withValues(alpha: 0.6)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 14, 6, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Name, time and distance, like a Google Maps saved list row.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: pal.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      PhosphorIconsFill.path,
                      size: 20,
                      color: pal.beacon,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          trip.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16.5,
                            height: 1.25,
                            color: pal.text,
                          ),
                        ),
                        const SizedBox(height: 3),
                        MetaLine([
                          if (route != null) ...[
                            formatDuration(route.durationMin),
                            '${route.distanceKm.toStringAsFixed(0)} km',
                            if (route.name != 'Route via local roads')
                              route.name.startsWith('Via ')
                                  ? route.name.replaceFirst('Via ', 'via ')
                                  : route.name,
                          ],
                        ]),
                      ],
                    ),
                  ),
                  _menu(context, ref, trip, pal),
                ],
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: _Stops(from: from, to: to),
              ),
              if (route != null && route.segments.isNotEmpty) ...[
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: _SignalAlongRoute(route: route, op: op),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  FilledButton.icon(
                    onPressed: () => _start(context, ref, trip),
                    icon: const Icon(
                      PhosphorIconsFill.navigationArrow,
                      size: 17,
                    ),
                    label: const Text('Start'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () => _details(context, ref, trip),
                    child: const Text('Details'),
                  ),
                  const Spacer(),
                  if (trip.offlinePrepared)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Tooltip(
                        message: 'Saved for offline',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              PhosphorIconsBold.checkCircle,
                              size: 15,
                              color: pal.good,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Offline',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: pal.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menu(
    BuildContext context,
    WidgetRef ref,
    SavedTrip trip,
    SignalPalette pal,
  ) {
    return SizedBox(
      width: 40,
      height: 36,
      child: PopupMenuButton<String>(
        tooltip: 'Trip options',
        padding: EdgeInsets.zero,
        iconSize: 20,
        icon: Icon(PhosphorIconsBold.dotsThreeVertical, color: pal.muted),
        onSelected: (v) => v == 'rename'
            ? _rename(context, ref, trip)
            : _remove(context, ref, trip),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'rename', child: Text('Rename')),
          PopupMenuItem(value: 'remove', child: Text('Remove')),
        ],
      ),
    );
  }

  /// Shows the trip in the map's Drive sheet: same view as before saving.
  /// Trips saved by older versions may only point at places from a search
  /// that's long gone; say so instead of opening the wrong thing.
  bool _canOpen(BuildContext context, WidgetRef ref, SavedTrip trip) {
    final s = ref.read(sessionProvider);
    if (s == null) return false;
    final ok =
        trip.originIn(s.catalog) != null &&
        trip.destinationIn(s.catalog) != null;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This trip was saved by an older version of the app. '
            'Search for it again and save it to open it.',
          ),
        ),
      );
    }
    return ok;
  }

  void _details(BuildContext context, WidgetRef ref, SavedTrip trip) {
    if (!_canOpen(context, ref, trip)) return;
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            catalog: s.catalog.withTrip(trip),
            selectedRouteId: trip.routeIn(s.catalog)?.id ?? s.selectedRouteId,
            originId: trip.originId,
            destinationId: trip.destinationId,
          ),
        );
    ref.read(directionsRequestProvider.notifier).open();
    context.go('/map');
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    SavedTrip trip,
  ) async {
    final name = await showTextPrompt(
      context,
      title: 'Rename trip',
      initial: trip.name,
    );
    if (name == null) return;
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            trips: [
              for (final t in s.trips)
                if (t.id == trip.id) t.copyWith(name: name) else t,
            ],
          ),
        );
  }

  Future<void> _remove(
    BuildContext context,
    WidgetRef ref,
    SavedTrip trip,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove saved trip?'),
        content: Text('“${trip.name}” will be removed from Trips.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.sos,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) =>
              s.copyWith(trips: s.trips.where((t) => t.id != trip.id).toList()),
        );
  }

  void _start(BuildContext context, WidgetRef ref, SavedTrip trip) {
    if (!_canOpen(context, ref, trip)) return;
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            catalog: s.catalog.withTrip(trip),
            selectedRouteId: trip.routeIn(s.catalog)?.id ?? s.selectedRouteId,
            originId: trip.originId,
            destinationId: trip.destinationId,
            navProgress: 0.05,
          ),
        );
    context.push('/navigate');
  }
}

/// Start and destination as a little Google-Maps-style timeline:
/// ring, dotted line, pin.
class _Stops extends StatelessWidget {
  const _Stops({required this.from, required this.to});

  final String from;
  final String to;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    Widget row(Widget icon, String label, {bool strong = false}) => SizedBox(
      height: 26,
      child: Row(
        children: [
          SizedBox(width: 40, child: Center(child: icon)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                color: strong ? pal.text : pal.muted,
                fontWeight: strong ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
    return Semantics(
      label: 'From $from to $to',
      excludeSemantics: true,
      child: Column(
        children: [
          row(
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: pal.beacon, width: 3),
              ),
            ),
            from,
          ),
          SizedBox(
            height: 10,
            child: Row(
              children: [
                SizedBox(
                  width: 40,
                  child: Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (var i = 0; i < 2; i++)
                          Container(
                            width: 3,
                            height: 3,
                            decoration: BoxDecoration(
                              color: pal.muted.withValues(alpha: 0.6),
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          row(
            Icon(PhosphorIconsFill.mapPin, size: 17, color: pal.destination),
            to,
            strong: true,
          ),
        ],
      ),
    );
  }
}

/// The route as one strip, start on the left, each stretch coloured by your
/// network's signal there, with the time you'd spend without it.
class _SignalAlongRoute extends StatelessWidget {
  const _SignalAlongRoute({required this.route, required this.op});

  final JourneyRoute route;
  final String op;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final low = lowSignalMinutes(route, op);
    final name = operatorLabel(op);
    final segs = route.segments;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: pal.secondaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                low == 0
                    ? PhosphorIconsFill.cellSignalHigh
                    : PhosphorIconsBold.cellSignalSlash,
                size: 15,
                color: low == 0 ? pal.good : pal.weak,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  low == 0
                      ? '$name signal the whole way'
                      : '${formatDuration(low)} with weak or no $name signal',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: pal.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Semantics(
            label: 'Signal along the route, start to end: '
                '${[for (final s in segs) SignalCoverageBar.levelName(s.levelFor(op))].join(', ')}',
            excludeSemantics: true,
            child: SizedBox(
              height: 8,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < segs.length; i++) ...[
                    if (i > 0) const SizedBox(width: 2),
                    Expanded(
                      flex: (segs[i].km * 10).round().clamp(1, 1 << 20),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: pal.level(segs[i].levelFor(op)),
                          borderRadius: BorderRadius.horizontal(
                            left: Radius.circular(i == 0 ? 4 : 1.5),
                            right: Radius.circular(
                              i == segs.length - 1 ? 4 : 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                'Start',
                style: TextStyle(fontSize: 11.5, color: pal.muted),
              ),
              const Spacer(),
              Text(
                '${route.distanceKm.toStringAsFixed(0)} km',
                style: TextStyle(fontSize: 11.5, color: pal.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
