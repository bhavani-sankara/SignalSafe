import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart' show EventChannel, PlatformException;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HapticFeedback;
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:share_plus/share_plus.dart';

import '../../backend/backend.dart' show backendEnabledProvider;
import '../../backend/places_and_routes.dart';
import '../../backend/help_points.dart';
import '../../core/geo.dart';
import '../../core/location.dart';
import '../../core/local_store.dart';
import '../../core/startup.dart';
import '../../core/models.dart';
import '../../core/region.dart';
import '../../core/session.dart';
import '../../core/sim.dart' show networkKnownProvider;
import '../../maps/app_map.dart';
import '../../maps/cell_towers.dart';
import '../../maps/map_style.dart' show MapLook;
import '../../maps/offline_maps.dart' show offlineMapsProvider;
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/location_sheet.dart';
import '../../widgets/map_motion.dart';
import '../../widgets/pills.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/spring_sheet.dart';
import '../../widgets/staged_sheet.dart';
import '../assistant/assistant_screen.dart' show assistantShowRoute;
import '../auth/require_account.dart';
import 'live_routes.dart' show LiveCatalog, planLiveTrip;
import 'map_sheets.dart';
import 'nearby_towers.dart';
import 'map_widgets.dart';
import 'trip_editor.dart';
import 'travel_modes.dart';
import 'offline_map_sheet.dart';
import 'voice_search.dart';
import 'route_signal.dart';
import '../community/report_votes.dart';
import 'search_screen.dart'
    show
        ensureRouteStart,
        routeFailureText,
        savePlace,
        savedPlaceText,
        searchAreaProvider;

/// Explore = looking around (search pill + chips + "around you" sheet).
/// Directions = a route between two places is on screen.
enum MapMode { explore, directions }

/// Other tabs (Trips) ask the map to open the Drive sheet for whatever
/// origin, destination and route are in the session.
class DirectionsRequest extends Notifier<int> {
  @override
  int build() => 0;

  String? category;
  void open({String? nearby}) {
    category = nearby;
    state++;
  }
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
  final _map = AppMapController();
  static const _streetZoom = 16.5;
  int _cameraAction = 0;
  bool _initialCenter = true;
  late final _savedView = ref.read(localStoreProvider).mapView();
  bool _browsed = false;
  bool _firstControls = true;

  void _rememberView() {
    if (_mode != MapMode.explore || _category != null || _picked != null) {
      return;
    }
    final center = _map.center;
    final zoom = _map.zoom;
    if (center == null || zoom == null || !_map.isReady) return;
    if (!_browsed && ref.read(userLocationProvider).fix == null) return;
    ref.read(localStoreProvider).saveMapView(center, zoom).ignore();
  }
  bool _fitHelp = false;
  ({LatLng center, double zoom, double bearing})? _exploreView;

  void _takeCamera() {
    _overview = null;
    _cameraAction++;
    _initialCenter = false;
    _fitHelp = false;
  }

  void _centerOn(LatLng point) {
    _map.moveTo(point, math.max(_streetZoom, _map.zoom ?? 0.0),
        padding: EdgeInsets.zero, duration: Motion.of(context, Motion.recenter));
  }

  LocalHistoryEntry? _back;
  void _syncBack() {
    if (!mounted) return;
    final needed = _mode == MapMode.directions || _category != null ||
        (_sheet.isAttached && _sheet.detent != SheetDetent.peek);
    if (!needed) {
      final old = _back;
      _back = null;
      old?.remove();
    } else if (_back == null) {
      final route = ModalRoute.of(context);
      if (route == null) return;
      final entry = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (!mounted || _back == null) return;
          _back = null;
          if (_sheet.detent == SheetDetent.full) {
            _sheet.snapTo(SheetDetent.half);
          } else if (_mode == MapMode.directions) {
            final session = ref.read(sessionProvider);
            if (session != null) _exitDirections(session);
          } else if (_category != null) {
            _selectHelp(null);
          } else {
            _sheet.snapTo(SheetDetent.peek);
          }
          _syncBack();
        },
      );
      _back = entry;
      route.addLocalHistoryEntry(entry);
    }
  }
  final _sheet = SpringSheetController();

  /// 0 → 1 over the staged directions reveal: routes draw, then bubbles pop.
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: Motion.reveal,
  );

  late MapMode _mode = widget.initialMode;

  final _bearing = ValueNotifier<double>(0);
  String? _locality;
  String? _selectedName;
  LatLng? _localityFix;

  Future<void> _readArea() async {
    final fix = ref.read(userLocationProvider).fix;
    if (fix == null || _localityFix == fix || !_map.isReady) return;
    final name = await _map.placeNameNear(fix, radius: 105);
    if (mounted && ref.read(userLocationProvider).fix == fix && name != null) {
      _localityFix = fix;
      setState(() => _locality = name);
    }
  }

  String? _category;
  bool _essentials = true;
  bool _blackspots = true;
  bool _showTowers = false;
  CellTowerLookup get _towerLookup => ref.read(towerLookupProvider);
  List<CellTower> _towers = const [];
  String? _towerArea;
  int _towerRun = 0;
  final _towerStatus = ValueNotifier<String?>(null);

  Future<void> _refreshTowers({bool reveal = false}) async {
    final center = _map.center;
    final cameraAction = _cameraAction;
    if (!_showTowers || center == null || (_map.zoom ?? 0) < 10) {
      _towerRun++;
      _towerArea = null;
      if (mounted) {
        setState(() {
          _towers = const [];
          _towerStatus.value = _showTowers ? 'Zoom in to see cell towers' : null;
        });
      }
      return;
    }
    final area = _towerLookup.key(center);
    if (_towerArea == area) return;
    _towerArea = area;
    final run = ++_towerRun;
    setState(() {
      _towerStatus.value = 'Loading cell towers…';
    });
    try {
      final towers = await _towerLookup.nearby(center);
      if (!mounted || run != _towerRun) return;
      setState(() {
        _towers = towers;
        _towerStatus.value = towers.isEmpty ? 'No mapped cell towers nearby' : null;
      });
      // A street-level view can be several kilometres from the closest site.
      // Reveal it once on explicit enable, never while browsing or routing.
      if (reveal && towers.isNotEmpty && _mode == MapMode.explore &&
          _category == null && cameraAction == _cameraAction && !_map.touching) {
        final size = MediaQuery.sizeOf(context);
        final visible = Rect.fromLTRB(24, 146, size.width - 64, size.height - 195);
        final nearest = [...towers]..sort((a, b) =>
            distance(center, a.point).compareTo(distance(center, b.point)));
        final screen = _map.toScreen(nearest.first.point);
        if (screen != null && !visible.contains(screen)) {
          _map.fitPoints(
            [center, for (final site in nearest.take(3)) site.point],
            padding: const EdgeInsets.fromLTRB(42, 148, 76, 198),
            duration: Motion.of(context, Motion.camera),
          );
        }
      }
    } on Object {
      if (!mounted || run != _towerRun) return;
      _towerArea = null;
      setState(() {
        _towers = const [];
        _towerStatus.value = 'Cell tower data unavailable';
      });
    }
  }

  void _toggleTowers() {
    _showTowers = !_showTowers;
    unawaited(_refreshTowers(reveal: _showTowers));
  }


  /// The red pin on a place you tapped on the map, or where you long-pressed.
  /// Shown while its sheet is open.
  LatLng? _picked;

  @override
  void initState() {
    super.initState();
    _sheet.addListener(_followSheet);
    if (_mode == MapMode.directions) _reveal.value = 1;
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncBack());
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
    if (!mounted || !TickerMode.of(context) ||
        ModalRoute.of(context)?.isCurrent != true ||
        Navigator.of(context, rootNavigator: true).canPop() ||
        ref.read(userLocationProvider).granted ||
        ref.read(userLocationProvider).askedBefore) {
      return;
    }
    await showLocationSheet(context);
  }

  /// My location: centre on the phone, asking for location if needed.
  Future<void> _locate(Session session) async {
    _takeCamera();
    final action = _cameraAction;
    if (!ref.read(backendEnabledProvider)) {
      _centerOn(session.here);
      return;
    }
    final known = ref.read(userLocationProvider).fix;
    if (known != null) _centerOn(known);
    final fix = await ensureLocation(context, ref, why: LocationWhy.locate);
    if (!mounted || fix == null || action != _cameraAction || _map.touching) return;
    if (known == null || distance(known, fix) > 10) _centerOn(fix);
  }

  @override
  void dispose() {
    final old = _back;
    _back = null;
    old?.remove();
    _towerStatus.dispose();
    _bearing.dispose();
    _reveal.dispose();
    _sheet.removeListener(_followSheet);
    _sheet.dispose();
    super.dispose();
  }

  // ── Mode changes (the staged reveal) ─────────────────────────────────────

  int _routeZoom = 8;
  LatLng? _inspection;
  JourneyRoute? _inspectedRoute;

  void _inspect(JourneyRoute route,double fraction,{bool show=false}) {
    if (!mounted || route.points.length<2) return;
    final point = fraction<=0 ? route.points.first : fraction>=1 ? route.points.last :
        splitByWeight(route.points,[fraction,1-fraction]).first.last;
    setState(() { _inspection=point; _inspectedRoute=route; });
    if (show) {
      _takeCamera();
      _sheet.snapTo(SheetDetent.half);
      _map.moveTo(point,12,padding:const EdgeInsets.only(top:_directionsTop,bottom:DirectionsBody.halfHeight));
    }
  }

  /// Directions: the sheet swaps to shimmering placeholders, the top pill
  /// becomes the from/to card, the camera glides out to fit the route, the
  /// routes draw themselves, and the time/signal bubbles pop in last.
  void _enterDirections(Session session) {
    _cancelModeChange();
    _inspection=null;
    _takeCamera();
    final center = _map.center;
    if (_mode == MapMode.explore && center != null) {
      _exploreView = (center: center, zoom: _map.zoom ?? _streetZoom, bearing: _map.bearing);
    }
    final reduced = Motion.reduced(context);
    setState(() {
      _mode = MapMode.directions;
      _category = null;
    });
    // The Drive sheet is about your own network.
    if (session.operatorFilter != session.preferredOperator) {
      ref
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(operatorFilter: s.preferredOperator));
    }
    _sheet.snapTo(SheetDetent.half);
    if (reduced) {
      _reveal.value = 1;
    } else {
      _reveal.forward(from: 0);
    }
    _syncBack();
    _fitRoutes(session);
  }

  void _exitDirections(Session session) {
    _cancelModeChange();
    _takeCamera();
    setState(() => _mode = MapMode.explore);
    _reveal.value = 0;
    _sheet.snapTo(SheetDetent.peek);
    _syncBack();
    final saved = _exploreView;
    _exploreView = null;
    _map.moveTo(
      saved?.center ?? session.here,
      saved?.zoom ?? _streetZoom,
      bearing: saved?.bearing ?? 0,
      padding: EdgeInsets.zero,
      duration: Motion.of(context, Motion.recenter),
    );
  }

  RouteOverview? _overview;
  bool _openingSheet = false;
  bool _framePending = false;
  Rect? _lastViewport;

  Future<void> _fitRoutes(Session session) async {
    final action = _cameraAction;
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase != SchedulerPhase.postFrameCallbacks) {
      await binding.endOfFrame;
    }
    if (!mounted || _mode != MapMode.directions || action != _cameraAction ||
        !_map.isReady || _map.touching || !_sheet.isAttached) return;

    _overview = RouteOverview(
      origin: session.origin.point,
      path: session.route.points,
      destination: session.destination.point,
    );
    _lastViewport = null;
    _openingSheet = _sheet.detent == SheetDetent.half;
    // The initial camera glide and the incoming sheet have different curves.
    // Aim straight at the resting height until the user takes over the sheet.
    _positionOverview(_sheet.heightAt(_sheet.detent), Motion.of(context, Motion.camera));
  }

  void _followSheet() {
    if (_overview == null || _framePending) return;
    _framePending = true;
    void update(Duration _) {
      _framePending = false;
      if (!mounted || _overview == null || !_sheet.isAttached ||
          _map.touching || !_map.isReady) return;
      final height = _sheet.height;
      if (_openingSheet && _sheet.detent == SheetDetent.half &&
          _sheet.isSettling && (height - _sheet.heightAt(SheetDetent.half)).abs() > .5) {
        return;
      }
      _openingSheet = false;
      // The spring already supplies the interpolation. Starting a fresh
      // animation at every pointer event would lag behind the user's hand.
      _positionOverview(height, Duration.zero);
    }

    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      update(Duration.zero);
    } else {
      binding.addPostFrameCallback(update);
    }
  }

  void _positionOverview(double height, Duration duration) {
    final size = context.size ?? MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);
    final top = safe.top + 108; // From/to card and its top margin.
    final half = _sheet.heightAt(SheetDetent.half);
    final normalHeight = size.height - top - half;
    // Once the sheet covers most of the map, let the details slide over
    // the route instead of fitting the whole trip into a sliver.
    final minHeight = math.max(180.0, normalHeight * .6);
    final available = size.height - top - math.max(height, _sheet.heightAt(SheetDetent.peek));
    final viewport = normalHeight > 0
        ? Rect.fromLTRB(safe.left, top, size.width - safe.right,
            top + math.max(math.min(normalHeight, minHeight), available))
        : safe.deflateRect(Offset.zero & size);
    if (viewport == _lastViewport) return;
    _lastViewport = viewport;
    unawaited(_overview!.showOn(
      _map,
      size: size,
      viewport: viewport,
      referenceHeight: normalHeight > 0 ? normalHeight : viewport.height,
      duration: duration,
    ));
  }

  /// A route-preference chip changed: apply it and switch to whichever route
  /// now ranks first.
  void _selectRoute(String id) {
    if (id == ref.read(sessionProvider)?.selectedRouteId) return;
    ref
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(selectedRouteId: id));
    _takeCamera();
    final session = ref.read(sessionProvider);
    if (session != null) _fitRoutes(session);
  }

  void _selectHelp(String? category) {
    _takeCamera();
    _fitHelp = category != null;
    setState(() {
      _category = category;
      if (category != null) _essentials = true;
    });
    if (_mode == MapMode.explore) {
      _sheet.snapTo(category == null ? SheetDetent.peek : SheetDetent.half);
      _syncBack();
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    ref.listen(directionsRequestProvider, (_, _) {
      final session = ref.read(sessionProvider);
      if (session == null) return;
      final category = ref.read(directionsRequestProvider.notifier).category;
      if (category != null) {
        if (_mode == MapMode.directions) _exitDirections(session);
        _selectHelp(category);
      } else {
        _enterDirections(session);
      }
    });
    // The first fix of this run: fly there, unless a route is on screen.
    ref.listen(userLocationProvider.select((l) => l.fix), (prev, fix) {
      if (prev != fix) {
        _locality = null;
        _localityFix = null;
      }
      if (_initialCenter && fix != null && _mode == MapMode.explore && !_map.touching) {
        _initialCenter = false;
        _centerOn(fix);
      }
    });
    final location = ref.watch(userLocationProvider);
    final here = location.access == LocationAccess.granted
        ? location.fix
        : null;
    final category = _category;
    final ready = ref.watch(interfaceReadyProvider);
    final source = here == null || !_essentials || (!ready && category == null)
        ? null
        : nearbyHelpProvider((here: here, category: category));
    final help = source == null ? null : ref.watch(source);
    if (source != null && category != null && _mode == MapMode.explore) {
      ref.listen(source, (_, next) {
        final points = next.asData?.value;
        if (_category == category && points != null) _fitNearby(here!, points);
      });
    }
    final results = help?.asData?.value ?? const <NearbyHelp>[];
    return SessionGate(
      builder: (context, session) {
        if (_firstControls) {
          _firstControls = false;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) Startup.mark('controls');
          });
        }
        final directions = _mode == MapMode.directions;
        final liveDirections = directions && ref.watch(placesAndRoutesProvider) != null;
        final tags = directions ? routeTags(session) : const <String, String>{};
        return Scaffold(
          resizeToAvoidBottomInset: false,
          body: Stack(
            children: [
              Positioned.fill(
                child: ready
                    ? _buildMap(context, session, results)
                    : ColoredBox(color: context.palette.ink),
              ),

              // Map buttons ride on top of the sheet and fade as it rises.
              _FloatingControls(
                sheet: _sheet,
                directions: directions,
                bearing: _bearing,
                onNorth: () {
                  final center = _map.center;
                  if (center != null) {
                    _map.moveTo(
                      center,
                      _map.zoom ?? 12,
                      bearing: 0,
                      pitch: _map.pitch,
                      duration: Motion.of(context, Motion.camera),
                    );
                  }
                },
                onDirections: () => _search(context, session, 'destination'),
                onLayers: () => _layers(context),
                onLocate: () => _locate(session),
              ),

              SpringSheet(
                controller: _sheet,
                onDetentChanged: (_) => _syncBack(),
                // Peek: handle + title row (+ the pill footer in Drive).
                peekHeight: directions
                    ? 22 + (liveDirections ? DirectionsHeader.liveHeight : DirectionsHeader.height) + 64
                    : 88,
                minHalfExpansion: liveDirections
                    ? DirectionsBody.summaryHeight(context, session)
                    : 80,
                halfFraction: 0.42,
                // Opens tucked at the bottom: just the area + signal chip,
                // until you drag it, tap a spot, or search.
                initialDetent: widget.initialMode == MapMode.directions
                    ? SheetDetent.half
                    : SheetDetent.peek,
                // Drive stops under the coverage note and Explore right under
                // the Signal Check card, so nothing peeks in half-cut.
                halfHeight: directions
                    ? (liveDirections ? DirectionsBody.halfHeight : 238.0)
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
                            onOptions: liveDirections ? () => _editTrip(session) : null,
                            pending: _pendingMode,
                            tag: tags[session.route.id],
                            modes: liveDirections
                                ? TravelModes(
                                    underlined: true,
                                    selected: _pendingMode ?? session.travelMode,
                                    onChanged: _swapping ? null : (mode) => _changeMode(session, mode),
                                  )
                                : null,
                          )
                        : ExploreHeader(
                            key: const ValueKey('explore'),
                            session: session,
                            locality: _locality,
                            category: category,
                            expansion: _sheet.expansion,
                            lift: _sheet.lift,
                            onCollapse: () => _sheet.snapTo(SheetDetent.half),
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
                          onCancelChange: _pendingMode == null ? null : _cancelModeChange,
                          onCheck: () => _openAssistant(session),
                          onShare: () => _share(context, session),
                          saved: session.isRouteSaved,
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
                          ready:
                              ref
                                  .watch(savedTripMapsProvider)
                                  .asData
                                  ?.value
                                  .contains(
                                    tripMapId(
                                      session.originId,
                                      session.destinationId,
                                      session.selectedRouteId,
                                    ),
                                  ) ??
                              false,
                          metricsPinned: liveDirections,
                          tags: tags,
                          onSelectRoute: _selectRoute,
                          onCompare: () => _compareSheet(context),
                          onInspect: (v)=>_inspect(session.route,v),
                          onShowMap: (v)=>_inspect(session.route,v,show:true),
                          onOffline: () => _offline(context),
                          onContacts: () => context.go('/safety'),
                        )
                      : ExploreBody(
                          key: const ValueKey('explore'),
                          session: session,
                          showHelp: _essentials,
                          category: category,
                          help: results,
                          helpStatus: source == null
                              ? (location.locating
                                    ? 'Finding your location…'
                                    : 'Use your location to find nearby help.')
                              : help?.isLoading == true
                              ? 'Finding nearby help…'
                              : help?.hasError == true
                              ? 'Couldn’t load nearby help.'
                              : 'No matching places within 60 km.',
                          onHelpAction: source == null
                              ? (location.locating
                                    ? null
                                    : () => _locate(session))
                              : help?.isLoading == true
                              ? null
                              : () => ref.invalidate(source),
                          needsLocation: here == null,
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
                    _ChromeSize(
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
                                  changingMode: _pendingMode != null,
                                  onSwap: _swapping || _pendingMode != null
                                      ? null
                                      : () => _swap(session),
                                  onPreference:
                                      liveDirections || session.catalog.routes.length < 2
                                      ? null
                                      : (fastest) {
                                          final op = session.operatorFilter;
                                          int cost(JourneyRoute r) => fastest
                                              ? r.durationMin
                                              : lowSignalMinutes(r, op);
                                          final routes =
                                              [...session.catalog.routes]
                                                ..sort((a, b) {
                                                  final order = cost(a)
                                                      .compareTo(cost(b));
                                                  return order == 0
                                                      ? a.durationMin.compareTo(
                                                          b.durationMin,
                                                        )
                                                      : order;
                                                });
                                          _selectRoute(routes.first.id);
                                        },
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
                                      selectedName: _selectedName,
                                      onSearch: () => _search(
                                        context,
                                        session,
                                        'destination',
                                      ),
                                      onVoice: voiceSearchSupported
                                          ? () => _voiceSearch(context, session)
                                          : null,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  CategoryChips(
                                    onAssistant: () => _openAssistant(session),
                                    selected: _category,
                                    onSelected: _selectHelp,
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

  // Local results can arrive before MapLibre has a camera. Keep the request
  // pending until both are ready, and respect any manual pan.
  void _fitNearby(LatLng here, List<NearbyHelp> points) {
    if (!_fitHelp || !_map.isReady || _map.touching || points.isEmpty) return;
    _fitHelp = false;
    final height = MediaQuery.sizeOf(context).height;
    _map.fitPoints(
      [here, for (final item in points) item.place.point],
      padding: EdgeInsets.fromLTRB(
        44, 148, 82, (ExploreBody.halfHeight + 105).clamp(0.0, height * 0.5),
      ),
      duration: Motion.of(context, Motion.camera),
    );
  }

  Widget _buildMap(
    BuildContext context,
    Session session,
    List<NearbyHelp> results,
  ) {
    final pal = context.palette;
    final directions = _mode == MapMode.directions;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Online, the blue dot means "the phone is here": without a fix
    // there's nothing honest to show.
    final live = ref.watch(backendEnabledProvider);
    final showPuck =
        !live ||
        ref.watch(
          userLocationProvider.select((l) => l.granted && l.fix != null),
        );
    return AnimatedBuilder(
      animation: _reveal,
      builder: (context, _) => AppMap(
        controller: _map,
        initialCenter: !directions && !showPuck
            ? _savedView?.center ?? session.here
            : session.here,
        initialZoom: directions
            ? 8.4
            : showPuck && live
            ? _streetZoom
            : _savedView?.zoom ?? 11.5,
        look: dark ? MapLook.dark : MapLook.light,
        onBearing: (angle) {
          if (mounted) _bearing.value = (angle + 180) % 360 - 180;
        },
        onSettled: () {
          Startup.mark('map-idle');
          final zoom = _map.zoom?.round();
          if (mounted && directions && zoom!=null && zoom!=_routeZoom) {
            setState(()=>_routeZoom=zoom);
          }
          _rememberView();
          unawaited(_readArea());
          if (_showTowers) unawaited(_refreshTowers());
        },
        onReady: () {
          Startup.mark('map-created');
          if (directions) _fitRoutes(session);
          if (!directions && _category != null) _fitNearby(session.here, results);
          if (_showTowers) unawaited(_refreshTowers());
        },
        onUserMove: () {
          _browsed = true;
          _takeCamera();
        },
        // Like Google Maps: tap a place the map draws (a shop, a hospital,
        // a town name) to open it; long-press anywhere to drop a pin.
        onFeatureTap: (f) => _mapPlace(context, f),
        onLongPress: (pt) => _droppedPin(context, pt),
        // Tapping empty map tucks the sheet back down (Drive keeps its
        // header and pill row; Explore keeps the area strip).
        onTap: (_) {
          if (_sheet.detent != SheetDetent.peek) {
            _sheet.snapTo(SheetDetent.peek);
          }
        },
        // Tapping an alternate route on the map makes it the chosen one.
        onLineTap: _selectRoute,
        areas: [
          if (_blackspots)
            for (final spot in session.catalog.blackspots)
              MapArea(
                points: spot.points,
                fill: pal.moderate.withValues(alpha: 0.12),
                outline: pal.moderate.withValues(alpha: 0.45),
              ),
        ],
        lines: directions ? _routeLines(session, pal) : const [],
        markers: [
          ..._poiMarkers(context, session, pal, results),
          if (_showTowers)
            for (final tower in _towers)
              MapMarker(
                key: ValueKey('tower-${tower.id}'),
                point: tower.point,
                size: const Size(32, 32),
                avoidOverlap: true,
                child: Material(
                  color: const Color(0xFF475569),
                  shape: const CircleBorder(),
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: tower.name,
                    icon: const Icon(Icons.cell_tower, color: Colors.white, size: 19),
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: Text(tower.name),
                        content: Text(
                          'Operator: ${tower.operatorName ?? "Unknown"}\n'
                          'Source: OpenStreetMap. Location does not guarantee signal coverage.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Close'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          if (_picked case final picked?) _pickedPin(picked, pal),
          if (directions)
            for (final (i, stop) in session.route.options.stops.indexed)
              MapMarker(point: stop.point, size: const Size.square(32),
                child: Tooltip(message: stop.name, child: CircleAvatar(child: Text('${i + 1}')))),
          if (directions) ..._routeMarkers(context, session, pal),
          if (directions && _inspection!=null && _inspectedRoute==session.route)
            MapMarker(key:const ValueKey('signal-inspector'),point:_inspection!,
              size:const Size.square(22),child:IgnorePointer(child:DecoratedBox(
                decoration:BoxDecoration(shape:BoxShape.circle,color:pal.route,
                  border:Border.all(color:Colors.white,width:3),
                  boxShadow:const [BoxShadow(color:Colors.black38,blurRadius:5)])))) ,
          if (showPuck)
            MapMarker(
              key: const ValueKey('you'),
              point: session.here,
              size: const Size(84, 84),
              child: Semantics(
                label: 'Your location',
                child: _LocationPuck(bearing: _bearing),
              ),
            ),
        ],
      ),
    );
  }

  /// Lines draw with the camera, over [Motion.routeDraw].
  double get _drawT => Interval(
    0,
    Motion.routeDraw.inMilliseconds / Motion.reveal.inMilliseconds,
    curve: Curves.easeInOut,
  ).transform(_reveal.value);

  List<MapLine> _routeLines(Session session, SignalPalette pal) {
    final t = _drawT;
    if (t <= 0) return const [];
    final route = session.route;
    final op = session.operatorFilter;
    final alternates = session.catalog.routes.where((r) => r.id != route.id);

    // Alternates underneath, pale, and tappable.
    final lines = <MapLine>[
      for (final r in alternates) ...[
        MapLine(
          points: trimPolyline(r.points, t),
          color: Colors.white,
          width: 9,
          tapValue: r.id,
        ),
        MapLine(
          points: trimPolyline(r.points, t),
          color: Color.alphaBlend(
            pal.route.withValues(alpha: 0.3),
            pal.surface,
          ),
          width: 5.5,
          tapValue: r.id,
        ),
      ],
    ];

    lines.addAll(signalRouteLines(route,op,pal,progress:t,zoom:_routeZoom.toDouble()));
    return lines;
  }

  List<MapMarker> _routeMarkers(
    BuildContext context,
    Session session,
    SignalPalette pal,
  ) {
    final markers = <MapMarker>[];
    final route = session.route;
    final op = session.operatorFilter;

    if (_drawT >= 1) {
      if (session.origin.category != 'origin') {
        markers.add(MapMarker(
          key: const ValueKey('route-origin'),
          point: session.origin.point,
          size: const Size.square(20),
          child: Semantics(
            label: 'Start, ${session.origin.name}',
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: pal.surface,
                border: Border.all(color: pal.text, width: 4),
                boxShadow: softShadow(context),
              ),
            ),
          ),
        ));
      }
      markers.add(_destinationPin(context, session, pal));
    }

    // Time/signal bubbles pop in last, one after another.
    final routes = session.catalog.routes;
    const anchors = [0.27, 0.72, 0.48];
    for (var i = 0; i < routes.length; i++) {
      final r = routes[i];
      final start =
          (Motion.bubbleDelay + Motion.bubbleStagger * i).inMilliseconds /
          Motion.reveal.inMilliseconds;
      final p = Interval(
        start.clamp(0.0, 1.0),
        (start + 0.2).clamp(0.0, 1.0),
        curve: Motion.enter,
      ).transform(_reveal.value);
      if (p <= 0) continue;
      markers.add(
        MapMarker(
          key: ValueKey('bubble-${r.id}'),
          point: pointAlong(r.points, anchors[i % anchors.length]),
          routeLabel: true,
          size: const Size(106, 38),
          child: Opacity(
            opacity: p,
            child: Transform.scale(
              scale: 0.82 + 0.18 * p,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: RouteBubble(
                  duration: formatDuration(r.durationMin),
                  lowMinutes: lowSignalMinutes(r, op),
                  missingKm: missingStrengthKm(r, op),
                  selected: r.id == route.id,
                  onTap: () => _selectRoute(r.id),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Callout where the selected route first loses signal.
    final slices = splitByWeight(
      route.points,
      route.segments.map((s) => s.km).toList(),
    );
    final gap = route.segments.indexWhere((s) => _isLow(s.levelFor(op)));
    final cp = const Interval(
      0.75,
      1,
      curve: Motion.enter,
    ).transform(_reveal.value);
    if (gap >= 0 && gap < slices.length && slices[gap].isNotEmpty && cp > 0) {
      final seg = route.segments[gap];
      final none = seg.levelFor(op) == 'none';
      final duration = seg.min == 0 ? 'under 1 min' : '${seg.min} min';
      markers.add(
        MapMarker(
          key: const ValueKey('signal-gap'),
          point: slices[gap][slices[gap].length ~/ 2],
          size: const Size(170, 34),
          alignment: Alignment.centerLeft,
          child: Opacity(
            opacity: cp,
            child: Semantics(
              label: '$duration ${none ? 'no-signal' : 'weak-signal'} section',
              excludeSemantics: true,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: pal.warningContainer,
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: softShadow(context),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        PhosphorIconsRegular.wifiSlash,
                        size: 13,
                        color: pal.onWarningContainer,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        none
                            ? 'No signal for $duration'
                            : 'Weak signal for $duration',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: pal.onWarningContainer,
                        ),
                      ),
                    ],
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

  bool _isLow(String level) => level == 'none' || level == 'weak';

  List<MapMarker> _poiMarkers(
    BuildContext context,
    Session session,
    SignalPalette pal,
    List<NearbyHelp> results,
  ) {
    final markers = <MapMarker>[];
    final directions = _mode == MapMode.directions;
    for (final item in results) {
      final place = item.place;
      if (place.point == _picked ||
          (directions && place.id == session.originId) ||
          (directions && place.id == session.destinationId)) {
        continue;
      }
      markers.add(
        _pin(
          place.point,
          categoryAccent(place.category, SignalPalette.light),
          categoryIcon(place.category),
          semanticLabel: place.name,
          id: place.id,
          onTap: () => _placeSheet(context, place),
        ),
      );
    }

    if (session.communityLayerOn) {
      for (final report in session.reports) {
        if (session.flaggedIds.contains(report.id)) continue;
        if (report.operator != session.preferredOperator) continue;
        markers.add(
          MapMarker(
            key: ValueKey('report-${report.id}'),
            point: report.point,
            size: const Size(48, 48),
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

  /// The red pin on what you picked on the map. Drops in from above.
  MapMarker _pickedPin(LatLng point, SignalPalette pal) {
    return MapMarker(
      key: ValueKey('picked-${point.latitude},${point.longitude}'),
      point: point,
      size: const Size(48, 56),
      alignment: Alignment.bottomCenter,
      child: IgnorePointer(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Icon(PhosphorIconsFill.mapPin, size: 42, color: pal.sos)
              .animate()
              .moveY(begin: -18, end: 0, duration: 260.ms, curve: Motion.enter)
              .fadeIn(duration: 120.ms),
        ),
      ),
    );
  }

  MapMarker _destinationPin(
    BuildContext context,
    Session session,
    SignalPalette pal,
  ) {
    return MapMarker(
      key: const ValueKey('destination'),
      point: session.destination.point,
      size: const Size(48, 56),
      alignment: Alignment.bottomCenter,
      child:
          Semantics(
            button: true,
            label: 'Destination, ${session.destination.name}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _placeSheet(context, session.destination),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(PhosphorIconsFill.mapPin, size: 44, color: Colors.white,
                        shadows: const [Shadow(color: Colors.black26,
                            blurRadius: 5, offset: Offset(0, 2))]),
                    Icon(PhosphorIconsFill.mapPin, size: 40, color: pal.destination),
                    const Positioned(top: 12, child: Icon(Icons.circle,
                        size: 12, color: Colors.white)),
                  ],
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
  MapMarker _pin(
    LatLng point,
    Color color,
    IconData icon, {
    required String semanticLabel,
    String? id,
    VoidCallback? onTap,
  }) {
    return MapMarker(
      key: ValueKey(
        'pin-${id ?? semanticLabel}-${point.latitude},${point.longitude}',
      ),
      point: point,
      avoidOverlap: true,
      size: const Size(48, 48),
      child: Semantics(
        button: onTap != null,
        label: semanticLabel,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Center(
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
                boxShadow: softShadow(context),
              ),
              child: Icon(icon, size: 13, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  // ── Actions ───────────────────────────────────────────────────────────────

  bool _voiceSearching = false;

  Future<void> _voiceSearch(BuildContext context, Session session) async {
    if (_voiceSearching) return;
    _voiceSearching = true;
    String? query;
    try {
      query = await recognizePlaceName();
    } on PlatformException catch (error) {
      if (mounted && context.mounted && ModalRoute.of(context)?.isCurrent != false) {
        _toast(
          context,
          voiceSearchErrorMessage(error),
          PhosphorIconsRegular.microphone,
        );
      }
      return;
    } finally {
      _voiceSearching = false;
    }
    if (!mounted || !context.mounted || query == null) return;
    if (ModalRoute.of(context)?.isCurrent == false || _mode != MapMode.explore) {
      return;
    }
    await _search(context, session, 'destination', initialQuery: query);
  }

  Future<void> _search(
    BuildContext context,
    Session session,
    String mode, {
    String? initialQuery,
  }) async {
    _cancelModeChange();
    // Before there's a GPS fix, search ranks results around what's on
    // screen rather than nowhere in particular.
    ref.read(searchAreaProvider.notifier).set(_map.center);
    final location = Uri(
      path: '/search',
      queryParameters: {
        'mode': mode,
        if (initialQuery != null) 'q': initialQuery,
      },
    );
    final picked = await context.push<String>(location.toString());
    if (!mounted || picked == null) return;
    if (picked.startsWith('nearby:')) {
      if (_mode == MapMode.directions) _exitDirections(session);
      _selectHelp(picked.substring(7));
      return;
    }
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
          (s) => s.copyWith(selectedRouteId: session.route.id, navProgress: 0),
        );
    context.push('/navigate');
  }

  RoadMode? _pendingMode;
  int _modeRequest = 0;

  void _cancelModeChange() {
    if (_pendingMode == null) return;
    _modeRequest++;
    setState(() => _pendingMode = null);
  }

  Future<void> _changeMode(Session session, RoadMode? mode) async {
    if (_swapping || (_pendingMode != null && mode == _pendingMode)) return;
    _cancelModeChange();
    if (mode == session.travelMode) return;
    final options = session.route.options;
    if (mode == null) {
      final api = ref.read(placesAndRoutesProvider);
      if (api != null) {
        await showTransit(context, api, session.origin, session.destination,
            hasStops: options.stops.isNotEmpty);
      }
      return;
    }
    if (!options.avoid.every(mode.supportsAvoid)) {
      _modeMessage('Turn off toll and highway avoidance in Route options first.');
      return;
    }
    final request = ++_modeRequest;
    setState(() => _pendingMode = mode);
    bool active() => mounted && request == _modeRequest &&
        _mode == MapMode.directions && ref.read(sessionProvider)?.route.id == session.route.id;
    try {
      await planLiveTrip(ref, destination: session.destination,
          options: options.withMode(mode), stillActive: active);
      if (mounted && request == _modeRequest) {
        final updated = ref.read(sessionProvider);
        if (updated != null && updated.travelMode == mode) _enterDirections(updated);
      }
    } on Object {
      if (mounted && active()) {
        _modeMessage('${mode.label} route unavailable. Keeping your current route.');
      }
    } finally {
      if (mounted && request == _modeRequest) _cancelModeChange();
    }
  }

  // Keep the mode tabs tappable when a route request fails.
  void _modeMessage(String text) {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(12, 0, 12, MediaQuery.paddingOf(context).bottom + 8),
        content: Text(text),
        duration: const Duration(seconds: 3),
      ));
  }

  Future<void> _editTrip(Session session) async {
    _cancelModeChange();
    if (_swapping) return;
    final options = await Navigator.of(context, rootNavigator: true).push<TripOptions>(
      MaterialPageRoute(builder: (_) => TripEditor(
        options: session.route.options, start: session.origin, end: session.destination,
      )),
    );
    if (options == null || !mounted) return;
    setState(() => _swapping = true);
    try {
      await planLiveTrip(ref, destination: session.destination, options: options);
      if (mounted && _mode == MapMode.directions) {
        _enterDirections(ref.read(sessionProvider)!);
      }
    } catch (_) {
      if (mounted) {
        _toast(context, 'Could not apply these options. Your previous route is unchanged.',
            PhosphorIconsRegular.warning);
      }
    } finally {
      if (mounted) setState(() => _swapping = false);
    }
  }

  bool _swapping = false;
  Future<void> _swap(Session session) async {
    if (_swapping) return;
    setState(() => _swapping = true);
    try {
      if (ref.read(placesAndRoutesProvider) == null) {
        ref
            .read(sessionProvider.notifier)
            .update(
              (s) => s.copyWith(
                originId: s.destinationId,
                destinationId: s.originId,
              ),
            );
      } else {
        await planLiveTrip(
          ref,
          origin: session.destination,
          options: session.route.options.withStops(session.route.options.stops.reversed),
          destination: session.origin,
        );
      }
      if (mounted && _mode == MapMode.directions) {
        _enterDirections(ref.read(sessionProvider)!);
      }
    } catch (e) {
      if (mounted) {
        _toast(
          context,
          routeFailureText(e, session.origin.name),
          PhosphorIconsRegular.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _swapping = false);
    }
  }

  Future<void> _share(BuildContext context, Session s) {
    final url = mapsDirections(s.origin, s.destination, s.route.options);
    final title = '${s.origin.name} → ${s.destination.name}';
    return _shareText(context, title, '$title\n$url');
  }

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
      already = s.isRouteSaved;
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
            // Its own copies, so the trip still shows this route after
            // you search somewhere else (or restart the app).
            origin: s.origin,
            destination: s.destination,
            route: s.route.copyWith(points: thinLine(s.route.points)),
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
    if (now == null) return;
    if (maps == null) {
      _toast(
        context,
        'Use the mobile app to download offline maps.',
        PhosphorIconsRegular.deviceMobile,
      );
      return;
    }
    final ok = await showOfflineMapSheet(
      context,
      maps: maps,
      id: tripMapId(now.originId, now.destinationId, now.selectedRouteId),
      name: '${now.origin.name} to ${now.destination.name}',
      route: now.route.points,
    );
    if (!context.mounted) return;
    ref.invalidate(savedTripMapsProvider);
    if (!ok) return;
    final saved = now.trips.any(
      (t) =>
          t.routeId == now.selectedRouteId &&
          t.originId == now.originId &&
          t.destinationId == now.destinationId,
    );
    _toast(
      context,
      saved
          ? 'Map downloaded for this trip'
          : 'Map downloaded. Tap Save to keep the route in Trips.',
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
    if (result != null && result.startsWith('nearby:')) {
      if (_mode == MapMode.directions) _exitDirections(session);
      _selectHelp(result.substring(7));
    } else if (result == assistantShowRoute) {
      _enterDirections(session);
    }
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
            ('Cell towers', Icons.cell_tower, _showTowers, _toggleTowers),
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
              () {
                _essentials = !_essentials;
                if (!_essentials) _category = null;
              },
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
                if (_showTowers) ...[
                  const SizedBox(height: 8),
                  ValueListenableBuilder<String?>(
                    valueListenable: _towerStatus,
                    builder: (_, status, _) => Text(
                      status ?? 'Mapped sites only. Coverage may vary.',
                    ),
                  ),
                ],
                if (_essentials) ...[
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final (id, label) in mapCategories)
                        ChoiceChip(
                          label: Text(label),
                          selected: _category == id,
                          onSelected: (on) {
                            _selectHelp(on ? id : null);
                            setSheet(() {});
                          },
                        ),
                    ],
                  ),
                ],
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
    final ops = [...currentRegion().operatorIds];
    // Keep the region order when incomplete evidence prevents a fair ranking.
    if (ops.every((op) => missingStrengthKm(route, op) == 0)) {
      ops.sort((a,b) => lowSignalMinutes(route,a).compareTo(lowSignalMinutes(route,b)));
    }
    showStagedSheet<void>(
      context: context,
      title: 'Other networks on this trip',
      subtitle: 'Weak signal estimates only cover stretches with strength data.',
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
                        Flexible(
                          flex: 2,
                          child: Text(
                            strengthSummary(lowSignalMinutes(route, op), missingStrengthKm(route, op)),
                            textAlign: TextAlign.end,
                            style: TextStyle(fontSize: 14, color: pal.muted),
                          ),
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

  Future<void> _placeSheet(
    BuildContext context,
    Place place, {
    String? kindWord,
    bool showCoordinates = false,
  }) {
    final pal = context.palette;
    final session = ref.read(sessionProvider)!;
    final you = whereYouAre(
      session,
      online: ref.read(backendEnabledProvider),
      fix: ref.read(userLocationProvider).fix,
    );
    final api = ref.read(placesAndRoutesProvider);
    // The real drive, same ask as Directions makes from here, so tapping
    // Directions next reuses this answer instead of a second call.
    final drive = (api == null || you == null)
        ? null
        : api
              .route(you, place.point, options: TripOptions(mode: session.travelMode))
              .timeout(const Duration(seconds: 20))
              .then((r) => r.isEmpty ? null : r.first)
              .catchError((Object _) => null);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final inCatalog = session.catalog.places.any((p) => p.id == place.id);
    String? busy; // 'directions' or 'start' while routes load
    final height = MediaQuery.sizeOf(context).height;
    final initial = (350 / height).clamp(.42, .78);
    _takeCamera();
    final before = _map.center;
    final zoom = _map.zoom ?? 13;
    setState(() {
      _picked = place.point;
      _selectedName = showCoordinates
          ? '${place.point.latitude.toStringAsFixed(5)}, ${place.point.longitude.toStringAsFixed(5)}'
          : place.name;
    });
    _map.moveTo(
      place.point,
      math.max(zoom, 14),
      padding: EdgeInsets.only(bottom: height * initial, top: 116),
      duration: Motion.of(context, Motion.camera),
    );
    return showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.transparent,
      useSafeArea: true,
      enableDrag: false,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: initial,
        minChildSize: .24,
        maxChildSize: .94,
        snap: true,
        snapSizes: [initial],
        shouldCloseOnMinExtent: false,
        builder: (ctx, scroll) => Material(
          elevation: 12,
          color: pal.surface,
          clipBehavior: Clip.antiAlias,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          child: SafeArea(
            top: false,
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 26),
              children: [
                Center(
                  child: Container(
                    height: 4,
                    width: 34,
                    decoration: BoxDecoration(
                      color: pal.border,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 8, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          place.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w600,
                            color: pal.text,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Save',
                        icon: Icon(
                          session.catalog.savedPlaces.any(
                                (s) => s['id'] == place.id,
                              )
                              ? Icons.bookmark
                              : Icons.bookmark_outline,
                        ),
                        onPressed: () async {
                          final already = await savePlace(
                            sheetContext,
                            ref,
                            place,
                          );
                          if (already != null && sheetContext.mounted && ModalRoute.of(sheetContext)?.isCurrent == true) {
                            Navigator.pop(sheetContext);
                            _toast(
                              context,
                              savedPlaceText(place, already),
                              PhosphorIconsRegular.bookmarkSimple,
                            );
                          }
                        },
                      ),
                      IconButton(
                        tooltip: 'Share',
                        icon: const Icon(PhosphorIconsRegular.shareNetwork),
                        onPressed: () => _sharePlace(sheetContext, place),
                      ),
                      const SheetCloseButton(),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: _DriveLine(
                    category: kindWord ?? _categoryWord(place.category),
                    you: you,
                    place: place.point,
                    drive: drive,
                  ),
                ),
                const SizedBox(height: 14),
                StatefulBuilder(
                  builder: (context, setPills) {
                    Future<void> go(bool start) async {
                      if (busy != null) return;
                      setPills(() => busy = start ? 'start' : 'directions');
                      final ok = await _directionsTo(
                        sheetContext,
                        place,
                        inCatalog: inCatalog,
                      );
                      if (!sheetContext.mounted || ModalRoute.of(sheetContext)?.isCurrent != true) return;
                      if (!ok) {
                        setPills(() => busy = null);
                        return;
                      }
                      Navigator.pop(sheetContext);
                      if (start && context.mounted) {
                        _start(context, ref.read(sessionProvider)!);
                      }
                    }

                    return PillRow(
                      children: [
                        ActionPill(
                          icon: PhosphorIconsFill.arrowBendUpRight,
                          label: busy == 'directions'
                              ? 'Finding routes…'
                              : 'Directions',
                          tone: PillTone.filled,
                          onTap: () => go(false),
                        ),
                        ActionPill(
                          icon: PhosphorIconsRegular.navigationArrow,
                          label: busy == 'start' ? 'Finding routes…' : 'Start',
                          onTap: () => go(true),
                        ),
                      ],
                    );
                  },
                ),
                const SheetSectionTitle('About'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: dark ? pal.elevated : const Color(0xffF2F5FA),
                      borderRadius: BorderRadius.circular(17),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Column(
                        children: [
                          if (place.subtitle.isNotEmpty) ...[
                            Row(
                              children: [
                                Icon(
                                  categoryIcon(place.category),
                                  color: pal.beacon,
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 14,
                                    ),
                                    child: Text(
                                      place.subtitle,
                                      style: TextStyle(color: pal.text),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Divider(height: 1, color: pal.border),
                          ],
                          _CoordinatesRow(point: place.point),
                          if (place.id.startsWith('osm:') &&
                              helpKinds.contains(place.category))
                            Padding(
                              padding: const EdgeInsets.only(bottom: 14),
                              child: Text(
                                '© OpenStreetMap contributors. Services and opening hours may have changed.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: pal.muted,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      if (!mounted || !context.mounted) return;
      if (_mode == MapMode.directions && _picked == place.point) {
        _fitRoutes(ref.read(sessionProvider)!);
      } else if (_picked == place.point && before != null) {
        _map.moveTo(
          before,
          zoom,
          padding: EdgeInsets.zero,
          duration: Motion.of(context, Motion.camera),
        );
      }
      setState(() {
        _selectedName = null;
        _picked = null;
      });
    });
  }

  /// Opens the phone's share sheet with the place's name and a map link
  /// anyone can open, whatever maps app they use.
  Future<void> _sharePlace(BuildContext context, Place place) async {
    final p = place.point;
    final at =
        '${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}';
    final text = [
      place.name,
      if (place.subtitle.isNotEmpty) place.subtitle,
      'https://www.google.com/maps/search/?api=1&query=$at',
    ].join('\n');
    await _shareText(context, place.name, text);
  }

  Future<void> _shareText(
    BuildContext context,
    String subject,
    String text,
  ) async {
    final box = context.findRenderObject() as RenderBox?;
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: subject,
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } on Object {
      // No share sheet (some desktop browsers): copy it instead.
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Link copied')));
      }
    }
  }

  String _categoryWord(String c) => switch (c) {
    'hospital' => 'Hospital',
    'police' => 'Police',
    'fuel' => 'Fuel',
    'mechanic' => 'Mechanic',
    'pharmacy' => 'Pharmacy',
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
            const SourceTag(source: 'community'),
            ReportVotes(report: report),
          ],
        ),
      ),
    );
  }

  /// A place the map draws was tapped: pin it and open its sheet.
  Future<void> _mapPlace(BuildContext context, MapFeature f) async {
    HapticFeedback.selectionClick();
    setState(() => _picked = f.point);
    // "Near Gachibowli" under a shop's name; a town needs no "near".
    final near = f.isPlaceName ? null : await _map.placeNameNear(f.point);
    if (!context.mounted || _picked != f.point) return;
    final place = Place(
      id: _mapPlaceId(f.point),
      name: f.name,
      category: _featureCategory(f.kind),
      point: f.point,
      subtitle: near == null || near == f.name ? '' : 'Near $near',
    );
    await _placeSheet(context, place, kindWord: _featureWord(f));
    if (mounted && _picked == f.point) setState(() => _picked = null);
  }

  /// Long-press: drop a pin there, like Google Maps, and show what we know
  /// about that spot (signal, distance, coordinates) with Directions.
  Future<void> _droppedPin(BuildContext context, LatLng point) async {
    HapticFeedback.mediumImpact();
    setState(() => _picked = point);
    final near = await _map.placeNameNear(point);
    if (!context.mounted || _picked != point) return;
    final place = Place(
      id: _mapPlaceId(point),
      name: 'Dropped pin',
      category: 'destination',
      point: point,
      subtitle: near == null ? '' : 'Near $near',
    );
    await _placeSheet(
      context,
      place,
      // The title already says "Dropped pin".
      kindWord: '',
      showCoordinates: true,
    );
    if (mounted && _picked == point) setState(() => _picked = null);
  }

  /// One id per spot, so picking the same place twice doesn't add it twice.
  String _mapPlaceId(LatLng p) =>
      'map_${p.latitude.toStringAsFixed(5)}_${p.longitude.toStringAsFixed(5)}';

  /// The app's own category for a map icon, so the sheet shows our icon.
  String _featureCategory(String kind) => switch (kind) {
    'hospital' => 'hospital',
    'pharmacy' => 'pharmacy',
    'car_repair' || 'motorcycle_repair' => 'mechanic',
    'police' => 'police',
    'fuel' => 'fuel',
    'lodging' => 'hotel',
    'restaurant' || 'fast_food' || 'cafe' || 'food_court' => 'restaurant',
    'bank' || 'atm' => 'atm',
    _ => 'place',
  };

  /// "Pharmacy", "Bus stop", "Town": what the tapped thing is, in words.
  String _featureWord(MapFeature f) {
    const words = {
      'fast_food': 'Fast food',
      'cafe': 'Café',
      'ice_cream': 'Ice cream',
      'doctors': 'Doctor',
      'fire_station': 'Fire station',
      'fuel': 'Fuel',
      'bus': 'Bus stop',
      'railway': 'Station',
      'ferry_terminal': 'Ferry terminal',
      'harbor': 'Harbour',
      'aerodrome': 'Airport',
      'airport': 'Airport',
      'campsite': 'Campsite',
      'college': 'College',
      'art_gallery': 'Art gallery',
      'post': 'Post office',
      'drinking_water': 'Drinking water',
      'shop': 'Shop',
      'grocery': 'Grocery',
      'clothing_store': 'Clothes shop',
      'books': 'Bookshop',
      'hairdresser': 'Salon',
      'lodging': 'Stay',
      'place_of_worship': 'Place of worship',
      'isolated_dwelling': 'Settlement',
    };
    final known = words[f.kind];
    if (known != null) return known;
    if (f.kind.isEmpty) return f.isPlaceName ? 'Area' : 'Place';
    final w = f.kind.replaceAll('_', ' ');
    return w[0].toUpperCase() + w.substring(1);
  }

  /// Directions to a place picked on the map. Online, real routes are fetched
  /// first, exactly like picking it in search. False (with a note on screen)
  /// when that didn't work, so the sheet stays open.
  Future<bool> _directionsTo(
    BuildContext context,
    Place place, {
    bool inCatalog = false,
  }) async {
    // A saved POI can be in the catalog while its route belongs to another trip.
    final sheet = ModalRoute.of(context);
    bool active() => mounted && context.mounted && sheet?.isCurrent == true;
    final online = ref.read(placesAndRoutesProvider) != null;
    if (online && !await ensureRouteStart(context, ref)) return false;
    if (!active()) return false;
    if (online) {
      try {
        await planLiveTrip(ref, destination: place, stillActive: active);
      } on Object catch (e) {
        if (active()) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(routeFailureText(e, place.name))),
          );
        }
        return false;
      }
    }
    if (!active()) return false;
    ref.read(sessionProvider.notifier).update((s) {
      final recent = [
        place.name,
        ...s.recents.where((r) => r != place.name),
      ].take(8).toList();
      return s.copyWith(
        catalog: inCatalog ? s.catalog : s.catalog.withLive(place: place),
        destinationId: place.id,
        recents: recent,
      );
    });
    setState(() => _picked = null);
    _enterDirections(ref.read(sessionProvider)!);
    return true;
  }
}

/// "17.44021, 78.34893" with a copy button, for a dropped pin.
class _CoordinatesRow extends StatelessWidget {
  const _CoordinatesRow({required this.point});

  final LatLng point;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final text =
        '${point.latitude.toStringAsFixed(5)}, '
        '${point.longitude.toStringAsFixed(5)}';
    return Row(
      children: [
        Icon(PhosphorIconsRegular.crosshair, size: 16, color: pal.muted),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: dataStyle(context, size: 13))),
        const SizedBox(width: 4),
        IconButton(
          tooltip: 'Copy coordinates',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: () {
            Clipboard.setData(ClipboardData(text: text));
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('Coordinates copied')));
          },
          icon: Icon(PhosphorIconsRegular.copy, color: pal.muted),
        ),
      ],
    );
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

const _directionsTop = 116.0;

class _FloatingControls extends StatelessWidget {
  const _FloatingControls({
    required this.sheet,
    required this.directions,
    required this.bearing,
    required this.onNorth,
    required this.onDirections,
    required this.onLayers,
    required this.onLocate,
  });

  final SpringSheetController sheet;
  final bool directions;
  final ValueNotifier<double> bearing;
  final VoidCallback onNorth;
  final VoidCallback onDirections;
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
          top: top + (directions ? _directionsTop : 124),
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
        Positioned(
          top: top + (directions ? _directionsTop + 50 : 174),
          right: 12,
          child: ListenableBuilder(
            listenable: Listenable.merge([bearing, sheet]),
            builder: (context, _) {
              final visible = bearing.value.abs() > 1 && sheet.expansion < .35;
              return IgnorePointer(
                ignoring: !visible,
                child: AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: Motion.of(context, Motion.quick),
                  child: Material(
                    color: context.palette.surface,
                    elevation: 2,
                    shape: const CircleBorder(),
                    child: IconButton(
                      tooltip: 'Reset north',
                      onPressed: onNorth,
                      icon: Transform.rotate(
                        angle: -bearing.value * math.pi / 180,
                        child: const CustomPaint(
                          size: Size(25, 25),
                          painter: _NorthNeedle(),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RoundIconButton(
                icon: PhosphorIconsRegular.crosshair,
                tooltip: 'My location',
                size: 44,
                onTap: onLocate,
              ),
              if (!directions) ...[
                const SizedBox(height: 12),
                Material(
                  elevation: 3,
                  color: context.palette.beacon,
                  borderRadius: BorderRadius.circular(16),
                  child: IconButton(
                    tooltip: 'Directions',
                    onPressed: onDirections,
                    icon: Icon(
                      Icons.directions_rounded,
                      size: 26,
                      color: Theme.of(context).colorScheme.onPrimary,
                    ),
                  ),
                ),
              ],
            ],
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
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: CustomPaint(
                    painter: _TileMap(dark, label == 'Dead zones'),
                    child: Align(
                      alignment: const Alignment(.24, -.1),
                      child: Container(
                        width: 27,
                        height: 27,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: pal.surface, width: 2),
                          color: label == 'Dead zones'
                              ? const Color(0xffBD5D02)
                              : label == 'Help points'
                              ? const Color(0xffC83242)
                              : pal.beacon,
                        ),
                        child: Icon(icon, size: 15, color: Colors.white),
                      ),
                    ),
                  ),
                ),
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
  const _LocationPuck({required this.bearing});
  final ValueNotifier<double> bearing;
  static final _heading =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? const EventChannel('signalsafe/heading')
            .receiveBroadcastStream()
            .cast<double>()
      : const Stream<double>.empty();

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
        StreamBuilder<double>(
          stream: _heading,
          builder: (context, snapshot) {
            if (!snapshot.hasData) return const SizedBox.shrink();
            return ValueListenableBuilder<double>(
              valueListenable: bearing,
              builder: (context, angle, _) => Transform.rotate(
                angle: (snapshot.data! - angle) * math.pi / 180,
                child: CustomPaint(
                  size: const Size(84, 84),
                  painter: _HeadingConePainter(pal.beacon),
                ),
              ),
            );
          },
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

/// "Hospital · 12 km by road · 25 min drive" under a place's name. Shows the
/// straight-line distance while the road route loads (or if it can't be
/// had), and nothing at all about distance before we know where you are.
class _DriveLine extends StatelessWidget {
  const _DriveLine({
    required this.category,
    required this.you,
    required this.place,
    required this.drive,
  });

  final String category;
  final LatLng? you;
  final LatLng place;
  final Future<PlannedRoute?>? drive;

  static String _km(double km) => '${km.toStringAsFixed(km < 10 ? 1 : 0)} km';

  @override
  Widget build(BuildContext context) {
    final from = you;
    if (from == null) return MetaLine([if (category.isNotEmpty) category]);
    final straight = distance(from, place) / 1000;
    return FutureBuilder<PlannedRoute?>(
      future: drive,
      builder: (context, snap) {
        final r = snap.data;
        return MetaLine([
          if (category.isNotEmpty) category,
          if (r != null) ...[
            '${_km(r.distanceKm)} by road',
            '${formatDuration(r.durationMin)} by ${r.options.mode.label.toLowerCase()}',
          ] else
            '${_km(straight)} straight line',
        ]);
      },
    );
  }
}

class _NorthNeedle extends CustomPainter {
  const _NorthNeedle();
  @override
  void paint(Canvas c, Size size) {
    c.translate(size.width / 2, size.height / 2);
    final tip = Path()
      ..moveTo(0, -12)
      ..lineTo(5, 0)
      ..lineTo(-5, 0)
      ..close();
    c.drawPath(tip, Paint()..color = const Color(0xffDC372E));
    c.rotate(math.pi);
    c.drawPath(tip, Paint()..color = const Color(0xff8D99A9));
  }

  @override
  bool shouldRepaint(_NorthNeedle old) => false;
}

/// A tiny road illustration for the toggle, independent of downloaded tiles.
class _TileMap extends CustomPainter {
  const _TileMap(this.dark, this.gap);
  final bool dark, gap;
  @override
  void paint(Canvas canvas, Size size) {
    final road = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.scale(size.width / 100, size.height / 54);
    canvas.drawColor(
      dark ? const Color(0xff344256) : const Color(0xffE1E9F1),
      BlendMode.src,
    );
    canvas.drawOval(
      const Rect.fromLTWH(54, 30, 60, 40),
      Paint()..color = dark ? const Color(0xff264F45) : const Color(0xffB4E3CA),
    );
    canvas.drawPath(
      Path()
        ..moveTo(-5, 34)
        ..cubicTo(19, 41, 24, 9, 42, -6),
      road
        ..color = dark ? const Color(0xff21658B) : const Color(0xff8FD4F9)
        ..strokeWidth = 12,
    );
    road
      ..color = dark ? const Color(0xff657488) : Colors.white
      ..strokeWidth = 3;
    for (var x = -5.0; x < 116; x += 21) {
      canvas.drawLine(Offset(x, 0), Offset(x + 21, 54), road);
    }
    canvas.drawLine(const Offset(0, 12), const Offset(100, 5), road);
    final route = Path()
      ..moveTo(-4, 47)
      ..lineTo(34, 33)
      ..lineTo(50, 34)
      ..lineTo(84, 17)
      ..lineTo(108, 18);
    canvas.drawPath(route, road..strokeWidth = 8);
    canvas.drawPath(
      route,
      road
        ..strokeWidth = 4
        ..color = const Color(0xff4775DB),
    );
    if (gap) {
      for (var x = 7.0; x < 34; x += 9) {
        canvas.drawLine(
          Offset(x, 47 - x * .36),
          Offset(x + 4, 45 - x * .36),
          road..color = const Color(0xffF69C23),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_TileMap old) => old.dark != dark || old.gap != gap;
}

class _ChromeSize extends StatelessWidget {
  const _ChromeSize({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Motion.reduced(context)
      ? child
      : AnimatedSize(
          duration: Motion.standard,
          curve: Motion.enter,
          alignment: Alignment.topCenter,
          child: child,
        );
}
