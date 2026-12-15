import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import 'package:geolocator/geolocator.dart';

import '../../backend/backend.dart' show backendEnabledProvider;
import '../../backend/backend_config.dart';
import '../../backend/places_and_routes.dart';
import 'route_progress.dart';
import 'reroute_gate.dart';
import '../../signal/signal_provider.dart';
import '../map/live_routes.dart' show LiveCatalog, journeysFromPlanned;
import '../../core/geo.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../maps/app_map.dart';
import '../../maps/map_style.dart' show MapLook;
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
import '../map/route_details.dart' show routeSteps;

/// Turn-by-turn driving in a night-navy theme. On entry the camera tilts
/// into a 3D-style view and dives to your position. Coverage warnings sit
/// right under the turn card, since that's the thing SignalSafe is for.
class NavigationScreen extends ConsumerStatefulWidget {
  const NavigationScreen({super.key});

  @override
  ConsumerState<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends ConsumerState<NavigationScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  StreamSubscription<Position>? _positions;
  Timer? _expiry;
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
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_live) return;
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
    if (!mounted) return;
    _rerouteGate.reset();
    _rerouteFailure = null;
    _offRoute = false;
    _fixAccuracy = null;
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
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.bestForNavigation,
            ),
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
    final confident = off &&
        (match == null || match.offsetMeters > 65 + p.accuracy);
    final token = confident
        ? _rerouteGate.offRoute(p.timestamp, now)
        : null;
    if (off && !confident) _rerouteGate.reset();
    setState(() {
      _fix = point;
      _speed = p.speed.isFinite && p.speed >= 0
          ? (p.speed * 3.6).round()
          : null;
      _match = match;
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
    if (!mounted || !_rerouteGate.accepts(token) ||
        !_offRoute || _fix == null || _positions == null) {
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
      final planned = await api.route(
        from,
        original.destination.point,
        bike: original.travelMode == 'bike',
        alternatives: false,
        fresh: true,
      ).timeout(const Duration(seconds: 20));
      if (!_canApplyReroute(original, token)) return;
      final usable = planned.where((r) =>
          r.points.length >= 2 &&
          r.distanceKm.isFinite && r.distanceKm >= 0 &&
          r.durationMin >= 0 &&
          r.steps.any((step) => step.text.trim().isNotEmpty)).toList();
      if (usable.isEmpty) throw StateError('No usable route');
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
      final originId = original.catalog.places
          .where((place) => place.category == 'origin')
          .firstOrNull?.id ?? 'gachibowli';
      ref.read(sessionProvider.notifier).update((s) {
        final origin = Place(
          id: originId,
          name: 'Your location',
          category: 'origin',
          point: from,
          subtitle: '',
        );
        return s.copyWith(
          catalog: s.catalog.atGps(latest).withLive(place: origin, routes: routes),
          originId: originId,
          selectedRouteId: route.id,
          navProgress: progress.fraction,
          navActive: true,
          deviated: false,
        );
      });
      _rerouteGate.reset();
      _rerouteRouteId = route.id;
      _rerouteFailure = null;
      _spoken = null;
      setState(() {
        _match = progress;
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
      !_live ? s : s.copyWith(navProgress: _match?.fraction ?? 0);
  int _turnIndex(Session s) => s.route.maneuvers.isEmpty
      ? segmentIndex(s.route, s.navProgress)
      : upcomingTurn(s.route, s.navProgress).index;

  Timer? _timer;
  final _tts = FlutterTts();
  final _map = AppMapController();

  /// True while the opening dive runs, so following doesn't cut it short.
  bool _diving = false;

  String? _spoken;
  bool _playing = false;
  bool _expanded = false;
  bool _following = true;
  bool _introDone = false;
  double _cameraProgress = -1;

  static const _driveZoom = 15.0;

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
    WidgetsBinding.instance.removeObserver(this);
    _rerouteGate.reset();
    _positions?.cancel();
    _positions = null;
    _expiry?.cancel();
    _timer?.cancel();
    if (_spoken != null) _tts.stop();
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
    if (_live && next.km > .25) return;
    final line = turns[_turnIndex(session).clamp(0, turns.length - 1)].$1;
    if (line == _spoken) return;
    _spoken = line;
    try {
      await _tts.stop();
      await _tts.speak(line);
    } catch (_) {}
  }

  // ── Camera ────────────────────────────────────────────────────────────────

  /// Keeps your position in the lower third while driving, so you see more
  /// of the road ahead.
  EdgeInsets _drivePadding() =>
      EdgeInsets.only(top: MediaQuery.sizeOf(context).height * 0.36);

  /// Which way the road ahead points, so the map turns with you.
  double _heading(Session session) {
    final pts = session.route.points;
    final progress = _match?.pointFraction ?? session.navProgress;
    final a = pointAlong(pts, progress);
    final b = pointAlong(
      pts,
      (progress + 1 / math.max(1, pts.length - 1)).clamp(0.0, 1.0),
    );
    if (a == b) return _map.bearing;
    final lat1 = a.latitudeInRad, lat2 = b.latitudeInRad;
    final dLng = b.longitudeInRad - a.longitudeInRad;
    final y = math.sin(dLng) * math.cos(lat2);
    final x =
        math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  /// Cinematic entry: start on the whole route, then tilt and dive to you.
  void _intro(Session session, LatLng here) {
    if (_introDone) return;
    _introDone = true;
    final reduced = Motion.reduced(context);
    _map.fitPoints(
      session.route.points,
      padding: const EdgeInsets.all(60),
      duration: Duration.zero,
    );
    if (reduced) {
      _map.moveTo(
        here,
        _driveZoom,
        duration: Duration.zero,
        pitch: _drivePitch,
        bearing: _heading(session),
        padding: _drivePadding(),
      );
      return;
    }
    _diving = true;
    Future.delayed(const Duration(milliseconds: 260), () async {
      if (!mounted) return;
      await _map.moveTo(
        here,
        _driveZoom,
        duration: Motion.cinematic,
        curve: Motion.travel,
        pitch: _drivePitch,
        bearing: _heading(session),
        padding: _drivePadding(),
      );
      _diving = false;
    });
  }

  void _follow(Session session, LatLng here, double progress) {
    if (!_following || !_introDone) return;
    if (!_live && (_cameraProgress - progress).abs() < 0.012) return;
    _cameraProgress = progress;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _diving) return;
      _map.moveTo(
        here,
        _map.zoom ?? _driveZoom,
        duration: Motion.of(context, const Duration(milliseconds: 650)),
        curve: Curves.easeInOut,
        bearing: _heading(session),
        pitch: _drivePitch,
        padding: _drivePadding(),
      );
    });
  }

  void _recenter(Session session, LatLng here) {
    setState(() => _following = true);
    _map.moveTo(
      here,
      _driveZoom,
      duration: Motion.of(context, Motion.recenter),
      pitch: _drivePitch,
      bearing: _heading(session),
      padding: _drivePadding(),
    );
  }

  void _overview(Session session) {
    setState(() => _following = false);
    _map.fitPoints(
      session.route.points,
      padding: const EdgeInsets.fromLTRB(48, 220, 48, 200),
      duration: Motion.of(context, Motion.recenter),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.of(Brightness.dark),
      child: SessionGate(
        builder: (context, state) {
          final session = _view(state);
          final here =
              _fix ?? pointAlong(session.route.points, session.navProgress);
          final level = session.currentSegmentLevel();
          final gap = _status != null
              ? null
              : nextGap(
                  session.route,
                  session.operatorFilter,
                  session.navProgress,
                );
          final recovery = _live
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
          final kmToGap = gap == null ? null : _kmToGap(session, gap);
          _follow(session, here, session.navProgress);

          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: const SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.light,
              systemNavigationBarColor: NavPalette.surface,
              systemNavigationBarIconBrightness: Brightness.light,
            ),
            child: Scaffold(
              backgroundColor: NavPalette.night,
              body: Stack(
                children: [
                  Positioned.fill(child: _navMap(session, here)),
                  // Soft fade so the horizon melts into the night sky.
                  const Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: 200,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [NavPalette.night, Color(0x000B1626)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  SafeArea(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final compact = constraints.maxHeight < 840;
                            final veryCompact = constraints.maxHeight < 600;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _instructionCard(
                                  session,
                                  _status ?? turns[turnIndex].$1,
                                  _status == null
                                      ? turns[turnIndex].$2
                                      : PhosphorIconsRegular.gps,
                                  _status == null ? nextTurn : '',
                                  nextIcon: turnIndex + 1 < turns.length
                                      ? turns[turnIndex + 1].$2
                                      : PhosphorIconsFill.mapPin,
                                  caption: _status == null && ahead > 0
                                      ? 'In $distanceLabel'
                                      : session.route.name,
                                  compact: compact,
                                ),
                                SizedBox(height: veryCompact ? 6 : 10),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: _signalStatus(session, level),
                                  ),
                                ),
                                if (gap != null && !veryCompact)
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
                                      level,
                                      compact: compact,
                                    ),
                                  ),
                                Expanded(
                                  child: _mapActions(session, here, speed),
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
      ),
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
              color: NavPalette.instruction,
              borderRadius: BorderRadius.circular(24),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 16,
                  offset: Offset(0, 6),
                ),
              ],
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
                          style: const TextStyle(
                            color: Color(0xCCFFFFFF),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          turn,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 21 : 24,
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
              decoration: const BoxDecoration(
                color: NavPalette.instructionDeep,
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(16),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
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
                      style: const TextStyle(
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

  Widget _signalStatus(Session session, String level) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 14, 7),
      decoration: BoxDecoration(
        color: NavPalette.surface.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SignalBars(level: level),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '${operatorLabel(session.operatorFilter)}: ${levelWord(level)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: NavPalette.text,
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
    LatLng here,
    String level, {
    required bool compact,
  }) {
    final noSignal = gap.levelFor(session.operatorFilter) == 'none';
    final inside = kmToGap < 0.5;
    final headline = inside
        ? (noSignal
              ? 'No signal on this stretch'
              : 'Weak signal on this stretch')
        : '${noSignal ? 'No signal' : 'Weak signal'} in ${kmToGap.toStringAsFixed(kmToGap < 10 ? 1 : 0)} km';
    return Container(
      decoration: BoxDecoration(
        color: NavPalette.warningSurface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NavPalette.warning.withValues(alpha: 0.35)),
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
                  color: NavPalette.warning.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  PhosphorIconsBold.wifiSlash,
                  size: 19,
                  color: NavPalette.warning,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      style: const TextStyle(
                        color: NavPalette.warning,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      gap.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: NavPalette.text,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      '${gap.km.toStringAsFixed(0)} km · about ${formatDuration(gap.min)} ${noSignal ? 'without signal' : 'with weak signal'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: NavPalette.muted,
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
                const Icon(
                  PhosphorIconsBold.wifiHigh,
                  size: 15,
                  color: NavPalette.good,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    distance(here, recovery.point) / 1000 < kmToGap
                        ? 'Last strong signal: ${recovery.name} · ${(distance(here, recovery.point) / 1000).toStringAsFixed(1)} km'
                        : 'Signal back at ${recovery.name} · ${(distance(here, recovery.point) / 1000).toStringAsFixed(1)} km',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: NavPalette.good,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (session.simulateLoss || level == 'none') ...[
            const SizedBox(height: 8),
            const Text(
              'No signal here. Emergency calls to 112 may still get through on another network.',
              style: TextStyle(color: Color(0xFFFF8A80), fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  // ── Map buttons ───────────────────────────────────────────────────────────

  Widget _mapActions(Session session, LatLng here, int? speed) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedSwitcher(
                duration: Motion.of(context, Motion.standard),
                transitionBuilder: (c, a) => FadeTransition(
                  opacity: a,
                  child: SizeTransition(
                    sizeFactor: a,
                    axisAlignment: 1,
                    child: c,
                  ),
                ),
                child: _following
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _RecenterPill(
                          onTap: () => _recenter(session, here),
                        ),
                      ),
              ),
              if (speed != null) _SpeedBubble(speed: speed),
            ],
          ),
          const Spacer(),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _NightFab(
                icon: PhosphorIconsRegular.path,
                tooltip: 'Show full route',
                onTap: () => _overview(session),
              ),
              const SizedBox(height: 10),
              _NightFab(
                icon: session.voiceOn
                    ? PhosphorIconsFill.speakerHigh
                    : PhosphorIconsRegular.speakerSlash,
                tooltip: session.voiceOn ? 'Mute voice' : 'Turn on voice',
                onTap: () async {
                  ref
                      .read(sessionProvider.notifier)
                      .update((s) => s.copyWith(voiceOn: !s.voiceOn));
                  if (!session.voiceOn) await _maybeSpeak();
                },
              ),
              const SizedBox(height: 10),
              _NightFab(
                icon: PhosphorIconsRegular.plus,
                tooltip: 'Zoom in',
                onTap: () {
                  setState(() => _following = false);
                  final center = _map.center;
                  if (center == null) return;
                  _map.moveTo(
                    center,
                    ((_map.zoom ?? _driveZoom) + 1).clamp(2, 18).toDouble(),
                    duration: Motion.of(context, Motion.standard),
                    pitch: _map.pitch,
                    bearing: _map.bearing,
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Bottom bar ────────────────────────────────────────────────────────────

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
      decoration: const BoxDecoration(
        color: NavPalette.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 20,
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
              color: NavPalette.raised,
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
                    backgroundColor: NavPalette.raised,
                    foregroundColor: NavPalette.text,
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
                        _offRoute ? '—' : formatDuration(remainingMin),
                        style: TextStyle(
                          color: gap == null
                              ? NavPalette.good
                              : NavPalette.warning,
                          fontSize: veryCompact ? 22 : 26,
                          fontWeight: FontWeight.w700,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _offRoute
                            ? 'Waiting for new route'
                            : '${remainKm.toStringAsFixed(remainKm < 10 ? 1 : 0)} km · ${eta.format(context)}',
                        style: const TextStyle(
                          color: NavPalette.muted,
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
                    backgroundColor: NavPalette.raised,
                    foregroundColor: NavPalette.text,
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
                      maxHeight: veryCompact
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
                      backgroundColor: NavPalette.route,
                      foregroundColor: NavPalette.night,
                    ),
                    onPressed: () {
                      _play(!_playing);
                      setState(() {});
                    },
                    icon: Icon(
                      _playing
                          ? PhosphorIconsFill.pause
                          : PhosphorIconsFill.car,
                    ),
                    label: Text(
                      _playing ? 'Pause simulation' : 'Simulate drive',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  tooltip: 'More test options',
                  color: NavPalette.raised,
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
                  icon: const Icon(
                    PhosphorIconsBold.dotsThree,
                    color: NavPalette.text,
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
          const Text(
            'Route connectivity',
            style: TextStyle(
              color: NavPalette.route,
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
                palette: SignalPalette.dark,
              ),
            ),
          ),
          if (gap != null) ...[
            const SizedBox(height: 8),
            Text(
              '${gap.label} · ${gap.km.toStringAsFixed(0)} km · ${formatDuration(gap.min)}',
              style: const TextStyle(color: NavPalette.text),
            ),
          ],
          if (recovery != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(
                  PhosphorIconsRegular.wifiHigh,
                  size: 18,
                  color: NavPalette.good,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${recovery.name} · ${(distance(here, recovery.point) / 1000).toStringAsFixed(1)} km · ${recovery.subtitle}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: NavPalette.text),
                  ),
                ),
              ],
            ),
          ],
          if (session.deviated) ...[
            const SizedBox(height: 8),
            const Text(
              'You left the selected route. The Nagarjuna Sagar alternative adds time and keeps more recovery towns.',
              style: TextStyle(color: NavPalette.muted),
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
    final pal = SignalPalette.dark;
    final slices = splitByWeight(
      session.route.points,
      session.route.segments.map((s) => s.km).toList(),
    );
    bool low(int i) =>
        _isLow(session.route.segments[i].levelFor(session.operatorFilter));
    return AppMap(
      controller: _map,
      onReady: () => _intro(session, here),
      initialCenter: here,
      initialZoom: 9,
      // The night map: deep navy, like Maps once you press Start.
      look: MapLook.dark,
      attributionPadding: const EdgeInsets.fromLTRB(8, 0, 0, 92),
      onUserMove: () {
        _map.stop();
        if (_following) setState(() => _following = false);
      },
      lines: [
        for (final pts in slices)
          MapLine(points: pts, color: NavPalette.routeCasing, width: 13),
        for (var i = 0; i < slices.length; i++)
          MapLine(
            points: slices[i],
            color: low(i) ? NavPalette.warning : NavPalette.route,
            width: 7,
            dashed: low(i),
          ),
      ],
      markers: [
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
            size: const Size(52, 52),
            child: Semantics(label: 'Your position', child: const _NavPuck()),
          ),
      ],
    );
  }

  bool _isLow(String level) => level == 'none' || level == 'weak';
}

class _NavPuck extends StatelessWidget {
  const _NavPuck();

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 50,
          height: 50,
          decoration: BoxDecoration(
            color: NavPalette.route.withValues(alpha: 0.18),
            shape: BoxShape.circle,
          ),
        ),
        Container(
          width: 34,
          height: 34,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 8)],
          ),
          child: const Icon(
            PhosphorIconsFill.navigationArrow,
            color: NavPalette.instruction,
            size: 22,
          ),
        ),
      ],
    );
  }
}

class _NightFab extends StatelessWidget {
  const _NightFab({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: NavPalette.surface.withValues(alpha: 0.95),
        shape: const CircleBorder(),
        elevation: 4,
        shadowColor: Colors.black,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(icon, color: NavPalette.text, size: 21),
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
      color: NavPalette.raised,
      shape: const StadiumBorder(),
      elevation: 4,
      shadowColor: Colors.black,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.fromLTRB(14, 11, 18, 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                PhosphorIconsFill.navigationArrow,
                size: 17,
                color: NavPalette.route,
              ),
              SizedBox(width: 8),
              Text(
                'Re-center',
                style: TextStyle(
                  color: NavPalette.text,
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
        color: NavPalette.surface.withValues(alpha: 0.95),
        shape: BoxShape.circle,
        border: Border.all(color: NavPalette.raised, width: 2),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$speed',
            style: const TextStyle(
              color: NavPalette.text,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.1,
            ),
          ),
          const Text(
            'km/h',
            style: TextStyle(color: NavPalette.muted, fontSize: 10, height: 1),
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
        ..color = NavPalette.raised
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );

    var left = 0.0;
    for (final segment in segments) {
      final width = size.width * segment.km / totalKm;
      final level = segment.levelFor(operator);
      if (level == 'none' || level == 'weak') {
        final dot = Paint()..color = NavPalette.warning;
        for (var x = left + 2.5; x < left + width; x += 8) {
          canvas.drawCircle(Offset(x, centerY), 2.2, dot);
        }
      } else {
        canvas.drawLine(
          Offset(left, centerY),
          Offset(left + width, centerY),
          Paint()
            ..color = palette.level(level)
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
      Paint()..color = NavPalette.instruction,
    );
  }

  @override
  bool shouldRepaint(_RouteCoveragePainter old) =>
      old.segments != segments ||
      old.operator != operator ||
      old.progress != progress ||
      old.palette != palette;
}
