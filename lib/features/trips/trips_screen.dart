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
import '../../widgets/route_map_preview.dart';
import '../../widgets/session_gate.dart';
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
          body: SafeArea(
            bottom: false,
            child: MaxWidthContent(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 120),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Trips',
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ── Saved places as pills ───────────────────────────────
                  enter(
                    SizedBox(
                      height: 56,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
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
                        ? '${journeys.length} saved · swipe for more'
                        : null,
                  ),

                  if (journeys.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: enter(_emptyJourneys(context, pal), 1),
                    )
                  else
                    SizedBox(
                      height: 318,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: journeys.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (context, i) {
                          final w = MediaQuery.sizeOf(context).width
                              .clamp(300.0, 560.0);
                          return SizedBox(
                            // ~86% wide so a second card peeks in.
                            width: journeys.length > 1 ? w * 0.86 : w - 32,
                            child: enter(
                              _tripCard(context, ref, session, journeys[i]),
                              i + 1,
                            ),
                          );
                        },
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
    final route = session.catalog.routeById(trip.routeId);
    final origin = session.catalog.place(trip.originId);
    final destination = session.catalog.place(trip.destinationId);
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final op = session.preferredOperator;
    final low = lowSignalMinutes(route, op);

    return Material(
      color: dark ? pal.elevated : Colors.white,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _details(context, ref, trip),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Big rounded "photo" of the route with floating badges.
            Padding(
              padding: const EdgeInsets.all(8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: Stack(
                  children: [
                    // Real map, fitted to the route (static, loads once).
                    RouteMapPreview(route: route, op: session.operatorFilter),
                    Positioned(
                      left: 10,
                      top: 10,
                      child: _FrostedBadge(
                        icon: PhosphorIconsFill.clock,
                        label: formatDuration(route.durationMin),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          trip.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 17,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 32,
                        height: 24,
                        child: PopupMenuButton<String>(
                          tooltip: 'Trip options',
                          padding: EdgeInsets.zero,
                          iconSize: 20,
                          icon: Icon(
                            PhosphorIconsBold.dotsThree,
                            color: pal.muted,
                          ),
                          onSelected: (v) => v == 'rename'
                              ? _rename(context, ref, trip)
                              : _remove(context, ref, trip),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'rename',
                              child: Text('Rename'),
                            ),
                            PopupMenuItem(
                              value: 'remove',
                              child: Text('Remove'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  MetaLine([
                    '${origin.name.split(',').first} → ${destination.name}',
                    '${route.distanceKm.toStringAsFixed(0)} km',
                  ]),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        low == 0
                            ? PhosphorIconsFill.cellSignalHigh
                            : PhosphorIconsRegular.wifiSlash,
                        size: 15,
                        color: low == 0 ? pal.good : pal.weak,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          low == 0
                              ? '${operatorLabel(op)} signal the whole way'
                              : '${formatDuration(low)} with weak or no ${operatorLabel(op)} signal',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, color: pal.text),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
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
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Shows the trip in the map's Drive sheet: same view as before saving.
  void _details(BuildContext context, WidgetRef ref, SavedTrip trip) {
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            selectedRouteId: trip.routeId,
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
    final controller = TextEditingController(text: trip.name);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename trip'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (ok != true || name.isEmpty) return;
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
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            selectedRouteId: trip.routeId,
            originId: trip.originId,
            destinationId: trip.destinationId,
            navProgress: 0.05,
          ),
        );
    context.push('/navigate');
  }
}

/// Small frosted label laid over a route image.
class _FrostedBadge extends StatelessWidget {
  const _FrostedBadge({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: const Color(0xFF0D1B18)),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFF0D1B18),
            ),
          ),
        ],
      ),
    );
  }
}
