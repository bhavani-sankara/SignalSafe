import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:latlong2/latlong.dart';

import '../../backend/backend.dart' show backendEnabledProvider;
import '../../backend/places_and_routes.dart';
import '../../core/geo.dart';
import '../../core/location.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/location_sheet.dart';
import '../../widgets/session_gate.dart';
import '../auth/require_account.dart';
import 'live_routes.dart';
import 'map_widgets.dart';

/// Where the map was looking when search opened. Results are ranked near
/// the person's GPS position; before there is one, near this instead, the
/// way other map apps search "this area".
class SearchArea extends Notifier<LatLng?> {
  @override
  LatLng? build() => null;

  void set(LatLng? point) => state = point;
}

final searchAreaProvider = NotifierProvider<SearchArea, LatLng?>(
  SearchArea.new,
);

/// Full-screen search. It cross-fades in over the map (see the router), with
/// the field in the same pill shape as the map's search bar so it reads as
/// the bar "opening up".
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.mode = 'destination'});

  final String mode;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _query = TextEditingController();

  // Online search (any country). Empty in demo mode.
  List<PlaceHit> _hits = const [];
  String _hitsFor = '';
  bool _searching = false;
  bool _searchFailed = false;
  CallFailure _searchFailure = CallFailure.server;
  Timer? _debounce;
  int _searchSeq = 0;

  /// The place whose routes are being fetched, to show a spinner on its row.
  String? _planning;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  /// Where online results are ranked from: the phone's real position, else
  /// the part of the map that was on screen. Never the demo catalog's spot.
  LatLng? _rankNear() =>
      ref.read(userLocationProvider).fix ?? ref.read(searchAreaProvider);

  void _onQuery() {
    setState(() {});
    final api = ref.read(placesAndRoutesProvider);
    final q = _query.text.trim();
    _debounce?.cancel();
    if (api == null || q.length < 2) {
      setState(() {
        _hits = const [];
        _hitsFor = '';
        _searching = false;
        _searchFailed = false;
      });
      return;
    }
    // Searched this before (say, after a backspace): show it right away,
    // no waiting for typing to pause and no call.
    final known = api.searchedBefore(q, near: _rankNear());
    if (known != null) {
      _searchSeq++; // anything still on its way is for older text
      setState(() {
        _hits = known;
        _hitsFor = q;
        _searching = false;
        _searchFailed = false;
      });
      return;
    }
    setState(() => _searching = true);
    // Ask once typing pauses, not on every letter.
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final seq = ++_searchSeq;
      final near = _rankNear();
      try {
        final hits = await api
            .search(q, near: near)
            .timeout(const Duration(seconds: 8));
        if (!mounted || seq != _searchSeq) return;
        setState(() {
          _hits = hits;
          _hitsFor = q;
          _searching = false;
          _searchFailed = false;
        });
      } on Object catch (e) {
        if (!mounted || seq != _searchSeq) return;
        setState(() {
          _hits = const [];
          _searching = false;
          _searchFailed = true;
          _searchFailure = callFailure(e);
        });
      }
    });
  }

  /// Picks [place]. Online, real road routes are fetched first, so the map
  /// opens on the right roads; if that fails we stay here and say so.
  Future<void> _choose(Place place, bool origin) async {
    if (widget.mode == 'save') return _save(place);
    final online = ref.read(placesAndRoutesProvider) != null;
    if (online && !origin && !await ensureRouteStart(context, ref)) return;
    if (!mounted) return;
    if (online) {
      setState(() => _planning = place.id);
      try {
        await planLiveTrip(ref, destination: place, asOrigin: origin);
      } on Object catch (e) {
        if (!mounted) return;
        setState(() => _planning = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(routeFailureText(e, place.name))),
        );
        return;
      }
      if (!mounted) return;
    }
    ref.read(sessionProvider.notifier).update((s) {
      final recent = [
        place.name,
        ...s.recents.where((r) => r != place.name),
      ].take(8).toList();
      return s.copyWith(
        originId: origin ? place.id : s.originId,
        destinationId: origin ? s.destinationId : place.id,
        recents: recent,
      );
    });
    context.pop(place.id);
  }

  /// "Add place" in Trips: keeps [place] as a saved place (with its own
  /// name and spot, so it's still there after a restart) and goes back.
  Future<void> _save(Place place) async {
    final already = await savePlace(context, ref, place);
    if (already == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    context.pop();
    messenger.showSnackBar(
      SnackBar(content: Text(savedPlaceText(place, already))),
    );
  }

  /// The "Your location" row when choosing a start: needs location, and
  /// online the routes are fetched again from there.
  Future<void> _startFromHere(Place origin) async {
    final online = ref.read(placesAndRoutesProvider) != null;
    if (online) {
      final fix = await ensureLocation(context, ref, why: LocationWhy.route);
      if (!mounted) return;
      if (fix == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Couldn\'t find where you are. Choose a start point instead.',
            ),
          ),
        );
        return;
      }
    }
    ref
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(originId: origin.id));
    final s = ref.read(sessionProvider);
    if (online && s != null) {
      setState(() => _planning = origin.id);
      try {
        await planLiveTrip(ref, destination: s.destination);
      } on Object {
        if (!mounted) return;
        setState(() => _planning = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Couldn\'t get routes to ${s.destination.name}. Check your '
              'internet and try again.',
            ),
          ),
        );
        return;
      }
    }
    if (mounted) context.pop(origin.id);
  }

  @override
  Widget build(BuildContext context) {
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;
        final q = _query.text.trim().toLowerCase();
        final settingOrigin = widget.mode == 'origin';
        final you = whereYouAre(
          session,
          online: ref.watch(backendEnabledProvider),
          fix: ref.watch(userLocationProvider.select((l) => l.fix)),
        );
        final rankFrom = you ?? ref.watch(searchAreaProvider) ?? session.here;
        final results =
            session.catalog.places.where((place) {
              // Dead zones and signal points are map features, not places you
              // drive to; your own location gets its own row.
              if (const {'blackspot', 'recovery'}.contains(place.category)) {
                return false;
              }
              if (place.category == 'origin') return false;
              // Before you type, only what's actually around you: a first-time
              // user shouldn't see a list of far-off towns they never picked.
              if (q.isEmpty) {
                return you != null && distance(you, place.point) < 25000;
              }
              return place.name.toLowerCase().contains(q) ||
                  place.subtitle.toLowerCase().contains(q) ||
                  place.category.contains(q);
            }).toList()..sort(
              (a, b) => distance(
                rankFrom,
                a.point,
              ).compareTo(distance(rankFrom, b.point)),
            );
        if (q.isEmpty && results.length > 6) {
          results.removeRange(6, results.length);
        }
        final showRecents = q.isEmpty;
        final hits = [
          for (final h
              in _hitsFor.toLowerCase() == q ? _hits : const <PlaceHit>[])
            placeFromHit(h),
        ];
        final hitNames = {for (final h in hits) h.name.toLowerCase()};
        final local = results
            .where((p) => !hitNames.contains(p.name.toLowerCase()))
            .toList();
        final nothing =
            q.isNotEmpty && hits.isEmpty && local.isEmpty && !_searching;
        final origin = session.catalog.places
            .where((p) => p.category == 'origin')
            .firstOrNull;

        return Scaffold(
          backgroundColor: pal.surface,
          body: SafeArea(
            child: MaxWidthContent(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    // Flat state of the search bar: on a page it sits on a
                    // grey fill with a hairline instead of floating.
                    child: Container(
                      height: 54,
                      decoration: searchBarDecoration(context, flat: true),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: 'Back',
                            onPressed: () => context.pop(),
                            icon: Icon(
                              PhosphorIconsRegular.arrowLeft,
                              color: pal.text,
                            ),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _query,
                              autofocus: true,
                              onChanged: (_) => _onQuery(),
                              style: TextStyle(fontSize: 16, color: pal.text),
                              decoration: InputDecoration(
                                hintText: settingOrigin
                                    ? 'Choose a start point'
                                    : widget.mode == 'save'
                                    ? 'Search for a place to save'
                                    : 'Search places',
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintStyle: TextStyle(
                                  color: pal.muted,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ),
                          if (_query.text.isNotEmpty)
                            IconButton(
                              tooltip: 'Clear search',
                              onPressed: () {
                                _query.clear();
                                _onQuery();
                              },
                              icon: Icon(
                                PhosphorIconsRegular.x,
                                color: pal.muted,
                              ),
                            )
                          else
                            const SizedBox(width: 12),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: nothing
                        ? _empty(context)
                        : ListView(
                            padding: const EdgeInsets.only(bottom: 24),
                            children: [
                              if (settingOrigin && q.isEmpty && origin != null)
                                _row(
                                  context,
                                  icon: PhosphorIconsFill.navigationArrow,
                                  tint: pal.beacon.withValues(alpha: 0.12),
                                  iconColor: pal.beacon,
                                  title: 'Your location',
                                  onTap: () => _startFromHere(origin),
                                ),
                              if (showRecents &&
                                  session.recents.isNotEmpty) ...[
                                _label(context, 'Recent'),
                                for (final r in session.recents)
                                  _row(
                                    context,
                                    icon: PhosphorIconsRegular
                                        .clockCounterClockwise,
                                    tint: pal.elevated,
                                    iconColor: pal.muted,
                                    title: r,
                                    onTap: () {
                                      _query.text = r;
                                      _onQuery();
                                    },
                                    trailing: Icon(
                                      PhosphorIconsRegular.arrowUpLeft,
                                      color: pal.muted,
                                      size: 18,
                                    ),
                                  ),
                                const SizedBox(height: 8),
                              ],
                              if (q.isEmpty && local.isNotEmpty)
                                _label(context, 'Nearby'),
                              if (q.isEmpty &&
                                  local.isEmpty &&
                                  session.recents.isEmpty)
                                _hint(context),
                              if (_searching && hits.isEmpty)
                                _row(
                                  context,
                                  icon: PhosphorIconsRegular.magnifyingGlass,
                                  tint: pal.elevated,
                                  iconColor: pal.muted,
                                  title: 'Searching…',
                                  onTap: () {},
                                ),
                              if (_searchFailed)
                                _row(
                                  context,
                                  icon: _searchFailure == CallFailure.offline
                                      ? PhosphorIconsRegular.wifiSlash
                                      : PhosphorIconsRegular.warningCircle,
                                  tint: pal.elevated,
                                  iconColor: pal.muted,
                                  title: searchFailureText(_searchFailure),
                                  subtitle: 'Tap to try again. Places saved in the app are below.',
                                  onTap: _onQuery,
                                ),
                              for (final (i, place) in [
                                ...hits,
                                ...local,
                              ].indexed)
                                _placeRow(
                                      context,
                                      session,
                                      place,
                                      settingOrigin,
                                    )
                                    .animate(key: ValueKey('$q-${place.id}'))
                                    .fadeIn(
                                      delay: Motion.reduced(context)
                                          ? Duration.zero
                                          : (18 * i.clamp(0, 10)).ms,
                                      duration: 200.ms,
                                    ),
                              if (_hitsFor.toLowerCase() == q &&
                                  _hits.isNotEmpty)
                                _SearchCredit(source: _hits.first.source),
                            ],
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

  Widget _label(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
    child: Text(
      text,
      style: TextStyle(
        color: context.palette.muted,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required Color tint,
    required Color iconColor,
    required String title,
    String? subtitle,
    Widget? trailing,
    required VoidCallback onTap,
  }) {
    final pal = context.palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
              child: Icon(icon, size: 19, color: iconColor),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: pal.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: pal.muted, fontSize: 13),
                    ),
                  ],
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  Widget _placeRow(
    BuildContext context,
    Session session,
    Place place,
    bool origin,
  ) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // As the crow flies, like other map apps' search lists; the road
    // distance and drive time come with the routes once a place is picked.
    // Only from where you really are: before a GPS fix there's no "you".
    final you = whereYouAre(
      session,
      online: ref.read(backendEnabledProvider),
      fix: ref.read(userLocationProvider).fix,
    );
    final km = you == null ? null : distance(you, place.point) / 1000;
    return _row(
      context,
      icon: categoryIcon(place.category),
      tint: categoryTint(place.category, dark),
      iconColor: categoryAccent(place.category, pal),
      title: place.name,
      subtitle: [
        if (km != null && km > 0.05)
          '${km.toStringAsFixed(km < 10 ? 1 : 0)} km',
        if (place.subtitle.isNotEmpty) place.subtitle,
      ].join('  ·  '),
      trailing: _planning == place.id
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
      onTap: () {
        if (_planning == null) _choose(place, origin);
      },
    );
  }

  /// Shown before typing when there's nothing recent or nearby yet.
  Widget _hint(BuildContext context) {
    final pal = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 0),
      child: Column(
        children: [
          Icon(PhosphorIconsRegular.mapTrifold, size: 32, color: pal.muted),
          const SizedBox(height: 12),
          Text(
            'Where are you headed?',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Search any town, address or landmark to see where your '
            'signal drops on the way.',
            textAlign: TextAlign.center,
            style: TextStyle(color: pal.muted),
          ),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final pal = context.palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              PhosphorIconsRegular.magnifyingGlass,
              size: 32,
              color: pal.muted,
            ),
            const SizedBox(height: 12),
            Text(
              'No places found',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'Try another name.',
              textAlign: TextAlign.center,
              style: TextStyle(color: pal.muted),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () {
                _query.clear();
                _onQuery();
              },
              child: const Text('Clear search'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Credits under online results. Geoapify's free plan requires a Geoapify
/// credit, and every OpenStreetMap-based service requires the OSM one.
class _SearchCredit extends StatelessWidget {
  const _SearchCredit({this.source});

  final String? source;

  @override
  Widget build(BuildContext context) {
    final by = source == null ? '' : 'Search by $source · ';
    return Semantics(
      link: true,
      child: InkWell(
        onTap: () => launchUrl(
          Uri.parse('https://www.openstreetmap.org/copyright'),
          mode: LaunchMode.externalApplication,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Text(
            '$by© OpenStreetMap contributors',
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
        ),
      ),
    );
  }
}

/// Keeps [place] as a saved place (with its own name and spot, so it's still
/// there after a restart). Needs an account. Returns whether it was already
/// saved, or null when the person didn't sign in.
Future<bool?> savePlace(
  BuildContext context,
  WidgetRef ref,
  Place place,
) async {
  if (!await requireAccount(
        context,
        ref,
        'Sign in to save places. They\'re backed up to your account.',
      ) ||
      !context.mounted) {
    return null;
  }
  var already = false;
  ref.read(sessionProvider.notifier).update((s) {
    final have = s.catalog.savedPlaces;
    already = have.any((c) => c['id'] == place.id);
    if (already) return s;
    return s.copyWith(
      catalog: s.catalog.withLive(place: place).withSavedPlaces([
        ...have,
        {
          'id': place.id,
          'label': place.name.split(',').first,
          'name': place.name,
          'lat': '${place.point.latitude}',
          'lng': '${place.point.longitude}',
        },
      ]),
    );
  });
  return already;
}

/// "Saved Apollo Pharmacy" / "Apollo Pharmacy is already saved".
String savedPlaceText(Place place, bool already) {
  final name = place.name.split(',').first;
  return already ? '$name is already saved' : 'Saved $name';
}

/// Routes start from "Your location" unless another start was picked.
/// Makes sure we know where that is, asking for location if needed.
/// False (with a note on screen) when we can't.
Future<bool> ensureRouteStart(BuildContext context, WidgetRef ref) async {
  final s = ref.read(sessionProvider);
  if (s == null || s.origin.category != 'origin') return true;
  if (ref.read(userLocationProvider).fix != null) return true;
  final fix = await ensureLocation(context, ref, why: LocationWhy.route);
  if (fix != null || !context.mounted) return fix != null;
  final blocked =
      ref.read(userLocationProvider).access == LocationAccess.blocked;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: const Text(
        'Routes start from your location. Allow location to plan one, '
        'or open Directions and choose a start point.',
      ),
      action: blocked
          ? SnackBarAction(
              label: 'Settings',
              onPressed: () =>
                  ref.read(userLocationProvider.notifier).openSettings(),
            )
          : null,
    ),
  );
  return false;
}

/// The snackbar text when routes can't be loaded. Only blames the person's
/// connection when the request really didn't get through.
String routeFailureText(Object error, String place) {
  if (error is NoRouteFound) return 'No road route found to $place.';
  return switch (callFailure(error)) {
    CallFailure.offline =>
      'You\'re offline. Connect to the internet to get routes to $place.',
    CallFailure.slow =>
      'Getting routes to $place is taking too long. Try again in a moment.',
    CallFailure.server =>
      'Couldn\'t load routes to $place right now. Try again in a moment.',
  };
}

/// The row title when online search fails.
String searchFailureText(CallFailure why) => switch (why) {
  CallFailure.offline => 'You\'re offline, so search can\'t look online',
  CallFailure.slow => 'Search is taking too long. Try again in a moment',
  CallFailure.server => 'Search isn\'t working right now. Try again soon',
};
