import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/places_and_routes.dart';
import '../map/search_screen.dart' show ensureRouteStart, routeFailureText;
import '../map/offline_map_sheet.dart';
import '../../maps/offline_maps.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../widgets/pills.dart';
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/section_layout.dart';
import '../../widgets/text_prompt.dart';
import '../map/live_routes.dart' show TripCatalog, planLiveTrip;
import '../map/map_screen.dart' show directionsRequestProvider;
import '../map/map_widgets.dart';

class TripsScreen extends ConsumerStatefulWidget {
  const TripsScreen({super.key});

  @override
  ConsumerState<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends ConsumerState<TripsScreen> {
  bool _offlineOnly = false;
  bool _opening = false;

  @override
  Widget build(BuildContext context) {
    final downloads = ref.watch(savedMapsProvider);
    final maps = {
      for (final item in downloads.asData?.value ?? const <SavedMap>[])
        item.id: item,
    };
    String mapId(SavedTrip trip) =>
        tripMapId(trip.originId, trip.destinationId, trip.routeId);

    return SessionGate(
      builder: (context, session) {
        final saved = session.trips
            .where((t) => t.kind == 'saved' || t.offlinePrepared)
            .toList();
        // A download can outlive its trip or be made directly in Directions.
        final linked = {for (final trip in saved) mapId(trip)};
        final standalone = maps.values.where(
          (item) => !linked.contains(item.id),
        );
        final journeys = _offlineOnly
            ? saved.where((trip) => maps.containsKey(mapId(trip))).toList()
            : saved;
        final pal = context.palette;
        final places = session.catalog.savedPlaces;
        final savedLabels = places
            .map((entry) => entry['label']!.split(' · ').first)
            .toSet();
        return Scaffold(
          appBar: SectionBar(
            'Trips',
            action: IconButton.filledTonal(
              tooltip: 'Search for a destination',
              onPressed: () => _search(context, ''),
              icon: const Icon(PhosphorIconsRegular.magnifyingGlass, size: 21),
            ),
          ),
          body: SafeArea(
            bottom: false,
            child: MaxWidthContent(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 120),
                children: [
                  SectionTitle(
                    'Saved places',
                    inset: 16,
                    action: TextButton.icon(
                      onPressed: () => context.push('/search?mode=save'),
                      icon: const Icon(PhosphorIconsRegular.plus, size: 17),
                      label: const Text('Add place'),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        for (final label in ['Home', 'Work']) ...[
                          if (label == 'Work') const SizedBox(width: 10),
                          Expanded(
                            child: savedLabels.contains(label)
                                ? _placePill(
                                    context,
                                    ref,
                                    places.firstWhere(
                                      (place) =>
                                          place['label']!.split(' · ').first ==
                                          label,
                                    ),
                                  )
                                : _shortcut(
                                    context,
                                    label,
                                    'Set location',
                                    () => context.push(
                                      '/search?mode=save&label=$label',
                                    ),
                                  ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  for (final place in places)
                    if (![
                      'Home',
                      'Work',
                    ].contains(place['label']!.split(' · ').first))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: _placePill(context, ref, place),
                      ),
                  const SizedBox(height: 10),
                  const SectionTitle('Saved trips', inset: 16),
                  if (saved.isNotEmpty || maps.isNotEmpty || _offlineOnly)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilterChipPill(
                            label: 'All',
                            selected: !_offlineOnly,
                            onTap: () => setState(() => _offlineOnly = false),
                          ),
                          FilterChipPill(
                            label: 'Offline maps',
                            icon: PhosphorIconsRegular.downloadSimple,
                            selected: _offlineOnly,
                            onTap: () => setState(() => _offlineOnly = true),
                          ),
                        ],
                      ),
                    ),
                  if (downloads.hasError)
                    ListTile(
                      title: const Text('Unable to read offline maps'),
                      trailing: TextButton(
                        onPressed: () => ref.invalidate(savedMapsProvider),
                        child: const Text('Try again'),
                      ),
                    )
                  else if (_offlineOnly && downloads.isLoading && maps.isEmpty)
                    const LinearProgressIndicator(),
                  if (journeys.isEmpty &&
                      maps.isEmpty &&
                      downloads.hasValue &&
                      _offlineOnly)
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Text(
                        'Open Directions and tap Offline to download a map.',
                      ),
                    )
                  else if (journeys.isEmpty &&
                      maps.isEmpty &&
                      downloads.hasValue)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _emptyJourneys(context, pal),
                    )
                  else
                    for (final trip in journeys)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: _tripCard(
                          context,
                          ref,
                          session,
                          trip,
                          maps[mapId(trip)],
                        ),
                      ),
                  for (final item in standalone)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Material(
                        color: pal.surface,
                        borderRadius: BorderRadius.circular(18),
                        child: ListTile(
                          leading: Icon(
                            PhosphorIconsRegular.mapTrifold,
                            color: pal.beacon,
                          ),
                          title: Text(item.name),
                          subtitle: Text(
                            'Offline map · ${formatBytes(item.sizeBytes)}',
                          ),
                          trailing: IconButton(
                            tooltip: 'Delete map',
                            icon: const Icon(PhosphorIconsRegular.trash),
                            onPressed: () => _deleteMap(item),
                          ),
                        ),
                      ),
                    ),
                  if (session.recents.isNotEmpty) ...[
                    const SectionTitle('Recent searches', inset: 16),
                    for (final query in session.recents.take(5))
                      ListTile(
                        contentPadding: const EdgeInsets.only(
                          left: 20,
                          right: 12,
                        ),
                        leading: Icon(
                          PhosphorIconsRegular.clockCounterClockwise,
                          color: pal.muted,
                        ),
                        title: Text(
                          query,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          tooltip: 'Remove $query',
                          icon: const Icon(PhosphorIconsRegular.x, size: 18),
                          onPressed: () => ref
                              .read(sessionProvider.notifier)
                              .update(
                                (s) => s.copyWith(
                                  recents: s.recents
                                      .where((e) => e != query)
                                      .toList(),
                                ),
                              ),
                        ),
                        onTap: () => _search(context, query),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _search(BuildContext context, String query) async {
    final result = await context.push<String>(
      '/search?q=${Uri.encodeQueryComponent(query)}',
    );
    if (!context.mounted || result == null) return;
    ref
        .read(directionsRequestProvider.notifier)
        .open(
          nearby: result.startsWith('nearby:') ? result.substring(7) : null,
        );
    context.go('/map');
  }

  Future<void> _removePlace(
    BuildContext context,
    WidgetRef ref,
    Map<String, String> place,
  ) async {
    final name = place['label']!.split(' · ').last;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove $name?'),
        content: const Text('It will be removed from your saved places.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) => s.copyWith(
            catalog: s.catalog.withSavedPlaces([
              for (final p in s.catalog.savedPlaces)
                if (p['id'] != place['id']) p,
            ]),
          ),
        );
  }

  Widget _emptyJourneys(BuildContext context, SignalPalette pal) {
    return Material(
      color: pal.surface,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          children: [
            const RoadIllustration(),
            const SizedBox(height: 14),
            Text(
              'No saved trips yet',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: pal.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Find a route and tap Save to keep its directions and signal details here.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.4, color: pal.muted),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: () => _search(context, ''),
              icon: const Icon(PhosphorIconsFill.arrowBendUpRight, size: 18),
              label: const Text('Find a route'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _shortcut(
    BuildContext context,
    String name,
    String detail,
    VoidCallback onTap, {
    VoidCallback? remove,
  }) {
    final pal = context.palette;
    final icon = switch (name) {
      'Home' => PhosphorIconsFill.house,
      'Work' => PhosphorIconsFill.briefcase,
      _ => PhosphorIconsFill.bookmarkSimple,
    };
    return Material(
      color: pal.surface,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: remove,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: pal.secondaryContainer,
                child: Icon(icon, color: pal.beacon, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (detail.isNotEmpty)
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: pal.muted, fontSize: 12.5),
                      ),
                  ],
                ),
              ),
              if (remove != null && name != 'Home' && name != 'Work')
                IconButton(
                  tooltip: 'Remove $name',
                  onPressed: remove,
                  icon: const Icon(PhosphorIconsRegular.x, size: 17),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _placePill(
    BuildContext context,
    WidgetRef ref,
    Map<String, String> place,
  ) {
    final label = place['label']!.split(' · ');
    return _shortcut(
      context,
      label.first,
      label.length > 1 ? label.last : '',
      () async {
        if (_opening) return;
        final destination = ref
            .read(sessionProvider)
            ?.catalog
            .places
            .where((p) => p.id == place['id'])
            .firstOrNull;
        if (destination == null) {
          await _search(context, place['name'] ?? label.last);
          return;
        }
        _opening = true;
        try {
          if (ref.read(placesAndRoutesProvider) != null) {
            if (!await ensureRouteStart(context, ref) || !context.mounted) {
              return;
            }
            await planLiveTrip(ref, destination: destination);
          } else {
            ref
                .read(sessionProvider.notifier)
                .update((s) => s.copyWith(destinationId: destination.id));
          }
          if (!context.mounted) return;
          ref.read(directionsRequestProvider.notifier).open();
          context.go('/map');
        } catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(routeFailureText(e, destination.name))),
            );
          }
        } finally {
          _opening = false;
        }
      },
      remove: () => _removePlace(context, ref, place),
    );
  }

  Widget _tripCard(
    BuildContext context,
    WidgetRef ref,
    Session session,
    SavedTrip trip,
    SavedMap? download,
  ) {
    // Everything comes from the trip's own copy of its places and route,
    // never from the live map, which only knows the latest search.
    final catalog = session.catalog;
    final route = trip.routeIn(catalog);
    final from = trip.originIn(catalog)?.name.split(',').first ?? 'Start';
    final to =
        trip.destinationIn(catalog)?.name.split(',').first ?? 'Destination';
    final pal = context.palette;
    final op = session.preferredOperator;
    final segments =
        route?.segments.where((s) => s.km > 0).toList() ??
        const <RouteSegment>[];
    final low = route == null ? 0 : lowSignalMinutes(route, op);
    final operator = operatorLabel(op);
    final warning = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xffffb74d)
        : const Color(0xffbc6200);
    return Material(
      color: pal.surface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _details(context, ref, trip),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      trip.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -.35,
                        height: 1.3,
                        color: pal.text,
                      ),
                    ),
                  ),
                  _menu(context, ref, trip, pal, download),
                ],
              ),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (route != null)
                    MetaLine([
                      if (route.options.mode != RoadMode.car) route.options.mode.label,
                      formatDuration(route.durationMin),
                      '${route.distanceKm.toStringAsFixed(route.distanceKm < 10 ? 1 : 0)} km',
                    ]),
                  if (download != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          PhosphorIconsRegular.checkCircle,
                          size: 15,
                          color: pal.good,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Offline · ${formatBytes(download.sizeBytes)}',
                          style: TextStyle(fontSize: 13, color: pal.muted),
                        ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      from,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: pal.text),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      to,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: pal.text),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              // Keep stretches in driving order so the gaps line up with the journey.
              ExcludeSemantics(
                child: Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: pal.route, width: 3),
                      ),
                      child: const SizedBox.square(dimension: 11),
                    ),
                    if (segments.isEmpty)
                      Expanded(
                        child: ColoredBox(
                          color: pal.border,
                          child: const SizedBox(height: 3),
                        ),
                      ),
                    for (final segment in segments)
                      Expanded(
                        flex: (segment.km * 1000).round().clamp(1, 100000000),
                        child: ColoredBox(
                          color: switch (segment.levelFor(op)) {
                            'weak' || 'none' => warning,
                            'good' || 'moderate' => pal.route,
                            _ => pal.border,
                          },
                          child: const SizedBox(height: 4),
                        ),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: pal.destination,
                      ),
                      child: const SizedBox.square(dimension: 11),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: segments.isEmpty
                        ? Text(
                            route?.name ?? 'Route details',
                            style: TextStyle(color: pal.muted, fontSize: 13),
                          )
                        : Row(
                            children: [
                              Icon(
                                low == 0
                                    ? PhosphorIconsRegular.cellSignalHigh
                                    : PhosphorIconsRegular.cellSignalSlash,
                                color: low == 0 ? pal.good : warning,
                                size: 17,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  low == 0
                                      ? '$operator signal the whole way'
                                      : '${formatDuration(low)} with weak or no $operator signal',
                                  style: TextStyle(
                                    color: pal.text,
                                    fontSize: 13,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: () => _start(context, ref, trip),
                    icon: const Icon(
                      PhosphorIconsFill.navigationArrow,
                      size: 16,
                    ),
                    label: const Text('Start'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _deleteMap(SavedMap item) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete downloaded map?'),
        content: Text(item.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (remove != true || !mounted) return;
    try {
      await ref.read(offlineMapsProvider)?.delete(item.id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Couldn’t delete this map.')),
        );
      }
    }
  }

  Widget _menu(
    BuildContext context,
    WidgetRef ref,
    SavedTrip trip,
    SignalPalette pal,
    SavedMap? download,
  ) {
    return SizedBox(
      width: 36,
      height: 36,
      child: PopupMenuButton<String>(
        tooltip: 'Trip options',
        padding: EdgeInsets.zero,
        iconSize: 20,
        icon: Icon(PhosphorIconsBold.dotsThreeVertical, color: pal.muted),
        onSelected: (v) {
          switch (v) {
            case 'details':
              _details(context, ref, trip);
            case 'rename':
              _rename(context, ref, trip);
            case 'remove':
              _remove(context, ref, trip);
            case 'deleteMap':
              if (download != null) _deleteMap(download);
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'details', child: Text('Details')),
          const PopupMenuItem(value: 'rename', child: Text('Rename')),
          if (download != null)
            const PopupMenuItem(value: 'deleteMap', child: Text('Delete map')),
          const PopupMenuItem(value: 'remove', child: Text('Remove')),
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
            navProgress: 0,
          ),
        );
    context.push('/navigate');
  }
}
