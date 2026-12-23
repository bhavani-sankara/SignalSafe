import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../signal/coverage_risk.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:phosphor_icons/phosphor_icons.dart';

import 'package:geolocator/geolocator.dart';

import '../../backend/backend.dart' show backendEnabledProvider;
import '../../backend/backend_config.dart';
import '../../backend/places_and_routes.dart';
import 'route_progress.dart';
import 'drive_camera.dart';
import 'reroute_gate.dart';
import '../../signal/signal_provider.dart';
import '../../signal/history.dart';
import '../../signal/published_predictions.dart';
import '../map/live_routes.dart' show LiveCatalog, journeysFromPlanned;
import '../profile/community_coverage.dart';
import '../../core/geo.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/region.dart' show emergencyRegion;
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../maps/app_map.dart';
import '../../maps/map_style.dart' show MapLook;
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
import '../map/route_details.dart' show routeSteps;
import '../map/route_signal.dart';

/// Heading-up driving with a route overview and an optional north-up mode.
class NavigationScreen extends ConsumerStatefulWidget {
  const NavigationScreen({super.key});

  @override
  ConsumerState<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends ConsumerState<NavigationScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  StreamSubscription<Position>? _positions;
  Timer? _expiry;
  final _arrival = ArrivalGate();
  final _contribution = NavigationContribution();
  int _visited = 0;
  bool _arrived = false;
  bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> _requestNotification() async {
    try {
      await const MethodChannel('signalsafe/drive').invokeMethod<void>('requestNotification');
    } on PlatformException {
      // Guidance can continue when notification permission isn't available.
    } on MissingPluginException {
      // Older hosts do not have the notification channel.
    }
  }
  late final bool _live;
  LatLng? _fix;
  int? _speed;
  RouteProgress? _match;
  String? _status;
  final _rerouteGate = RerouteGate();
  String? _rerouteFailure;
  bool _offRoute = false;
  String? _rerouteRouteId;
  double? _fixAccuracy;

  @override
  void initState() {
    super.initState();
    _live = ref.read(backendEnabledProvider);
    if (_live) {
      WidgetsBinding.instance.addObserver(this);
      _listen();
      if (_android) _contribution.start();
      if (_android) unawaited(_requestNotification());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_live || _arrived) return;
    if (_android && _positions != null) return;
    if (state == AppLifecycleState.resumed) {
      _listen();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _positions?.cancel();
      _positions = null;
      _expiry?.cancel();
      _unavailable('Waiting for GPS');
    }
  }

  void _unavailable(String reason) {
    if (!mounted || _arrived) return;
    _arrival.reset();
    _rerouteGate.reset();
    _rerouteFailure = null;
    _offRoute = false;
    _fixAccuracy = null;
    _heading.loseFix();
    _target = null;
    if (_following && _map.isReady) _map.stop();
    _spoken = null;
    unawaited(_stopGuidance());
    setState(() {
      _match = null;
      _fix = null;
      _speed = null;
      _status = reason;
    });
  }

  void _listen() {
    if (_positions != null) return;
    _status = 'Waiting for GPS';
    try {
      _positions =
          Geolocator.getPositionStream(
            locationSettings: _android
                ? AndroidSettings(
                    accuracy: LocationAccuracy.bestForNavigation,
                    intervalDuration: const Duration(seconds: 1),
                    foregroundNotificationConfig: const ForegroundNotificationConfig(
                      notificationTitle: 'SignalSafe navigation',
                      notificationText: 'SignalSafe is using your location. Tap to return to navigation.',
                      notificationChannelName: 'Navigation',
                      enableWakeLock: true,
                      setOngoing: true,
                    ),
                  )
                : const LocationSettings(accuracy: LocationAccuracy.bestForNavigation),
          ).listen(
            _position,
            onError: (Object _) => _unavailable('Location unavailable'),
          );
    } catch (_) {
      _status = 'Location unavailable';
    }
  }

  void _position(Position p) {
    if (!mounted || _positions == null) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final now = DateTime.now();
    final age = now.difference(p.timestamp);
    if (!p.accuracy.isFinite ||
        p.accuracy < 0 ||
        p.accuracy > 50 ||
        age > const Duration(seconds: 20) ||
        age < const Duration(seconds: -5)) {
      _unavailable('Waiting for accurate GPS');
      return;
    }
    final point = LatLng(p.latitude, p.longitude);
    final match = RouteProgress.locate(session.route.points, point);
    _expiry?.cancel();
    _expiry = Timer(
      const Duration(seconds: 20),
      () => _unavailable('Waiting for GPS'),
    );
    final off = match == null || match.offsetMeters > 65;
    if (_rerouteRouteId != session.route.id) {
      _rerouteGate.reset();
      _rerouteFailure = null;
      _rerouteRouteId = session.route.id;
    }
    final stops = session.route.options.stops;
    if (_visited < stops.length && p.accuracy <= 30 &&
        distance(point, stops[_visited].point) <= 50) {
      _visited++;
      _rerouteGate.reset();
    }
    if (_arrival.reached(
      time: p.timestamp,
      remainingMeters: (1 - (match?.fraction ?? 0)) * session.route.distanceKm * 1000,
      endMeters: session.route.points.isEmpty ? double.infinity : distance(point, session.route.points.last),
      accuracy: p.accuracy,
      onRoute: !off && _visited == stops.length,
    )) {
      _arrived = true;
      _contribution.finish();
      _expiry?.cancel();
      _positions?.cancel();
      _positions = null;
      _rerouteGate.reset();
      _spoken = null;
      unawaited(_stopGuidance());
      ref.read(sessionProvider.notifier).update((s) => s.copyWith(navActive: false, navProgress: 1));
      setState(() {
        _fix = point;
        _lastFix = point;
        _lastProgress = 1;
        _match = null;
        _speed = null;
        _offRoute = false;
        _status = 'Arrived at ${session.destination.name}';
      });
      return;
    }
    if (!off) {
      _rerouteGate.reset();
      _rerouteFailure = null;
    } else if (!_offRoute) {
      _spoken = null;
      unawaited(_stopGuidance());
    }
    _offRoute = off;
    _fixAccuracy = p.accuracy;
    // Include GPS uncertainty before committing to a new route.
    final confident =
        off && (match == null || match.offsetMeters > 65 + p.accuracy);
    final token = confident ? _rerouteGate.offRoute(p.timestamp, now) : null;
    if (off && !confident) _rerouteGate.reset();
    setState(() {
      _fix = point;
      _speed = p.speed.isFinite && p.speed >= 0
          ? (p.speed * 3.6).round()
          : null;
      _match = match;
      _lastFix = point;
      if (!off) _lastProgress = match.fraction;
      _heading.update(
        point: point,
        speed: p.hasSpeed || p.speed > 0 ? p.speed : -1,
        course: p.heading,
        uncertainty: p.headingAccuracy,
        accuracy: p.accuracy,
        road: off
            ? null
            : roadBearing(session.route.points, match.pointFraction),
      );
      _status = off
          ? (token != null || _rerouteGate.busy
                ? 'Recalculating route…'
                : _rerouteFailure ?? 'Off route · checking GPS')
          : session.route.maneuvers.isEmpty
          ? 'No turn instructions'
          : null;
    });
    if (token != null) {
      unawaited(_reroute(session, point, token));
    } else if (_status == null && session.voiceOn) {
      unawaited(_maybeSpeak());
    }
  }

  Future<void> _stopGuidance() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }

  bool _canApplyReroute(Session original, int token) {
    if (!mounted ||
        !_rerouteGate.accepts(token) ||
        !_offRoute ||
        _fix == null ||
        _positions == null) {
      return false;
    }
    final current = ref.read(sessionProvider);
    return current != null &&
        current.route.id == original.route.id &&
        current.destinationId == original.destinationId &&
        current.destination.point == original.destination.point &&
        current.travelMode == original.travelMode;
  }

  Future<void> _reroute(Session original, LatLng from, int token) async {
    try {
      final api = ref.read(placesAndRoutesProvider);
      if (api == null) throw StateError('Routing unavailable');
      final planned = await api
          .route(
            from,
            original.destination.point,
            alternatives: false,
            fresh: true,
            options: original.route.options.withStops(original.route.options.stops.skip(_visited)),
          )
          .timeout(const Duration(seconds: 20));
      if (!_canApplyReroute(original, token)) return;
      final usable = planned
          .where(
            (r) =>
                r.points.length >= 2 &&
                r.distanceKm.isFinite &&
                r.distanceKm >= 0 &&
                r.durationMin >= 0 &&
                r.steps.any((step) => step.text.trim().isNotEmpty),
          )
          .toList();
      if (usable.isEmpty) throw StateError('No usable route');
      final provider = ref.read(signalProvider);
      if (provider is HistoricalSignal) {
        await provider.prepare(usable.map((r)=>r.points));
        if (!_canApplyReroute(original, token)) return;
      }
      final routes = journeysFromPlanned(
        usable,
        signal: ref.read(signalProvider),
      );
      final route = routes.first;
      final latest = _fix!;
      final progress = RouteProgress.locate(route.points, latest);
      if (progress == null ||
          progress.offsetMeters > 65 + (_fixAccuracy ?? 0)) {
        throw StateError('Replacement route no longer matches GPS');
      }
      final originId =
          original.catalog.places
              .where((place) => place.category == 'origin')
              .firstOrNull
              ?.id ??
          'gachibowli';
      ref.read(sessionProvider.notifier).update((s) {
        final origin = Place(
          id: originId,
          name: 'Your location',
          category: 'origin',
          point: from,
          subtitle: '',
        );
        return s.copyWith(
          catalog: s.catalog
              .atGps(latest)
              .withLive(place: origin, routes: routes),
          originId: originId,
          selectedRouteId: route.id,
          navProgress: progress.fraction,
          navActive: true,
          deviated: false,
        );
      });
      _rerouteGate.reset();
      _visited = 0;
      _arrival.reset();
      _rerouteRouteId = route.id;
      _rerouteFailure = null;
      _spoken = null;
      setState(() {
        _match = progress;
        _lastProgress = progress.fraction;
        _target = null;
        _heading.degrees =
            roadBearing(route.points, progress.pointFraction) ??
            _heading.degrees;
        _offRoute = false;
        _status = null;
      });
      unawaited(_maybeSpeak());
    } on Object catch (error) {
      if (!_canApplyReroute(original, token)) return;
      final failure = callFailure(error);
      final message = error is StateError
          ? 'Off route · no usable new route'
          : failure == CallFailure.offline
          ? 'Off route · no connection, will retry'
          : 'Off route · reroute failed, will retry';
      _rerouteFailure = message;
      setState(() => _status = message);
    } finally {
      _rerouteGate.finish();
      if (mounted && _offRoute && _status == 'Recalculating route…') {
        setState(() => _status = _rerouteFailure ?? 'Off route · checking GPS');
      }
    }
  }

  Session _view(Session s) =>
      !_live ? s : s.copyWith(navProgress: _match?.fraction ?? _lastProgress);
  int _turnIndex(Session s) => s.route.maneuvers.isEmpty
      ? segmentIndex(s.route, s.navProgress)
      : upcomingTurn(s.route, s.navProgress).index;

  Timer? _timer;
  final _tts = FlutterTts();
  final _map = AppMapController();

  String? _spoken;
  final _coverageCues = CoverageCueGate();
  bool _coverageSpeaking = false;
  bool _playing = false;
  bool _expanded = false;
  bool _following = true;

  /// The driving view's 3D tilt, in degrees (MapLibre allows up to 60).
  static const _drivePitch = 52.0;

  // The hand-written turn list for the bundled NH 765 route. Every other
  // route gets its lines from its own road stretches (see [_turnsFor]).
  static const _nh765Turns = [
    'Head south on the Outer Ring Road',
    'Continue toward Kalwakurthy',
    'Stay on NH 765 through Achampet',
    'Mannanur check post ahead',
    'Forest stretch. Signal will drop',
    'Hairpins toward Dornala',
    'Arrive in Srisailam',
  ];

  static const _nh765Icons = [
    PhosphorIconsBold.arrowUp,
    PhosphorIconsBold.arrowUpRight,
    PhosphorIconsBold.arrowUp,
    PhosphorIconsBold.arrowUpLeft,
    PhosphorIconsBold.arrowUp,
    PhosphorIconsBold.arrowBendUpRight,
    PhosphorIconsBold.flagCheckered,
  ];

  @override
  void dispose() {
    _contribution.finish();
    WidgetsBinding.instance.removeObserver(this);
    _rerouteGate.reset();
    _positions?.cancel();
    _positions = null;
    _expiry?.cancel();
    _timer?.cancel();
    _bearing.dispose();
    if (_spoken != null || _coverageSpeaking || _live) _tts.stop();
    super.dispose();
  }

  // ── Simulation ────────────────────────────────────────────────────────────

  void _play(bool on) {
    _timer?.cancel();
    _playing = on;
    if (!on) return;
    _timer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      final session = ref.read(sessionProvider);
      if (session == null) return;
      final next = (session.navProgress + 0.02).clamp(0.0, 1.0);
      ref
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(navProgress: next, navActive: true));
      if (next >= 1) _play(false);
      _maybeSpeak();
    });
  }

  /// (instruction, icon) for each stretch of the route being driven.
  List<(String, IconData)> _turnsFor(Session s) {
    if (s.route.id == 'nh765') {
      return [
        for (var i = 0; i < _nh765Turns.length; i++)
          (_nh765Turns[i], _nh765Icons[i]),
      ];
    }
    return [
      for (final step in routeSteps(
        s.route,
        s.operatorFilter,
        s.destination.name,
      ))
        (step.text, step.icon),
    ];
  }

  Future<void> _maybeSpeak() async {
    final state = ref.read(sessionProvider);
    if (state == null || !state.voiceOn || _status != null) return;
    final session = _view(state);
    final turns = _turnsFor(session);
    final next = upcomingTurn(session.route, session.navProgress);
    if (_live && next.km > .25) {
      final op = session.operatorFilter;
      final risk = _coverageCues.take(
        route: session.route,
        op: op,
        progress: session.navProgress,
        nextTurnKm: next.km,
        speedKmh: _speed,
        now: DateTime.now(),
        enabled: session.notify.blackspots && !_offRoute && _fix != null &&
            (_fixAccuracy ?? double.infinity) <= 50 && !_arrived,
      );
      if (risk == null) return;
      final who = op == 'all' ? 'All four networks' : operatorLabel(op);
      final distance = risk.ahead < .1 ? 'less than one hundred metres' :
          '${(risk.ahead * 10).round() * 100} metres';
      try {
        _coverageSpeaking = true;
        await _tts.speak('$who may have weak signal in $distance.');
      } catch (_) {
        // The visual warning remains available if speech is unavailable.
      } finally {
        _coverageSpeaking = false;
      }
      return;
    }
    final line = turns[_turnIndex(session).clamp(0, turns.length - 1)].$1;
    final key = '${session.route.id}:${_turnIndex(session)}:$line';
    if (key == _spoken) return;
    _spoken = key;
    try {
      await _tts.stop();
      if (!mounted || _spoken != key || _status != null ||
          ref.read(sessionProvider)?.voiceOn != true) return;
      await _tts.speak(line);
    } catch (_) {
      if (_spoken == key) _spoken = null;
    }
  }

  // ── Camera ────────────────────────────────────────────────────────────────

  // Measure the road visible between guidance and the arrival panel.
  final _roadWindow = GlobalKey();
  final _mapFrame = GlobalKey();
  final _heading = DriveHeading();
  final _bearing = ValueNotifier<double>(0);
  bool _northUp = false;
  bool _cameraQueued = false;
  bool _moving = false;
  bool _pending = false;
  double _zoomBias = 0;
  double? _gestureZoom;
  double? _manualZoom;
  double? _lastZoom;
  LatLng? _lastFix;
  double _lastProgress = 0;
  ({
    LatLng point,
    double bearing,
    double zoom,
    EdgeInsets padding,
    double pitch,
  })?
  _target;

  double _direction(Session s) =>
      (_live ? _heading.degrees : null) ??
      roadBearing(s.route.points, _match?.pointFraction ?? s.navProgress) ??
      _target?.bearing ??
      0;

  EdgeInsets _drivePadding({bool overview = false}) {
    final area = _roadWindow.currentContext?.findRenderObject() as RenderBox?;
    final frame = _mapFrame.currentContext?.findRenderObject() as RenderBox?;
    if (area == null || frame == null || !area.hasSize || !frame.hasSize) {
      return EdgeInsets.zero;
    }
    final top = area.localToGlobal(Offset.zero, ancestor: frame).dy;
    final bottom = math.max(0.0, frame.size.height - top - area.size.height);
    if (overview) return EdgeInsets.fromLTRB(32, top + 8, 32, bottom + 8);
    // MapLibre centres the target inside the padded rectangle.
    return EdgeInsets.only(
      top: top + area.size.height * (_northUp ? 0 : .34),
      bottom: bottom,
    );
  }

  void _scheduleFollow() {
    if (_cameraQueued || !_following) return;
    _cameraQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cameraQueued = false;
      if (mounted) unawaited(_follow());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  double _autoZoom(Session s) {
    final ahead = s.route.maneuvers.isEmpty || _offRoute
        ? null
        : upcomingTurn(s.route, s.navProgress).km;
    return driveZoom(_live ? _speed : (_playing ? 55 : null), ahead);
  }

  Future<void> _follow() async {
    if (!_following || _map.touching || !_map.isReady || (_live && _fix == null)) return;
    if (_moving) {
      _pending = true;
      return;
    }
    final state = ref.read(sessionProvider);
    if (state == null) return;
    final s = _view(state);
    final point = _fix ?? pointAlong(s.route.points, s.navProgress);
    final requested = _manualZoom ?? (_autoZoom(s) + _zoomBias).clamp(13.0, 19.0).toDouble();
    final zoom = _lastZoom != null && (requested - _lastZoom!).abs() < .18
        ? _lastZoom!
        : requested;
    final next = (
      point: point,
      bearing: _northUp ? 0.0 : _direction(s),
      zoom: zoom,
      padding: _drivePadding(),
      pitch: _northUp ? 0.0 : _drivePitch,
    );
    if (_target == next) return;
    final initial = _target == null;
    _target = next;
    _lastZoom = zoom;
    _moving = true;
    try {
      await _map.moveTo(
        point,
        zoom,
        bearing: next.bearing,
        pitch: next.pitch,
        padding: next.padding,
        duration: Motion.of(
          context,
          initial ? Motion.recenter : const Duration(milliseconds: 450),
        ),
        curve: Curves.easeOut,
      );
    } finally {
      _moving = false;
      if (mounted && _pending) {
        _pending = false;
        _scheduleFollow();
      }
    }
  }

  void _recenter() {
    _gestureZoom = null;
    _target = null;
    _manualZoom = null;
    _zoomBias = 0;
    _lastZoom = null;
    setState(() => _following = true);
    _scheduleFollow();
  }

  void _overview(Session session) {
    _gestureZoom = null;
    setState(() => _following = false);
    _map.fitPoints(
      session.route.points,
      padding: _drivePadding(overview: true),
      duration: Motion.of(context, Motion.recenter),
    );
  }

  void _zoomIn() {
    if (_following) {
      if (_manualZoom != null) {
        _manualZoom = math.min(19.0, _manualZoom! + 1);
      } else {
        _zoomBias = math.min(4, _zoomBias + 1);
      }
      _scheduleFollow();
    } else if (_map.center != null) {
      _map.moveTo(
        _map.center!,
        ((_map.zoom ?? 15) + 1).clamp(2, 19).toDouble(),
        duration: Motion.of(context, Motion.standard),
        pitch: _map.pitch,
        bearing: _map.bearing,
      );
    }
  }

  void _gestureEnded() {
    final before = _gestureZoom;
    _gestureZoom = null;
    final after = _map.zoom;
    if (before == null || after == null || (after - before).abs() < .05) return;
    // A pinch changes the zoom preference. A pan stays in free exploration.
    _manualZoom = after;
    _lastZoom = after;
    _target = null;
    setState(() => _following = true);
    _scheduleFollow();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final predictions = _live && showForecasts
        ? ref.watch(predictionFeedProvider).asData?.value
        : null;
    return SessionGate(
      builder: (context, state) {
        final session = _view(state);
        final here =
            _fix ??
            _lastFix ??
            pointAlong(session.route.points, session.navProgress);
        final level = session.currentSegmentLevel();
        final forecast = _fix == null || _offRoute || _status != null
            ? null
            : predictions?.at(here, session.operatorFilter);
        final historical = session.route.stats['all']?.containsKey('measuredMetres') == true;
        final warnings = session.notify.blackspots && _status == null && !_offRoute;
        final risk = historical && warnings ? nextCoverageRisk(
            session.route.segments, session.operatorFilter, session.navProgress,
            session.route.durationMin) : null;
        final gap = historical ? risk?.gap : !warnings ? null : nextGap(
                session.route,
                session.operatorFilter,
                session.navProgress,
              );
        final recovery = _live || !session.notify.recovery
            ? null
            : nextRecovery(
                session.catalog.places,
                here,
                session.destination.point,
              );
        final remainingMin =
            (session.route.durationMin * (1 - session.navProgress)).round();
        final remainKm = session.route.distanceKm * (1 - session.navProgress);
        final eta = TimeOfDay.fromDateTime(
          DateTime.now().add(Duration(minutes: remainingMin)),
        );
        final turns = _turnsFor(session);
        final turnIndex = _turnIndex(session).clamp(0, turns.length - 1);
        final nextTurn = turnIndex + 1 < turns.length
            ? turns[turnIndex + 1].$1
            : '';
        final ahead = upcomingTurn(session.route, session.navProgress).km;
        final distanceLabel = ahead < 1
            ? '${(ahead * 1000).round()} m'
            : '${ahead.toStringAsFixed(1)} km';
        final speed = _live
            ? _speed
            : _playing
            ? (session.simulateLoss
                  ? 0
                  : 42 + (session.navProgress * 28).round())
            : null;
        final kmToGap = gap == null ? null : risk?.ahead ?? _kmToGap(session, gap);
        _scheduleFollow();

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: context.palette.surface,
            systemNavigationBarIconBrightness: dark
                ? Brightness.light
                : Brightness.dark,
          ),
          child: Scaffold(
            backgroundColor: context.palette.ink,
            body: Stack(
              key: _mapFrame,
              children: [
                Positioned.fill(child: _navMap(session, here)),
                SafeArea(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final compact = constraints.maxHeight < 840;
                          final veryCompact = constraints.maxHeight < 600;
                          final landscape = constraints.maxHeight < 480;
                          final hideExtras =
                              landscape || (_expanded && compact);
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _instructionCard(
                                session,
                                _status ?? turns[turnIndex].$1,
                                _arrived ? PhosphorIconsBold.flagCheckered : _status == null
                                    ? turns[turnIndex].$2
                                    : PhosphorIconsRegular.gps,
                                _status == null && !hideExtras ? nextTurn : '',
                                nextIcon: turnIndex + 1 < turns.length
                                    ? turns[turnIndex + 1].$2
                                    : PhosphorIconsFill.mapPin,
                                caption: _status == null && ahead > 0
                                    ? 'In $distanceLabel'
                                    : session.route.name,
                                compact: compact,
                              ),
                              SizedBox(height: veryCompact ? 6 : 10),
                              if (session.notify.lossRestore && !hideExtras &&
                                  (!_live || (_fix != null && !_offRoute)))
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: _signalStatus(session, forecast ?? level, forecast != null),
                                  ),
                                ),
                              if (session.notify.safety && level == 'none' &&
                                  _status == null && !veryCompact && !hideExtras)
                                Container(
                                  margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                                  padding: const EdgeInsets.all(8),
                                  color: context.palette.surface,
                                  child: Text(
                                    'Coverage may be limited. Emergency number: ${emergencyRegion().emergency.first.number}',
                                    style: TextStyle(color: context.palette.sos, fontSize: 12),
                                  ),
                                ),
                              if (gap != null && !veryCompact && !hideExtras)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    8,
                                    12,
                                    0,
                                  ),
                                  child: _coverageWarning(
                                    session,
                                    gap,
                                    kmToGap!,
                                    recovery,
                                    here,
                                    compact: compact,
                                  ),
                                ),
                              Expanded(
                                child:
                                    NotificationListener<
                                      SizeChangedLayoutNotification
                                    >(
                                      onNotification: (_) {
                                        _scheduleFollow();
                                        return false;
                                      },
                                      child: SizeChangedLayoutNotifier(
                                        child: SizedBox(
                                          key: _roadWindow,
                                          child: _mapActions(session, speed),
                                        ),
                                      ),
                                    ),
                              ),
                              _bottomBar(
                                session,
                                level,
                                gap,
                                recovery,
                                here,
                                remainKm,
                                remainingMin,
                                eta,
                                compact: compact,
                                veryCompact: veryCompact,
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  double _kmToGap(Session session, RouteSegment gap) {
    final segs = session.route.segments;
    final total = segs.fold<double>(0, (t, s) => t + s.km);
    var start = 0.0;
    for (final s in segs) {
      if (identical(s, gap)) break;
      start += s.km;
    }
    return (start - session.navProgress * total).clamp(0, double.infinity);
  }

  // ── Turn card ─────────────────────────────────────────────────────────────

  Widget _instructionCard(
    Session session,
    String turn,
    IconData icon,
    String nextTurn, {
    required IconData nextIcon,
    required String caption,
    required bool compact,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            decoration: BoxDecoration(
              color: const Color(0xFF086652),
              borderRadius: BorderRadius.circular(24),
              boxShadow: softShadow(context),
            ),
            padding: EdgeInsets.fromLTRB(16, compact ? 12 : 16, 18, 14),
            child: Row(
              children: [
                AnimatedSwitcher(
                  duration: Motion.of(context, Motion.standard),
                  transitionBuilder: (c, a) => FadeTransition(
                    opacity: a,
                    child: ScaleTransition(scale: a, child: c),
                  ),
                  child: Icon(
                    icon,
                    key: ValueKey(icon),
                    size: compact ? 40 : 48,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: Motion.of(context, Motion.standard),
                    switchInCurve: Motion.enter,
                    transitionBuilder: (c, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                        position: Tween(
                          begin: const Offset(0, 0.25),
                          end: Offset.zero,
                        ).animate(a),
                        child: c,
                      ),
                    ),
                    child: Column(
                      key: ValueKey(turn),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize:
                                _status == null && caption.startsWith('In ')
                                ? 22
                                : 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          turn,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 18 : 21,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (nextTurn.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(left: 14),
              padding: const EdgeInsets.fromLTRB(12, 7, 14, 8),
              decoration: BoxDecoration(
                color: const Color(0xFF054D41),
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(16),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Then',
                    style: TextStyle(
                      color: Color(0xDDFFFFFF),
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(nextIcon, size: 16, color: Colors.white),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      nextTurn,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ── Signal status + warning ───────────────────────────────────────────────

  Widget _signalStatus(Session session, String level, bool predicted) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 14, 7),
      decoration: BoxDecoration(
        color: context.palette.surface.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SignalBars(level: level),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              predicted
                  ? '${session.operatorFilter == 'all' ? 'Best' : operatorLabel(session.operatorFilter)} forecast · ${levelWord(level)}'
                  : session.route.stats['all']?.containsKey('measuredMetres') == true
                  ? '${operatorLabel(session.operatorFilter)} ${session.historySegment.estimateAccuracy.containsKey(session.operatorFilter) ? "Predicted" : level == "unknown" || level=="claimed" ? "Coverage" : "Measured"} · ${levelWord(level)}'
                  : '${operatorLabel(session.operatorFilter)}: ${levelWord(level)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.palette.text,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverageWarning(
    Session session,
    RouteSegment gap,
    double kmToGap,
    Place? recovery,
    LatLng here, {
    required bool compact,
  }) {
    final noSignal = gap.levelFor(session.operatorFilter) == 'none';
    final inside = kmToGap < 0.5;
    final historical = session.route.stats['all']?.containsKey('measuredMetres') == true;
    final headline = historical
        ? (kmToGap <= 0 ? 'Signal may be weak here' : 'Possible weak signal in ${riskDistance(kmToGap)}')
        : inside
        ? (noSignal
              ? 'No signal on this stretch'
              : 'Weak signal on this stretch')
        : '${noSignal ? 'No signal' : 'Weak signal'} in ${kmToGap.toStringAsFixed(kmToGap < 10 ? 1 : 0)} km';
    return Container(
      decoration: BoxDecoration(
        color: context.palette.warningContainer.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: context.palette.moderate.withValues(alpha: 0.35),
        ),
      ),
      padding: EdgeInsets.all(compact ? 12 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: context.palette.moderate.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  PhosphorIconsBold.wifiSlash,
                  size: 19,
                  color: context.palette.moderate,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      style: TextStyle(
                        color: context.palette.onWarningContainer,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      gap.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.palette.text,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      '${riskDistance(gap.km)} · about ${formatDuration(gap.min)} ${noSignal ? 'without signal' : 'with weak signal'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (recovery != null && !compact) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const SizedBox(width: 50),
                Icon(
                  PhosphorIconsBold.wifiHigh,
                  size: 15,
                  color: context.palette.good,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    distance(here, recovery.point) / 1000 < kmToGap
                        ? 'Last strong signal: ${recovery.name} · ${(distance(here, recovery.point) / 1000).toStringAsFixed(1)} km'
                        : 'Signal back at ${recovery.name} · ${(distance(here, recovery.point) / 1000).toStringAsFixed(1)} km',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.palette.good,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ],

        ],
      ),
    );
  }

  // ── Map buttons ───────────────────────────────────────────────────────────

  Widget _mapActions(Session session, int? speed) {
    final buttons = [
      _MapButton(
        tooltip: _northUp ? 'Follow driving direction' : 'Keep north up',
        onTap: () {
          _northUp = !_northUp;
          _recenter();
        },
        child: ValueListenableBuilder<double>(
          valueListenable: _bearing,
          builder: (_, angle, child) =>
              Transform.rotate(angle: -angle * math.pi / 180, child: child),
          child: const CustomPaint(painter: _CompassNeedle()),
        ),
      ),
      _MapButton(
        icon: session.voiceOn
            ? PhosphorIconsFill.speakerHigh
            : PhosphorIconsRegular.speakerSlash,
        tooltip: session.voiceOn ? 'Mute voice' : 'Turn on voice',
        onTap: () async {
          ref
              .read(sessionProvider.notifier)
              .update((s) => s.copyWith(voiceOn: !s.voiceOn));
          if (session.voiceOn) {
                _spoken = null;
                await _stopGuidance();
              } else {
                await _maybeSpeak();
              }
        },
      ),
      _MapButton(
        icon: PhosphorIconsRegular.path,
        tooltip: 'Show full route',
        onTap: () => _overview(session),
      ),
      _MapButton(
        icon: PhosphorIconsRegular.plus,
        tooltip: 'Zoom in',
        onTap: _zoomIn,
      ),
    ];
    return LayoutBuilder(
      builder: (context, size) {
        final short = size.maxHeight < 236;
        return Stack(
          children: [
            Positioned(
              right: 12,
              top: 6,
              bottom: 6,
              child: Align(
                alignment: Alignment.topRight,
                child: short
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final button in buttons)
                            Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: button,
                            ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final button in buttons)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: button,
                            ),
                        ],
                      ),
              ),
            ),
            Positioned(
              left: 12,
              bottom: 8,
              child: !_following
                  ? _RecenterPill(onTap: _recenter)
                  : speed != null && size.maxHeight > 76
                  ? _SpeedBubble(speed: speed)
                  : const SizedBox.shrink(),
            ),
          ],
        );
      },
    );
  }

  Widget _bottomBar(
    Session session,
    String level,
    RouteSegment? gap,
    Place? recovery,
    LatLng here,
    double remainKm,
    int remainingMin,
    TimeOfDay eta, {
    required bool compact,
    required bool veryCompact,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Color(0x26000000),
            blurRadius: 12,
            offset: Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(14, veryCompact ? 6 : 8, 14, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 32,
            height: 4,
            decoration: BoxDecoration(
              color: context.palette.outline,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: veryCompact ? 4 : 8, bottom: 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'End navigation',
                  style: IconButton.styleFrom(
                    backgroundColor: context.palette.elevated,
                    foregroundColor: context.palette.text,
                  ),
                  onPressed: () {
                    _play(false);
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go('/map');
                    }
                  },
                  icon: const Icon(PhosphorIconsBold.x),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        (_offRoute || (_live && _fix == null))
                            ? '—'
                            : formatDuration(remainingMin),
                        style: TextStyle(
                          color: gap == null
                              ? context.palette.good
                              : context.palette.moderate,
                          fontSize: veryCompact ? 22 : 26,
                          fontWeight: FontWeight.w700,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _live && _fix == null
                            ? 'Waiting for GPS'
                            : _offRoute
                            ? 'Waiting for new route'
                            : '${remainKm.toStringAsFixed(remainKm < 10 ? 1 : 0)} km · ${eta.format(context)}',
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                IconButton(
                  tooltip: _expanded
                      ? 'Collapse route details'
                      : 'Expand route details',
                  style: IconButton.styleFrom(
                    backgroundColor: context.palette.elevated,
                    foregroundColor: context.palette.text,
                  ),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: Motion.of(context, Motion.standard),
                    child: const Icon(PhosphorIconsBold.caretUp),
                  ),
                ),
              ],
            ),
          ),
          AnimatedSize(
            duration: Motion.of(context, Motion.standard),
            curve: Motion.enter,
            alignment: Alignment.topCenter,
            child: _expanded
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height < 480
                          ? 64
                          : veryCompact
                          ? 92
                          : compact
                          ? 160
                          : 210,
                    ),
                    child: SingleChildScrollView(
                      child: _expandedDetails(
                        session,
                        level,
                        gap,
                        recovery,
                        here,
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          if (showTestTools && !_live)
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: context.palette.beacon,
                      foregroundColor: context.palette.ink,
                    ),
                    onPressed: () {
                      _play(!_playing);
                      setState(() {});
                    },
                    icon: Icon(
                      _playing
                          ? PhosphorIconsFill.pause
                          : session.travelMode == RoadMode.car
                          ? PhosphorIconsFill.car
                          : Icons.play_arrow_rounded,
                    ),
                    label: Text(
                      _playing ? 'Pause simulation' : session.travelMode == RoadMode.car
                          ? 'Simulate drive' : 'Simulate ride',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  tooltip: 'More test options',
                  color: context.palette.elevated,
                  onSelected: (value) {
                    if (value == 'reroute_demo') {
                      ref
                          .read(sessionProvider.notifier)
                          .update((s) => s.copyWith(deviated: true));
                      setState(() => _expanded = true);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: 'reroute_demo',
                      child: Text('Simulate going off route'),
                    ),
                  ],
                  icon: Icon(
                    PhosphorIconsBold.dotsThree,
                    color: context.palette.text,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _expandedDetails(
    Session session,
    String level,
    RouteSegment? gap,
    Place? recovery,
    LatLng here,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Route connectivity',
            style: TextStyle(
              color: context.palette.route,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 12,
            width: double.infinity,
            child: CustomPaint(
              painter: _RouteCoveragePainter(
                segments: session.route.segments,
                operator: session.operatorFilter,
                progress: session.navProgress,
                palette: context.palette,
              ),
            ),
          ),
          if (gap != null) ...[
            const SizedBox(height: 8),
            Text(
              '${gap.label} · ${riskDistance(gap.km)} · ${formatDuration(gap.min)}',
              style: TextStyle(color: context.palette.text),
            ),
          ],
          if (recovery != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  PhosphorIconsRegular.wifiHigh,
                  size: 18,
                  color: context.palette.good,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${recovery.name} · ${(distance(here, recovery.point) / 1000).toStringAsFixed(1)} km · ${recovery.subtitle}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.palette.text),
                  ),
                ),
              ],
            ),
          ],
          if (session.deviated) ...[
            const SizedBox(height: 8),
            Text(
              'You left the selected route. The Nagarjuna Sagar alternative adds time and keeps more recovery towns.',
              style: TextStyle(color: context.palette.muted),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () {
                ref
                    .read(sessionProvider.notifier)
                    .update(
                      (s) => s.copyWith(
                        selectedRouteId: 'sagar',
                        deviated: false,
                        navProgress: 0.12,
                      ),
                    );
              },
              child: const Text('Take the better-signal route'),
            ),
          ],
        ],
      ),
    );
  }

  // ── Map ───────────────────────────────────────────────────────────────────

  Widget _navMap(Session session, LatLng here) {
    final pal = context.palette;
    return AppMap(
      controller: _map,
      onReady: () {
        _target = null;
        _scheduleFollow();
      },
      onBearing: (value) {
        if (mounted) _bearing.value = value;
      },
      onSettled: _gestureEnded,
      initialCenter: here,
      initialZoom: _live && _fix == null ? 14 : _autoZoom(session),
      initialPitch: _drivePitch,
      look: Theme.of(context).brightness == Brightness.dark
          ? MapLook.dark
          : MapLook.light,
      attributionPadding: const EdgeInsets.fromLTRB(8, 0, 0, 92),
      onUserMove: () {
        if (_following) _gestureZoom = _map.zoom;
        if (_following) setState(() => _following = false);
      },
      lines: signalRouteLines(session.route, session.operatorFilter, pal, zoom: _map.zoom ?? 15),
      markers: [
        for (final (i, stop) in session.route.options.stops.indexed)
          if (i >= _visited)
            MapMarker(point: stop.point, size: const Size.square(30),
                child: CircleAvatar(child: Text('${i + 1}'))),
        MapMarker(
          point: session.destination.point,
          size: const Size(36, 36),
          alignment: Alignment.bottomCenter,
          child: Icon(
            PhosphorIconsFill.mapPin,
            color: pal.destination,
            size: 34,
          ),
        ),
        if (!_live || _fix != null)
          MapMarker(
            point: here,
            size: const Size.square(38),
            child: Semantics(
              label: 'Your position',
              child: ValueListenableBuilder<double>(
                valueListenable: _bearing,
                builder: (_, bearing, child) => Transform.rotate(
                  angle:
                      headingDelta(bearing, _direction(session)) *
                      math.pi /
                      180,
                  child: child,
                ),
                child: const _NavPuck(),
              ),
            ),
          ),
      ],
    );
  }
}

class _NavPuck extends StatelessWidget {
  const _NavPuck();

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: context.palette.route.withValues(alpha: .11),
          ),
          child: const SizedBox.square(dimension: 38),
        ),
        const Icon(
          Icons.navigation_rounded,
          color: Colors.white,
          size: 36,
          shadows: [
            Shadow(
              color: Color(0x55000000),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        const Icon(
          Icons.navigation_rounded,
          color: Color(0xFF1765E6),
          size: 29,
        ),
      ],
    );
  }
}

class _CompassNeedle extends CustomPainter {
  const _CompassNeedle();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(size.width / 2, size.height / 2);
    for (final color in const [Color(0xFFE03939), Color(0xFF8996A8)]) {
      canvas.drawPath(
        Path()
          ..moveTo(-6, 0)
          ..lineTo(0, -15)
          ..lineTo(6, 0)
          ..close(),
        Paint()..color = color,
      );
      canvas.rotate(math.pi);
    }
    canvas.drawCircle(Offset.zero, 2, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_CompassNeedle oldDelegate) => false;
}

class _MapButton extends StatelessWidget {
  const _MapButton({
    this.child,
    this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final Widget? child;
  final IconData? icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: context.palette.surface.withValues(alpha: 0.95),
        shape: const CircleBorder(),
        elevation: 2,
        shadowColor: Colors.black38,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: child ?? Icon(icon, color: context.palette.text, size: 21),
          ),
        ),
      ),
    );
  }
}

class _RecenterPill extends StatelessWidget {
  const _RecenterPill({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.palette.elevated,
      shape: const StadiumBorder(),
      elevation: 2,
      shadowColor: Colors.black38,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 18, 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                PhosphorIconsFill.navigationArrow,
                size: 17,
                color: context.palette.route,
              ),
              SizedBox(width: 8),
              Text(
                'Re-center',
                style: TextStyle(
                  color: context.palette.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpeedBubble extends StatelessWidget {
  const _SpeedBubble({required this.speed});

  final int speed;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 60,
      height: 60,
      decoration: BoxDecoration(
        color: context.palette.surface.withValues(alpha: 0.95),
        shape: BoxShape.circle,
        border: Border.all(color: context.palette.border, width: 2),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$speed',
            style: TextStyle(
              color: context.palette.text,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1.1,
            ),
          ),
          Text(
            'km/h',
            style: TextStyle(
              color: context.palette.muted,
              fontSize: 11,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}

class _RouteCoveragePainter extends CustomPainter {
  const _RouteCoveragePainter({
    required this.segments,
    required this.operator,
    required this.progress,
    required this.palette,
  });

  final List<RouteSegment> segments;
  final String operator;
  final double progress;
  final SignalPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (segments.isEmpty) return;
    final totalKm = segments.fold<double>(0, (sum, s) => sum + s.km);
    if (totalKm <= 0) return;
    final centerY = size.height / 2;
    canvas.drawLine(
      Offset(0, centerY),
      Offset(size.width, centerY),
      Paint()
        ..color = palette.elevated
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );

    var left = 0.0;
    for (final segment in segments) {
      final width = size.width * segment.km / totalKm;
      final level = segment.levels[operator] ?? 'unknown';
      final color = routeSignalColor(level, palette);
      if (level == 'none') {
        final dot = Paint()..color = color;
        for (var x = left + 2.5; x < left + width; x += 8) {
          canvas.drawCircle(Offset(x, centerY), 2.2, dot);
        }
      } else if (segment.estimateAccuracy.containsKey(operator)) {
        final dash = Paint()..color = color..strokeWidth = 5;
        for(var x=left;x<left+width;x+=9) {
          canvas.drawLine(Offset(x,centerY),Offset(math.min(x+5,left+width),centerY),dash);
        }
      } else {
        canvas.drawLine(
          Offset(left, centerY),
          Offset(left + width, centerY),
          Paint()
            ..color = color
            ..strokeWidth = 5
            ..strokeCap = StrokeCap.round,
        );
      }
      left += width;
    }

    final x = size.width * progress.clamp(0.0, 1.0);
    canvas.drawCircle(Offset(x, centerY), 5, Paint()..color = Colors.white);
    canvas.drawCircle(
      Offset(x, centerY),
      3,
      Paint()..color = const Color(0xFF086652),
    );
  }

  @override
  bool shouldRepaint(_RouteCoveragePainter old) =>
      old.segments != segments ||
      old.operator != operator ||
      old.progress != progress ||
      old.palette != palette;
}
