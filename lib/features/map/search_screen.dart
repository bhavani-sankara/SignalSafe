import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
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
import '../../backend/help_points.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/location_sheet.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/staged_sheet.dart';
import '../auth/require_account.dart';
import 'live_routes.dart';
import 'map_widgets.dart';
import 'travel_modes.dart';
import 'voice_search.dart';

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
  const SearchScreen({
    super.key,
    this.mode = 'destination',
    this.initialQuery,
    this.saveLabel,
  });
  final String? initialQuery;
  final String? saveLabel;

  final String mode;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  String? _labelToSave;
  bool get _saving => widget.mode == 'save' || _labelToSave != null;
  final _focus = FocusNode();
  final _query = TextEditingController();
  bool _voiceSearching = false;

  Future<void> _voiceSearch() async {
    if (_voiceSearching || _planning != null) return;
    _focus.unfocus();
    setState(() => _voiceSearching = true);
    try {
      final text = await recognizePlaceName();
      if (!mounted || text == null || ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      _query.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _onQuery();
    } on PlatformException catch (error) {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(voiceSearchErrorMessage(error))),
      );
    } finally {
      if (mounted) setState(() => _voiceSearching = false);
    }
  }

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
  RoadMode? _roadMode;
  bool _transit = false;

  @override
  void initState() {
    super.initState();
    _labelToSave = widget.saveLabel;
    if (widget.initialQuery != null) {
      _query.text = widget.initialQuery!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onQuery();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _focus.dispose();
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

  bool get _current => ModalRoute.of(context)?.isCurrent == true;

  /// Picks [place]. Online, real road routes are fetched first, so the map
  /// opens on the right roads; if that fails we stay here and say so.
  Future<void> _choose(Place place, bool origin) async {
    if (_planning != null) return;
    if (widget.mode == 'stop') {
      Navigator.of(context).pop(place);
      return;
    }
    if (_saving) return _save(place);
    final api = ref.read(placesAndRoutesProvider);
    final online = api != null;
    if (online && !origin && !await ensureRouteStart(context, ref)) return;
    if (!mounted || !_current || _planning != null) return;
    if (online) {
      final session = ref.read(sessionProvider)!;
      if (_transit) {
        _focus.unfocus();
        await showTransit(context, api, session.origin, place, hasStops: false);
        return;
      }
      final mode = _roadMode ?? session.travelMode;
      final settings = origin || place.id == session.destinationId
          ? session.route.options.withMode(mode)
          : TripOptions(mode: mode);
      if (!settings.avoid.every(mode.supportsAvoid)) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Turn off toll and highway avoidance in Route options first.'),
        ));
        return;
      }
      setState(() => _planning = place.id);
      try {
        await planLiveTrip(
          ref,
          destination: place,
          asOrigin: origin,
          options: settings,
          stillActive: () => mounted && _current,
        );
      } on Object catch (e) {
        if (!mounted || !_current) return;
        setState(() => _planning = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(routeFailureText(e, place.name))),
        );
        return;
      }
      if (!mounted || !_current) return;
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
    final already = await savePlace(context, ref, place, label: _labelToSave);
    if (already == null || !mounted || !_current) return;
    final messenger = ScaffoldMessenger.of(context);
    if (_labelToSave != null && widget.mode != 'save') {
      setState(() => _labelToSave = null);
      _query.clear();
      _onQuery();
    } else {
      context.pop();
    }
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
      if (!mounted || !_current) return;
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
    final s = ref.read(sessionProvider);
    if (online && s != null) {
      setState(() => _planning = origin.id);
      try {
        await planLiveTrip(
          ref,
          destination: s.destination,
          origin: s.catalog.place(origin.id),
          stillActive: () => mounted && _current,
        );
      } on Object {
        if (!mounted || !_current) return;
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
    } else {
      ref.read(sessionProvider.notifier).update(
        (s) => s.copyWith(originId: origin.id),
      );
    }
    if (mounted && _current) context.pop(origin.id);
  }

  @override
  Widget build(BuildContext context) {
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;
        final q = _query.text.trim().toLowerCase();
        final settingOrigin = widget.mode == 'origin';
        final online = ref.watch(backendEnabledProvider);
        final you = whereYouAre(
          session,
          online: online,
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
              if (online &&
                  helpKinds.contains(place.category) &&
                  !place.id.startsWith('osm:')) {
                return false;
              }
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
                      height: 50,
                      decoration: searchBarDecoration(context, flat: true),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: 'Back',
                            onPressed: () {
                              if (_labelToSave != null &&
                                  widget.mode != 'save') {
                                _labelToSave = null;
                                _query.clear();
                                _onQuery();
                              } else {
                                if (widget.mode == 'stop') {
                                  Navigator.of(context).pop();
                                } else {
                                  context.pop();
                                }
                              }
                            },
                            icon: Icon(
                              PhosphorIconsRegular.arrowLeft,
                              color: pal.text,
                            ),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _query,
                              focusNode: _focus,
                              autofocus: widget.initialQuery == null,
                              onChanged: (_) => _onQuery(),
                              style: TextStyle(fontSize: 16, color: pal.text),
                              decoration: InputDecoration(
                                hintText: widget.mode == 'stop' ? 'Search for a stop' : settingOrigin
                                    ? 'Choose a start point'
                                    : _labelToSave != null
                                    ? 'Set $_labelToSave location'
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
                            ),
                          if (voiceSearchSupported)
                            IconButton(
                              tooltip: 'Search by voice',
                              onPressed: _voiceSearching || _planning != null
                                  ? null
                                  : _voiceSearch,
                              icon: Icon(
                                PhosphorIconsRegular.microphone,
                                color: pal.text,
                              ),
                            )
                          else if (_query.text.isEmpty)
                            const SizedBox(width: 12),
                        ],
                      ),
                    ),
                  ),
                  if (widget.mode == 'destination' && !_saving &&
                      ref.watch(placesAndRoutesProvider) != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: TravelModes(
                        selected: _transit ? null : _roadMode ?? session.travelMode,
                        onChanged: _planning != null ? null : (mode) => setState(() {
                          _transit = mode == null;
                          _roadMode = mode;
                        }),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: nothing
                        ? _empty(context)
                        : ListView(
                            padding: const EdgeInsets.only(bottom: 24),
                            children: [
                              if (q.isEmpty && !_saving && widget.mode != 'stop') ...[
                                _shortcuts(session, settingOrigin),
                                Divider(
                                  height: 12,
                                  thickness: 5,
                                  color: pal.elevated,
                                ),
                              ],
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
                                    subtitle: session.catalog.places
                                        .where(
                                          (p) =>
                                              p.name == r &&
                                              p.id.startsWith('osm:'),
                                        )
                                        .firstOrNull
                                        ?.subtitle,
                                    trailing: IconButton(
                                      tooltip: 'Remove $r from recent searches',
                                      icon: Icon(
                                        PhosphorIconsRegular.x,
                                        color: pal.muted,
                                        size: 18,
                                      ),
                                      onPressed: () => ref
                                          .read(sessionProvider.notifier)
                                          .update(
                                            (s) => s.copyWith(
                                              recents: s.recents
                                                  .where((e) => e != r)
                                                  .toList(),
                                            ),
                                          ),
                                    ),
                                  ),
                                const SizedBox(height: 8),
                              ],
                              if (q.isEmpty && !_saving && !settingOrigin && widget.mode != 'stop') ...[
                                _label(context, 'Explore nearby'),
                                for (final (id, label) in mapCategories)
                                  _row(
                                    context,
                                    icon: categoryIcon(id),
                                    tint: pal.secondaryContainer,
                                    iconColor: pal.beacon,
                                    title: '$label near me',
                                    onTap: () => context.pop('nearby:$id'),
                                  ),
                              ],
                              if (q.isEmpty && local.isNotEmpty)
                                _label(context, 'Nearby'),
                              if (q.isEmpty &&
                                  (_saving || settingOrigin) &&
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

  Widget _shortcuts(Session session, bool origin) {
    final pal = context.palette;
    final saved = session.catalog.savedPlaces;
    Place? resolve(Map<String, String> chip) =>
        session.catalog.places.where((p) => p.id == chip['id']).firstOrNull;
    Widget shortcut(String label, IconData icon) {
      final chip = saved
          .where((s) => s['label']?.split(' · ').first == label)
          .firstOrNull;
      final place = chip == null ? null : resolve(chip);
      return Expanded(
        child: InkWell(
          onTap: () {
            if (place != null) {
              _choose(place, origin);
            } else {
              setState(() => _labelToSave = label);
              FocusScope.of(context).requestFocus(_focus);
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: pal.secondaryContainer,
                  child: Icon(icon, color: pal.beacon, size: 18),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          color: pal.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        place?.name ?? 'Set location',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: pal.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        shortcut('Home', PhosphorIconsFill.house),
        Container(color: pal.border, width: 1, height: 30),
        shortcut('Work', PhosphorIconsFill.briefcase),
        TextButton.icon(
          onPressed: () async {
            FocusScope.of(context).unfocus();
            final choice = await showStagedSheet<Place>(
              context: context,
              title: 'Saved places',
              builder: (ctx) => ListView(
                shrinkWrap: true,
                children: [
                  for (final chip in saved)
                    if (resolve(chip) case final place?)
                      ListTile(
                        leading: const Icon(Icons.bookmark_outline),
                        title: Text(chip['label'] ?? place.name),
                        onTap: () => Navigator.pop(ctx, place),
                      ),
                  ListTile(
                    leading: const Icon(Icons.add),
                    title: const Text('Add place'),
                    onTap: () {
                      Navigator.pop(ctx);
                      context.push('/search?mode=save');
                    },
                  ),
                ],
              ),
            );
            if (mounted && choice != null) await _choose(choice, origin);
          },
          icon: const Icon(Icons.more_horiz),
          label: const Text('More'),
        ),
      ],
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
  Place place, {
  String? label,
}) async {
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
    if (already && label == null) return s;
    if (label != null) already = false;
    return s.copyWith(
      catalog: s.catalog.withLive(place: place).withSavedPlaces([
        for (final entry in have)
          if (entry['id'] != place.id &&
              (label == null || entry['label']?.split(' · ').first != label))
            entry,
        {
          'id': place.id,
          'label': label == null
              ? place.name.split(',').first
              : "$label · ${place.name.split(',').first}",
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
  if (error is ModeUnavailable) return '${error.mode.label} routing is unavailable. Try another mode.';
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
