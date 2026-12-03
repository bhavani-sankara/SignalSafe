import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/backend.dart' show backendEnabledProvider;
import '../../core/geo.dart';
import '../../core/location.dart';
import '../../core/models.dart';
import '../../core/region.dart';
import '../../core/session.dart';
import '../../core/sim.dart' show networkKnownProvider;
import '../../maps/offline_maps.dart' show offlineMapsProvider;
import '../../signal/signal_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/location_sheet.dart';
import '../../widgets/map_motion.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/spring_sheet.dart';
import '../../widgets/staged_sheet.dart';
import '../assistant/assistant_screen.dart' show assistantShowRoute;
import '../auth/require_account.dart';
import 'map_sheets.dart';
import 'map_widgets.dart';
import 'offline_map_sheet.dart';

/// Explore = looking around (search pill + chips + "around you" sheet).
/// Directions = a route between two places is on screen.
enum MapMode { explore, directions }

/// Other tabs (Trips) ask the map to open the Drive sheet for whatever
/// origin, destination and route are in the session.
class DirectionsRequest extends Notifier<int> {
  @override
  int build() => 0;

  void open() => state++;
}

final directionsRequestProvider = NotifierProvider<DirectionsRequest, int>(
  DirectionsRequest.new,
);

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key, this.initialMode = MapMode.explore});

  final MapMode initialMode;

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with TickerProviderStateMixin {
  final _map = MapController();
  late final _camera = MapCameraAnimator(map: _map, vsync: this);
  final _sheet = SpringSheetController();
  final _routeHit = LayerHitNotifier<String>(null);

  /// 0 → 1 over the staged directions reveal: routes draw, then bubbles pop.
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  late MapMode _mode = widget.initialMode;
  bool _loadingRoutes = false;
  Timer? _loadingTimer;

  String? _category;
  bool _essentials = true;
  bool _blackspots = true;

  @override
  void initState() {
    super.initState();
    if (_mode == MapMode.directions) _reveal.value = 1;
    unawaited(_firstLocationAsk());
  }

  /// The first time the map opens, say why we'd like location and offer
  /// the system prompt. Once (Allow or Not now); after that only the things
  /// that need it (My location, planning a route, SOS) ask again.
  Future<void> _firstLocationAsk() async {
    if (!ref.read(backendEnabledProvider)) return; // demo: fixed demo spot
    final loc = ref.read(userLocationProvider.notifier);
    final access = await loc.refresh();
    if (access == LocationAccess.granted) return;
    // Let the map settle on screen first so the sheet has context.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!mounted || ref.read(userLocationProvider).askedBefore) return;
    await showLocationSheet(context);
  }

  /// My location: centre on the phone, asking for location if needed.
  Future<void> _locate(Session session) async {
    if (!ref.read(backendEnabledProvider)) {
      _camera.moveTo(
        session.here,
        13,
        duration: Motion.of(context, Motion.recenter),
      );
      return;
    }
    // Centre on what we know right away, then on the fresh fix.
    final known = ref.read(userLocationProvider).fix;
    if (known != null) {
      _camera.moveTo(known, 15, duration: Motion.of(context, Motion.recenter));
    }
    final fix = await ensureLocation(context, ref, why: LocationWhy.locate);
    if (!mounted || fix == null) return;
    _camera.moveTo(fix, 15, duration: Motion.of(context, Motion.recenter));
  }

  @override
  void dispose() {
    _loadingTimer?.cancel();
    _camera.dispose();
    _reveal.dispose();
    _sheet.dispose();
    _routeHit.dispose();
    super.dispose();
  }

  // ── Mode changes (the staged reveal) ─────────────────────────────────────

  /// Directions: the sheet swaps to shimmering placeholders, the top pill
  /// becomes the from/to card, the camera glides out to fit the route, the
  /// routes draw themselves, and the time/signal bubbles pop in last.
  void _enterDirections(Session session) {
    final reduced = Motion.reduced(context);
    setState(() {
      _mode = MapMode.directions;
      _loadingRoutes = !reduced;
      _category = null;
    });
    // The Drive sheet is about your own network.
    if (session.operatorFilter != session.preferredOperator) {
      ref
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(operatorFilter: s.preferredOperator));
    }
    _sheet.snapTo(SheetDetent.half);
    _loadingTimer?.cancel();
    _loadingTimer = Timer(Motion.skeletonHold, () {
      if (mounted) setState(() => _loadingRoutes = false);
    });
    if (reduced) {
      _reveal.value = 1;
    } else {
      _reveal.forward(from: 0);
    }
    _fitRoutes(session);
  }

  void _exitDirections(Session session) {
    _loadingTimer?.cancel();
    setState(() {
      _mode = MapMode.explore;
      _loadingRoutes = false;
    });
    _reveal.value = 0;
    _sheet.snapTo(SheetDetent.peek);
    _camera.moveTo(
      session.here,
      11.5,
      duration: Motion.of(context, Motion.recenter),
    );
  }

  void _fitRoutes(Session session) {
    final all = [for (final r in session.catalog.routes) ...r.points];
    _camera.fitBounds(
      LatLngBounds.fromPoints(all),
      // Wide side margins so time bubbles on the outer routes stay on
      // screen.
      padding: EdgeInsets.fromLTRB(
        96,
        170,
        96,
        DirectionsBody.halfHeight + MediaQuery.paddingOf(context).bottom + 24,
      ),
      duration: Motion.of(context, Motion.camera),
    );
  }

  /// A route-preference chip changed: apply it and switch to whichever route
  /// now ranks first.
  void _selectRoute(String id) {
    if (id == ref.read(sessionProvider)?.selectedRouteId) return;
    ref
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(selectedRouteId: id));
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    ref.listen(directionsRequestProvider, (_, _) {
      final session = ref.read(sessionProvider);
      if (session != null) _enterDirections(session);
    });
    // The first fix of this run: fly there, unless a route is on screen.
    ref.listen(userLocationProvider.select((l) => l.fix), (prev, fix) {
      if (prev == null && fix != null && _mode == MapMode.explore) {
        _camera.moveTo(fix, 13, duration: Motion.of(context, Motion.recenter));
      }
    });
    return SessionGate(
      builder: (context, session) {
        final directions = _mode == MapMode.directions;
        final hereLevel = directions ? null : _hereLevel(session);
        return Scaffold(
          resizeToAvoidBottomInset: false,
          body: Stack(
            children: [
              Positioned.fill(child: _buildMap(context, session)),

              // Map buttons ride on top of the sheet and fade as it rises.
              _FloatingControls(
                sheet: _sheet,
                directions: directions,
                onLayers: () => _layers(context),
                onLocate: () => _locate(session),
              ),

              SpringSheet(
                controller: _sheet,
                // Peek: handle + title row (+ the pill footer in Drive).
                peekHeight: directions ? 22 + DirectionsHeader.height + 65 : 88,
                halfFraction: 0.42,
                // Opens tucked at the bottom: just the area + signal chip,
                // until you drag it, tap a spot, or search.
                initialDetent: widget.initialMode == MapMode.directions
                    ? SheetDetent.half
                    : SheetDetent.peek,
                // Drive stops right under the ETA line and Explore right under
                // the Signal Check card, so nothing peeks in half-cut.
                halfHeight: directions
                    ? DirectionsBody.halfHeight
                    : ExploreBody.halfHeight,
                header: AnimatedBuilder(
                  animation: _sheet,
                  builder: (context, _) => AnimatedSwitcher(
                    duration: Motion.of(context, Motion.standard),
                    switchInCurve: Motion.enter,
                    switchOutCurve: Motion.exit,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.topCenter,
                      children: [...previous, ?current],
                    ),
                    child: directions
                        ? DirectionsHeader(
                            key: const ValueKey('dir'),
                            session: session,
                            onClose: () => _exitDirections(session),
                          )
                        : ExploreHeader(
                            key: const ValueKey('explore'),
                            session: session,
                            expansion: _sheet.expansion,
                            lift: _sheet.lift,
                            onCollapse: () => _sheet.snapTo(SheetDetent.half),
                            hereLevel: hereLevel,
                            onHere: () => _openAssistant(
                              session,
                              'How\'s my signal right here?',
                            ),
                          ),
                  ),
                ),
                footer: AnimatedSwitcher(
                  duration: Motion.of(context, Motion.standard),
                  switchInCurve: Motion.enter,
                  switchOutCurve: Motion.exit,
                  transitionBuilder: (child, a) => SizeTransition(
                    sizeFactor: a,
                    alignment: Alignment.topCenter,
                    child: FadeTransition(opacity: a, child: child),
                  ),
                  child: directions
                      ? DirectionsFooter(
                          key: const ValueKey('dir-footer'),
                          onStart: () => _start(context, session),
                          onAddStop: () => _toast(
                            context,
                            'Adding stops isn\'t available yet',
                            PhosphorIconsRegular.mapPinPlus,
                          ),
                          onShare: () => _share(context),
                          onSave: () => _save(context),
                          onOffline: () => _offline(context),
                        )
                      : const SizedBox(width: double.infinity),
                ),
                builder: (context, scroll, physics) => AnimatedSwitcher(
                  duration: Motion.of(context, Motion.standard),
                  switchInCurve: Motion.enter,
                  switchOutCurve: Motion.exit,
                  child: directions
                      ? DirectionsBody(
                          key: const ValueKey('dir'),
                          session: session,
                          scroll: scroll,
                          physics: physics,
                          loading: _loadingRoutes,
                          onDestination: () =>
                              _placeSheet(context, session.destination),
                          onSelectRoute: _selectRoute,
                          onCompare: () => _compareSheet(context),
                        )
                      : ExploreBody(
                          key: const ValueKey('explore'),
                          session: session,
                          networkKnown: ref.watch(networkKnownProvider),
                          scroll: scroll,
                          physics: physics,
                          onAsk: ([q]) => _openAssistant(session, q),
                          onPlace: (p) => _placeSheet(context, p),
                          onReport: (r) => _reportSheet(context, r),
                          onSeeCommunity: () => context.go('/community'),
                        ),
                ),
              ),

              // Top chrome: search pill ↔ from/to card. Slides up and fades
              // out as the sheet goes full, so the sheet header becomes the
              // top bar.
              _TopChrome(
                sheet: _sheet,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedSize(
                      duration: Motion.of(context, Motion.standard),
                      curve: Motion.enter,
                      alignment: Alignment.topCenter,
                      child: AnimatedSwitcher(
                        duration: Motion.of(context, Motion.standard),
                        switchInCurve: Motion.enter,
                        switchOutCurve: Motion.exit,
                        transitionBuilder: (child, a) => FadeTransition(
                          opacity: a,
                          child: ScaleTransition(
                            scale: Tween(begin: 0.96, end: 1.0).animate(a),
                            alignment: Alignment.topCenter,
                            child: child,
                          ),
                        ),
                        child: directions
                            ? Padding(
                                key: const ValueKey('fromto'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: FromToCard(
                                  origin: session.origin.name,
                                  destination: session.destination.name,
                                  onBack: () => _exitDirections(session),
                                  onOrigin: () =>
                                      _search(context, session, 'origin'),
                                  onDestination: () =>
                                      _search(context, session, 'destination'),
                                  onSwap: () => ref
                                      .read(sessionProvider.notifier)
                                      .update(
                                        (s) => s.copyWith(
                                          originId: s.destinationId,
                                          destinationId: s.originId,
                                        ),
                                      ),
                                ),
                              )
                            : Column(
                                key: const ValueKey('search'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: SearchPill(
                                      onSearch: () => _search(
                                        context,
                                        session,
                                        'destination',
                                      ),
                                      onVoice: () => _toast(
                                        context,
                                        'Voice search isn\'t available yet',
                                        PhosphorIconsRegular.microphone,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  CategoryChips(
                                    onAssistant: () => _openAssistant(session),
                                    selected: _category,
                                    onSelected: (c) => setState(() {
                                      _category = c;
                                      _essentials = true;
                                    }),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Map ───────────────────────────────────────────────────────────────────

  Widget _buildMap(BuildContext context, Session session) {
    final pal = context.palette;
    final directions = _mode == MapMode.directions;
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: session.here,
        initialZoom: directions ? 8.4 : 11.5,
        // Standard OSM land colour, so tiles that are still downloading
        // read as map instead of grey holes. Tiles are shown unfiltered in
        // both themes, like the original app.
        backgroundColor: const Color(0xFFF2EFE9),
        onMapReady: () {
          if (directions) _fitRoutes(session);
        },
        onPositionChanged: (_, hasGesture) {
          if (hasGesture && _camera.isAnimating) _camera.stop();
        },
        onLongPress: (_, pt) => _droppedPin(context, session, pt),
        // Tapping the map in Drive tucks the sheet down to its header and
        // pill row, like Maps.
        // Tapping empty map tucks the sheet back down (Drive keeps its
        // header and pill row; Explore keeps the area strip).
        onTap: (_, _) {
          if (_sheet.detent != SheetDetent.peek) {
            _sheet.snapTo(SheetDetent.peek);
          }
        },
      ),
      children: [
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.signalsafe.app',
          // Keep more already-loaded tiles around (and fetch a ring past the
          // viewport) so camera glides land on painted map, not blanks.
          keepBuffer: 5,
          panBuffer: 2,
          tileDisplay: const TileDisplay.fadeIn(
            duration: Duration(milliseconds: 220),
          ),
        ),
        if (_blackspots)
          PolygonLayer(
            polygons: [
              for (final spot in session.catalog.blackspots)
                Polygon(
                  points: spot.points,
                  color: pal.moderate.withValues(alpha: 0.12),
                  borderColor: pal.moderate.withValues(alpha: 0.45),
                  borderStrokeWidth: 1.2,
                ),
            ],
          ),
        if (directions)
          AnimatedBuilder(
            animation: _reveal,
            builder: (context, _) => _routeLayer(context, session, pal),
          ),
        MarkerLayer(markers: _poiMarkers(context, session, pal)),
        if (directions)
          AnimatedBuilder(
            animation: _reveal,
            builder: (context, _) =>
                MarkerLayer(markers: _routeMarkers(context, session, pal)),
          ),
        // Online, the blue dot means "the phone is here": without a fix
        // there's nothing honest to show.
        if (!ref.watch(backendEnabledProvider) ||
            ref.watch(userLocationProvider.select((l) => l.fix != null)))
          MarkerLayer(
            markers: [
              Marker(
                point: session.here,
                width: 84,
                height: 84,
                child: Semantics(
                  label: 'Your location',
                  child: const _LocationPuck(),
                ),
              ),
            ],
          ),
        const RichAttributionWidget(
          alignment: AttributionAlignment.bottomLeft,
          attributions: [TextSourceAttribution('OpenStreetMap contributors')],
        ),
      ],
    );
  }

  double get _drawT => const Interval(
    0.25,
    0.62,
    curve: Curves.easeInOut,
  ).transform(_reveal.value);

  Widget _routeLayer(BuildContext context, Session session, SignalPalette pal) {
    final t = _drawT;
    if (t <= 0) return const SizedBox.shrink();
    final route = session.route;
    final op = session.operatorFilter;
    final slices = splitByWeight(
      trimPolyline(route.points, 1), // full slices, trimmed below
      route.segments.map((s) => s.km).toList(),
    );
    final alternates = session.catalog.routes.where((r) => r.id != route.id);

    // Selected route drawn progressively: slices are trimmed so the whole
    // line grows from start to end.
    final totalSlices = slices.length;
    final selected = <Polyline<String>>[];
    for (var i = 0; i < totalSlices; i++) {
      final sliceStart = i / totalSlices;
      final sliceEnd = (i + 1) / totalSlices;
      if (t <= sliceStart) break;
      final local = ((t - sliceStart) / (sliceEnd - sliceStart)).clamp(
        0.0,
        1.0,
      );
      final pts = trimPolyline(slices[i], local);
      final low = _isLow(route.segments[i].levelFor(op));
      selected
        ..add(Polyline(points: pts, color: Colors.white, strokeWidth: 12))
        ..add(
          Polyline(
            points: pts,
            color: low ? pal.moderate : pal.route,
            strokeWidth: 7,
            pattern: low
                ? const StrokePattern.dotted(spacingFactor: 1.6)
                : const StrokePattern.solid(),
          ),
        );
    }

    return MouseRegion(
      hitTestBehavior: HitTestBehavior.deferToChild,
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          final hit = _routeHit.value?.hitValues;
          if (hit != null && hit.isNotEmpty) _selectRoute(hit.first);
        },
        child: PolylineLayer<String>(
          hitNotifier: _routeHit,
          minimumHitbox: 18,
          polylines: [
            for (final r in alternates) ...[
              Polyline(
                points: trimPolyline(r.points, t),
                color: Colors.white,
                strokeWidth: 9,
                hitValue: r.id,
              ),
              Polyline(
                points: trimPolyline(r.points, t),
                color: Color.alphaBlend(
                  pal.route.withValues(alpha: 0.4),
                  pal.surface,
                ),
                strokeWidth: 5.5,
                hitValue: r.id,
              ),
            ],
            ...selected,
          ],
        ),
      ),
    );
  }

  List<Marker> _routeMarkers(
    BuildContext context,
    Session session,
    SignalPalette pal,
  ) {
    final markers = <Marker>[];
    final route = session.route;
    final op = session.operatorFilter;

    if (_drawT >= 1) {
      markers.add(_destinationPin(context, session, pal));
    }

    // Time/signal bubbles pop in last, one after another. Each sits where
    // its route splits away from the others, on the outer side, with a
    // little tail touching the line, so they never stack.
    final routes = session.catalog.routes;
    final anchors = bubbleAnchors([for (final r in routes) r.points]);
    for (var i = 0; i < routes.length; i++) {
      final r = routes[i];
      final start = (900 + 90 * i) / 1500;
      final p = Interval(
        start.clamp(0.0, 1.0),
        (start + 0.2).clamp(0.0, 1.0),
        curve: Motion.enter,
      ).transform(_reveal.value);
      if (p <= 0) continue;
      final east = anchors[i].east;
      markers.add(
        Marker(
          point: anchors[i].point,
          width: 140,
          height: 48,
          alignment: east ? Alignment.centerRight : Alignment.centerLeft,
          child: Align(
            alignment: east ? Alignment.centerLeft : Alignment.centerRight,
            child: Opacity(
              opacity: p,
              child: Transform.scale(
                scale: 0.82 + 0.18 * p,
                alignment: east ? Alignment.centerLeft : Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: RouteBubble(
                    duration: formatDuration(r.durationMin),
                    lowMinutes: lowSignalMinutes(r, op),
                    selected: r.id == route.id,
                    pointLeft: east,
                    onTap: () => _selectRoute(r.id),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // A small amber marker where the selected route first loses signal.
    // The bubble already says how long; this just shows where.
    final slices = splitByWeight(
      route.points,
      route.segments.map((s) => s.km).toList(),
    );
    final gap = route.segments.indexWhere((s) => _isLow(s.levelFor(op)));
    final cp = const Interval(
      0.85,
      1,
      curve: Motion.enter,
    ).transform(_reveal.value);
    if (gap >= 0 && slices[gap].isNotEmpty && cp > 0) {
      final seg = route.segments[gap];
      final none = seg.levelFor(op) == 'none';
      markers.add(
        Marker(
          point: slices[gap].first,
          width: 48,
          height: 48,
          child: Opacity(
            opacity: cp,
            child: Transform.scale(
              scale: 0.6 + 0.4 * cp,
              child: Semantics(
                label:
                    '${none ? 'No signal' : 'Weak signal'} starts here, '
                    'for about ${seg.min} min',
                excludeSemantics: true,
                child: Tooltip(
                  message: none
                      ? 'No signal for ${seg.min} min'
                      : 'Weak signal for ${seg.min} min',
                  child: Center(
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: pal.moderate,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: softShadow(context),
                      ),
                      child: const Icon(
                        PhosphorIconsBold.wifiSlash,
                        size: 12,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return markers;
  }

  /// Estimated signal at your location for your network, for the Explore
  /// chip. Null until both your network and a location fix are known.
  String? _hereLevel(Session session) {
    if (!ref.watch(networkKnownProvider)) return null;
    final fix = ref.watch(userLocationProvider.select((l) => l.fix));
    if (fix == null) return null;
    return ref.watch(signalProvider)?.levelAt(fix, session.preferredOperator);
  }

  bool _isLow(String level) => level == 'none' || level == 'weak';

  List<Marker> _poiMarkers(
    BuildContext context,
    Session session,
    SignalPalette pal,
  ) {
    final markers = <Marker>[];
    final directions = _mode == MapMode.directions;

    if (_essentials) {
      for (final place in session.catalog.places) {
        if (place.id == session.originId ||
            (directions && place.id == session.destinationId)) {
          continue;
        }
        if (_category != null && place.category != _category) continue;
        if (_category == null &&
            !const {
              'recovery',
              'hospital',
              'police',
              'fuel',
            }.contains(place.category)) {
          continue;
        }
        markers.add(
          _pin(
            place.point,
            categoryAccent(place.category, pal),
            categoryIcon(place.category),
            semanticLabel: place.name,
            onTap: () => _placeSheet(context, place),
            // With a route up, the route is the story: help points shrink
            // to small dots. Signal-recovery points stay full size.
            compact: directions && place.category != 'recovery',
          ),
        );
      }
    }

    if (session.communityLayerOn) {
      for (final report in session.reports) {
        if (session.flaggedIds.contains(report.id)) continue;
        if (report.operator != session.preferredOperator) continue;
        markers.add(
          Marker(
            point: report.point,
            width: 48,
            height: 48,
            child: Semantics(
              button: true,
              label:
                  '${levelWord(report.level)} signal report, '
                  '${operatorLabel(report.operator)}, '
                  '${agoLabel(report.minutesAgo)}',
              onTap: () => _reportSheet(context, report),
              child: ExcludeSemantics(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _reportSheet(context, report),
                  child: Center(
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: pal.level(report.level),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                        boxShadow: softShadow(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    return markers;
  }

  Marker _destinationPin(
    BuildContext context,
    Session session,
    SignalPalette pal,
  ) {
    return Marker(
      point: session.destination.point,
      width: 48,
      height: 56,
      alignment: Alignment.topCenter,
      child:
          Semantics(
            button: true,
            label: 'Destination, ${session.destination.name}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _placeSheet(context, session.destination),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Icon(
                  PhosphorIconsFill.mapPin,
                  size: 40,
                  color: pal.destination,
                ),
              ),
            ),
          ).animate().scale(
            begin: const Offset(0.4, 0.4),
            alignment: Alignment.bottomCenter,
            duration: 280.ms,
            curve: Motion.enter,
          ),
    );
  }

  /// Small glyph pin with a 48dp tap target.
  Marker _pin(
    LatLng point,
    Color color,
    IconData icon, {
    required String semanticLabel,
    VoidCallback? onTap,
    bool compact = false,
  }) {
    final size = compact ? 18.0 : 26.0;
    return Marker(
      point: point,
      width: 48,
      height: 48,
      child: Semantics(
        button: onTap != null,
        label: semanticLabel,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Center(
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.standard),
              curve: Motion.enter,
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white,
                  width: compact ? 1.5 : 2,
                ),
                boxShadow: softShadow(context),
              ),
              child: Icon(icon, size: compact ? 9 : 13, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  // ── Actions ───────────────────────────────────────────────────────────────

  Future<void> _search(
    BuildContext context,
    Session session,
    String mode,
  ) async {
    final picked = await context.push<String>('/search?mode=$mode');
    if (!mounted || picked == null) return;
    final s = ref.read(sessionProvider);
    if (s == null) return;
    // Picking a place (or changing an end of the trip) runs the staged
    // directions reveal for the new trip.
    _enterDirections(s);
  }

  void _start(BuildContext context, Session session) {
    ref
        .read(sessionProvider.notifier)
        .update(
          (s) =>
              s.copyWith(selectedRouteId: session.route.id, navProgress: 0.08),
        );
    context.push('/navigate');
  }

  void _share(BuildContext context) => _toast(
    context,
    'Sharing routes isn\'t available yet',
    PhosphorIconsRegular.shareNetwork,
  );

  /// Saves this origin → destination + route to Trips (once).
  Future<void> _save(BuildContext context) async {
    if (!await requireAccount(
          context,
          ref,
          'Sign in to save trips. They\'re backed up to your account.',
        ) ||
        !context.mounted) {
      return;
    }
    var already = false;
    ref.read(sessionProvider.notifier).update((s) {
      already = s.trips.any(
        (t) =>
            t.kind == 'saved' &&
            t.routeId == s.selectedRouteId &&
            t.originId == s.originId &&
            t.destinationId == s.destinationId,
      );
      if (already) return s;
      return s.copyWith(
        trips: [
          SavedTrip(
            id: 't${DateTime.now().millisecondsSinceEpoch}',
            name: '${s.origin.name} to ${s.destination.name}',
            routeId: s.selectedRouteId,
            originId: s.originId,
            destinationId: s.destinationId,
            offlinePrepared: false,
            kind: 'saved',
          ),
          ...s.trips,
        ],
      );
    });
    _toast(
      context,
      already ? 'Already in Trips' : 'Saved to Trips',
      PhosphorIconsRegular.bookmarkSimple,
    );
  }

  Future<void> _offline(BuildContext context) async {
    final maps = ref.read(offlineMapsProvider);
    final now = ref.read(sessionProvider);
    if (maps != null && now != null) {
      // Download the map along this route first; nothing is marked as ready
      // unless the map really is on the phone.
      final ok = await showOfflineMapSheet(
        context,
        maps: maps,
        id: tripMapId(now.originId, now.destinationId, now.selectedRouteId),
        name: '${now.origin.name} to ${now.destination.name}',
        route: now.route.points,
      );
      if (!ok || !context.mounted) return;
      ref.invalidate(savedTripMapsProvider);
    }
    ref.read(sessionProvider.notifier).update((s) {
      final trips = [
        for (final t in s.trips)
          t.routeId == s.selectedRouteId && t.kind == 'saved'
              ? t.copyWith(offlinePrepared: true)
              : t,
      ];
      return s.copyWith(trips: trips);
    });
    if (!context.mounted) return;
    _toast(
      context,
      maps == null
          ? 'Signal plan saved. Offline maps aren\'t available yet, so the map still needs a connection.'
          : 'Route and map saved for offline',
      PhosphorIconsRegular.downloadSimple,
    );
  }

  void _toast(BuildContext context, String text, IconData icon) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          shape: const StadiumBorder(),
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 110),
          content: Row(
            children: [
              Icon(icon, color: Colors.white, size: 18),
              const SizedBox(width: 10),
              Expanded(child: Text(text)),
            ],
          ),
        ),
      );
  }

  /// Opens Signal Check, optionally with a question already asked. If an
  /// answer's "Show the route" is tapped, we land in directions.
  Future<void> _openAssistant(Session session, [String? question]) async {
    final q = question == null
        ? ''
        : '?q=${Uri.encodeQueryComponent(question)}';
    final result = await context.push<String>('/assistant$q');
    if (!mounted) return;
    if (result == assistantShowRoute) _enterDirections(session);
  }

  // ── Modal sheets: scrim first, then the sheet ────────────────────────────

  Future<void> _layers(BuildContext context) {
    return showStagedSheet<void>(
      context: context,
      title: 'Show on the map',
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) {
          final session = ref.watch(sessionProvider);
          if (session == null) return const SizedBox.shrink();
          void toggle(void Function() change) {
            change();
            setSheet(() {});
            setState(() {});
          }

          final tiles = [
            (
              'Dead zones',
              PhosphorIconsRegular.warning,
              _blackspots,
              () => _blackspots = !_blackspots,
            ),
            (
              'Help points',
              PhosphorIconsRegular.firstAid,
              _essentials,
              () => _essentials = !_essentials,
            ),
            (
              'Signal reports',
              PhosphorIconsRegular.usersThree,
              session.communityLayerOn,
              () => ref
                  .read(sessionProvider.notifier)
                  .update(
                    (s) => s.copyWith(communityLayerOn: !s.communityLayerOn),
                  ),
            ),
          ];
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Google's layers sheet: small rounded thumbnails with the
                // label underneath, a blue ring when the layer is on.
                LayoutBuilder(
                  builder: (context, box) {
                    const perRow = 3;
                    const gap = 12.0;
                    final w = (box.maxWidth - gap * (perRow - 1)) / perRow;
                    return Wrap(
                      spacing: gap,
                      runSpacing: 16,
                      children: [
                        for (final t in tiles)
                          SizedBox(
                            width: w,
                            child: _LayerTile(
                              label: t.$1,
                              icon: t.$2,
                              on: t.$3,
                              onTap: () => toggle(t.$4),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Every network on the selected route, least time without signal first.
  /// Tapping one shows the route for that network.
  void _compareSheet(BuildContext context) {
    final session = ref.read(sessionProvider)!;
    final route = session.route;
    final ops = [...currentRegion().operatorIds]
      ..sort(
        (a, b) =>
            lowSignalMinutes(route, a).compareTo(lowSignalMinutes(route, b)),
      );
    showStagedSheet<void>(
      context: context,
      title: 'Other networks on this trip',
      subtitle: 'Time with weak or no signal on ${route.name}',
      builder: (sheetContext) {
        final pal = sheetContext.palette;
        return Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final op in ops)
                InkWell(
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    ref
                        .read(sessionProvider.notifier)
                        .update((s) => s.copyWith(operatorFilter: op));
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            op == session.preferredOperator
                                ? '${operatorLabel(op)} (yours)'
                                : operatorLabel(op),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: op == session.operatorFilter
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: op == session.operatorFilter
                                  ? pal.beacon
                                  : pal.text,
                            ),
                          ),
                        ),
                        Text(
                          lowSignalMinutes(route, op) == 0
                              ? 'Signal all the way'
                              : '${formatDuration(lowSignalMinutes(route, op))} weak or none',
                          style: TextStyle(fontSize: 14, color: pal.muted),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _placeSheet(BuildContext context, Place place) {
    final pal = context.palette;
    final session = ref.read(sessionProvider)!;
    final km = distance(session.here, place.point) / 1000;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final op = session.preferredOperator;
    final level = ref.read(signalProvider)?.levelAt(place.point, op) ?? 'none';
    showStagedSheet<void>(
      context: context,
      title: place.name,
      subtitle: place.subtitle,
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: categoryTint(place.category, dark),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          categoryIcon(place.category),
          color: categoryAccent(place.category, pal),
        ),
      ),
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 6, 0, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: MetaLine([
                _categoryWord(place.category),
                '${km.toStringAsFixed(km < 10 ? 1 : 0)} km from you',
              ]),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  SignalBars(level: level),
                  const SizedBox(width: 8),
                  Text(
                    level == 'none'
                        ? 'No ${operatorLabel(op)} signal here'
                        : '${operatorLabel(op)}: ${levelWord(level).toLowerCase()} signal here',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: pal.level(level),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      ref.read(sessionProvider.notifier).update((s) {
                        final recent = [
                          place.name,
                          ...s.recents.where((r) => r != place.name),
                        ].take(8).toList();
                        return s.copyWith(
                          destinationId: place.id,
                          recents: recent,
                        );
                      });
                      _enterDirections(ref.read(sessionProvider)!);
                    },
                    icon: const Icon(
                      PhosphorIconsFill.arrowBendUpRight,
                      size: 18,
                    ),
                    label: const Text('Directions'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _categoryWord(String c) => switch (c) {
    'hospital' => 'Hospital',
    'police' => 'Police',
    'fuel' => 'Fuel',
    'hotel' => 'Stay',
    'restaurant' => 'Food',
    'atm' => 'ATM',
    'recovery' => 'Signal recovery point',
    'blackspot' => 'Weak-signal area',
    'destination' => 'Destination',
    _ => 'Place',
  };

  void _reportSheet(BuildContext context, SignalReport report) {
    final pal = context.palette;
    showStagedSheet<void>(
      context: context,
      title: report.level == 'none'
          ? 'No ${operatorLabel(report.operator)} signal'
          : '${levelWord(report.level)} ${operatorLabel(report.operator)} signal',
      subtitle:
          '${nearLabel(ref.read(sessionProvider)!.catalog.places, report.point)} · ${agoLabel(report.minutesAgo)}',
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: pal.levelContainer(report.level),
          shape: BoxShape.circle,
        ),
        child: Center(child: SignalBars(level: report.level)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (report.comment.isNotEmpty)
              Text(
                report.comment,
                style: TextStyle(color: pal.text, height: 1.5),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                const SourceTag(source: 'community'),
                const Spacer(),
                Text(
                  '${(report.agreement * 100).round()}% of drivers agree',
                  style: dataStyle(context, size: 13),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _droppedPin(BuildContext context, Session session, LatLng point) {
    Place? nearest;
    var best = double.infinity;
    for (final place in session.catalog.places) {
      final m = distance(point, place.point);
      if (m < best) {
        best = m;
        nearest = place;
      }
    }
    if (nearest != null) _placeSheet(context, nearest);
  }
}

// ---------------------------------------------------------------------------
// Chrome that reacts to the sheet
// ---------------------------------------------------------------------------

class _TopChrome extends StatelessWidget {
  const _TopChrome({required this.sheet, required this.child});

  final SpringSheetController sheet;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: AnimatedBuilder(
              animation: sheet,
              builder: (context, child) {
                // Starts leaving once the sheet passes ~40% of the way from
                // half to full, gone before the sheet reaches the top.
                final t = ((sheet.expansion - 0.35) / 0.5).clamp(0.0, 1.0);
                return IgnorePointer(
                  ignoring: t > 0.5,
                  child: Opacity(
                    opacity: 1 - t,
                    child: Transform.translate(
                      offset: Offset(0, -36 * t),
                      child: child,
                    ),
                  ),
                );
              },
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _FloatingControls extends StatelessWidget {
  const _FloatingControls({
    required this.sheet,
    required this.directions,
    required this.onLayers,
    required this.onLocate,
  });

  final SpringSheetController sheet;
  final bool directions;
  final VoidCallback onLayers;
  final VoidCallback onLocate;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Stack(
      children: [
        // Layers: top right, under the search chrome.
        Positioned(
          right: 12,
          top: top + (directions ? 120 : 124),
          child: AnimatedBuilder(
            animation: sheet,
            builder: (context, child) => Opacity(
              opacity: (1 - sheet.expansion * 2).clamp(0.0, 1.0),
              child: child,
            ),
            child: RoundIconButton(
              icon: PhosphorIconsRegular.stack,
              tooltip: 'Map layers',
              size: 44,
              onTap: onLayers,
            ),
          ),
        ),
        // Locate sits just above the sheet and rides with it, fading out as
        // it rises past half. No directions button: "Where to?" does that.
        AnimatedBuilder(
          animation: sheet,
          builder: (context, child) {
            final fade = (1 - sheet.expansion * 3).clamp(0.0, 1.0);
            return Positioned(
              right: 12,
              bottom: sheet.height + 12,
              child: IgnorePointer(
                ignoring: fade < 0.3,
                child: Opacity(opacity: fade, child: child),
              ),
            );
          },
          child: RoundIconButton(
            icon: PhosphorIconsRegular.crosshair,
            tooltip: 'My location',
            size: 44,
            onTap: onLocate,
          ),
        ),
      ],
    );
  }
}

class _LayerTile extends StatelessWidget {
  const _LayerTile({
    required this.label,
    required this.icon,
    required this.on,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      toggled: on,
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          children: [
            AnimatedContainer(
              duration: Motion.quick,
              curve: Motion.enter,
              height: 60,
              width: double.infinity,
              // The ring sits just outside the thumbnail, like Google's.
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: on ? pal.beacon : Colors.transparent,
                  width: 2,
                ),
              ),
              child: AnimatedContainer(
                duration: Motion.quick,
                curve: Motion.enter,
                decoration: BoxDecoration(
                  color: on
                      ? (dark
                            ? pal.secondaryContainer
                            : const Color(0xFFDCE7FD))
                      : (dark ? pal.elevated : const Color(0xFFF0F2F5)),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, size: 24, color: on ? pal.beacon : pal.muted),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                color: on ? pal.beacon : pal.text,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "You are here": a blue dot with a white ring, a soft accuracy halo that
/// breathes, and a heading cone showing which way you're facing (Figma
/// "Location points").
class _LocationPuck extends StatelessWidget {
  const _LocationPuck();

  /// Facing direction in radians from north. Fixed until we read the compass.
  static const heading = -0.35;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    Widget halo = Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        color: pal.beacon.withValues(alpha: 0.13),
        shape: BoxShape.circle,
        border: Border.all(color: pal.beacon.withValues(alpha: 0.22)),
      ),
    );
    if (!Motion.reduced(context)) {
      halo = halo
          .animate(onPlay: (c) => c.repeat(reverse: true))
          .scale(
            begin: const Offset(0.82, 0.82),
            end: const Offset(1, 1),
            duration: 1800.ms,
            curve: Curves.easeInOut,
          );
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        halo,
        Transform.rotate(
          angle: heading,
          child: CustomPaint(
            size: const Size(84, 84),
            painter: _HeadingConePainter(pal.beacon),
          ),
        ),
        Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: pal.beacon,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: softShadow(context, strength: 1.2),
          ),
        ),
      ],
    );
  }
}

class _HeadingConePainter extends CustomPainter {
  _HeadingConePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    const spread = 0.42; // half-angle of the cone
    final path = Path()
      ..moveTo(c.dx, c.dy)
      ..arcTo(
        Rect.fromCircle(center: c, radius: r),
        -1.5708 - spread,
        spread * 2,
        false,
      )
      ..close();
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: 0.55),
          color.withValues(alpha: 0.18),
          color.withValues(alpha: 0),
        ],
        stops: const [0.15, 0.6, 1],
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_HeadingConePainter old) => old.color != color;
}
