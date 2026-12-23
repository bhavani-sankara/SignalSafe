// The one map widget the app uses, drawn by MapLibre.
//
// Screens describe what goes on the map (lines, areas, pins) with the small
// types below and drive the camera through [AppMapController]. Pins are
// ordinary Flutter widgets that MapLibre keeps glued to their spot every
// frame, so they animate, take taps and read out to screen readers like any
// other widget.
//
// Tiles: a trip map saved on the phone when it covers the view, otherwise the
// OpenFreeMap online (see map_style.dart).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:maplibre/maplibre.dart' as ml;

import 'map_style.dart';
import 'offline_maps.dart';

// The stock layer has butt caps. Subpixel features otherwise leave seams
// around bends. Keep dashed caps flat so gaps remain visible.
class _JoinedLine extends ml.PolylineLayer {
  const _JoinedLine({required super.polylines, super.width, super.color, super.dashArray});

  @override
  ml.LineStyleLayer createStyleLayer({required String id, required String sourceId}) =>
      ml.LineStyleLayer(
        id: id, sourceId: sourceId, color: color, width: width,
        cap: ml.Expression.literal(dashArray == null ? ml.LineCap.round : ml.LineCap.butt),
        join: const ml.Expression.literal(ml.LineJoin.round),
        dasharray: dashArray,
      );
}

/// A line on the map, such as a route.
@immutable
class MapLine {
  const MapLine({
    required this.points,
    required this.color,
    required this.width,
    this.dashed = false,
    this.tapValue,
  });

  final List<LatLng> points;
  final Color color;

  /// In logical pixels.
  final double width;

  /// Dashes, for stretches with weak or no signal.
  final bool dashed;

  /// Passed to [AppMap.onLineTap] when the line is tapped.
  final String? tapValue;

  // Group equal styles into one native layer, preserving casing and alternative order.
  static Iterable<List<MapLine>> batches(List<MapLine> lines) sync* {
    final groups=<(Color,double,bool),List<MapLine>>{};
    for(final line in lines){
      if(line.points.length<2)continue;
      if(line.tapValue!=null||line.width!=7){
        yield* groups.values;
        groups.clear();
        yield [line];
      }else{
        (groups[(line.color,line.width,line.dashed)]??=[]).add(line);
      }
    }
    yield* groups.values;
  }
}

/// A filled area, such as a known dead zone.
@immutable
class MapArea {
  const MapArea({required this.points, required this.fill, this.outline});

  final List<LatLng> points;
  final Color fill;
  final Color? outline;
}

/// A Flutter widget pinned to a spot on the map.
@immutable
class MapMarker {
  const MapMarker({
    this.key,
    required this.point,
    required this.size,
    required this.child,
    this.alignment = Alignment.center,
    this.avoidOverlap = false,
    this.routeLabel = false,
  });

  /// Keeps the pin's state (running animations, focus) when pins before it
  /// in the list come and go. Give every pin that can appear or vanish one.
  final Key? key;

  final LatLng point;
  final Size size;
  final Widget child;

  /// Remove overlapping secondary POIs, keeping the nearest results first.
  /// Route labels remain tappable and can shift vertically to clear one another.
  final bool avoidOverlap;
  final bool routeLabel;

  /// Which point of the widget sits on [point]: [Alignment.bottomCenter] for
  /// a pin whose tip marks the spot.
  final Alignment alignment;
}

/// A named thing the map itself draws: a shop, hospital or bus stop icon,
/// or a town or neighbourhood name. Comes from the map tiles, not the app.
@immutable
class MapFeature {
  const MapFeature({
    required this.name,
    required this.kind,
    required this.point,
    required this.isPlaceName,
  });

  final String name;

  /// The OpenMapTiles class: `hospital`, `fuel`, `cafe`… for a point of
  /// interest; `city`, `town`, `suburb`… for a place name.
  final String kind;

  /// Where the map draws it (the icon, or the middle of the name).
  final LatLng point;

  /// A town, village or neighbourhood name rather than a single place.
  final bool isPlaceName;
}

/// Style layers (see tool/map-style) whose labels open something on a tap.
const _poiLayers = ['poi', 'airport-label'];
const _placeLayers = [
  'place-neighbourhood',
  'place-village',
  'place-town',
  'place-city',
  'place-state',
  'place-country',
];

/// MapLibre counts zoom on 512-pixel tiles, so its zoom 12 shows what
/// Google Maps and OpenStreetMap call zoom 13. The app speaks the usual
/// (256-pixel) zoom everywhere; only the MapLibre calls convert.
const _mlZoomOffset = 1.0;

Offset _world(LatLng p, double zoom) {
  final scale = 256 * math.pow(2, zoom).toDouble();
  final x = (p.longitude + 180) / 360 * scale;
  final lat = p.latitude.clamp(-85.0, 85.0) * math.pi / 180;
  final y =
      (1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * scale;
  return Offset(x, y);
}

LatLng _unworld(Offset o, double zoom) {
  final scale = 256 * math.pow(2, zoom).toDouble();
  final lon = o.dx / scale * 360 - 180;
  final n = math.pi - 2 * math.pi * o.dy / scale;
  final lat = 180 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n)));
  return LatLng(lat, lon);
}

/// Project the road geometry once per selection, not once per drag frame.
class RouteOverview {
  RouteOverview._(this.start, this.end, this.bounds);

  factory RouteOverview({
    required LatLng origin,
    required List<LatLng> path,
    required LatLng destination,
  }) {
    final start = _world(origin, 0);
    final end = _world(destination, 0);
    var bounds = Rect.fromPoints(start, end);
    for (final point in path) {
      final p = _world(point, 0);
      bounds = bounds.expandToInclude(Rect.fromPoints(p, p));
    }
    return RouteOverview._(start, end, bounds);
  }

  final Offset start, end;
  final Rect bounds;

  Future<void> showOn(
    AppMapController map, {
    required Size size,
    required Rect viewport,
    required Duration duration,
    double? referenceHeight,
  }) {
    // The pin extends 40 px above its anchor. Only spend that extra
    // space if the destination is actually near the northern edge.
    final side = (viewport.width * .05).clamp(20.0, 36.0);
    final width = math.max(1.0, viewport.width - 2 * side);
    double scaleFor(double height) => math.min(
      math.pow(2, 17.5).toDouble(),
      math.min(width / bounds.width, math.max(1.0, height) / bounds.height),
    );
    // Pick corner clearances once at the normal sheet height. Rechecking
    // them against a moving edge would cause visible jumps mid-drag.
    final reference = referenceHeight ?? viewport.height;
    final initial = scaleFor(reference - 36);
    double top = (46 - (end.dy - bounds.top) * initial).clamp(18.0, 46.0);
    double bottom = 18;
    // Keep pins clear of the floating buttons in the two right corners.
    // A diagonal route can still use the entire width in between them.
    for (final pin in [start, end]) {
      final delta = (pin - bounds.center) * initial;
      if (viewport.center.dx + delta.dx < size.width - 78) continue;
      if (reference * .44 + delta.dy < 100) {
        top = pin == end ? 100 : 80;
      }
      if (reference * .56 - delta.dy < 76) bottom = 76;
    }
    final room = math.max(0.0, viewport.height - 48);
    if (room < top + bottom) {
      final factor = room / (top + bottom);
      top *= factor;
      bottom *= factor;
    }
    final scale = scaleFor(viewport.height - top - bottom);
    final half = bounds.height * scale / 2;
    final y = (viewport.top + viewport.height * .44).clamp(
      viewport.top + top + half,
      math.max(viewport.top + top + half, viewport.bottom - bottom - half),
    );
    final focus = Offset(viewport.center.dx, y.toDouble());
    final center = bounds.center + (size.center(Offset.zero) - focus) / scale;
    return map.moveTo(
      _unworld(center, 0),
      math.log(scale) / math.ln2,
      duration: duration,
      padding: EdgeInsets.zero,
      bearing: 0,
      pitch: 0,
    );
  }
}

/// Moves the map's camera. Create one per screen, hand it to [AppMap].
///
/// Zoom levels are the usual web-map ones (13 is a town, 16 a street), the
/// same numbers the app used before MapLibre.
class AppMapController {
  _Camera? _camera;
  LatLng? _lastCenter;
  double? _lastZoom;

  bool get isReady => _camera != null;
  final _touches = <int>{};
  bool get touching => _touches.isNotEmpty;

  /// Where the camera looks, or null before the map is on screen.
  LatLng? get center => _camera?.center ?? _lastCenter;
  double? get zoom => _camera?.zoom ?? _lastZoom;

  /// Compass direction the map faces, in degrees.
  double get bearing => _camera?.bearing ?? 0;

  /// 0 looks straight down; 60 is the steepest 3D tilt.
  double get pitch => _camera?.pitch ?? 0;

  bool get isAnimating => _camera?.isAnimating ?? false;

  /// Glides to [center] at [zoom]. A zero [duration] jumps.
  ///
  /// [padding] shifts the spot the camera centres on, for example to keep
  /// your position in the lower third during navigation.
  Future<void> moveTo(
    LatLng center,
    double zoom, {
    Duration duration = const Duration(milliseconds: 1100),
    Curve curve = Curves.easeInOutCubic,
    double? bearing,
    double? pitch,
    EdgeInsets? padding,
  }) {
    final c = _camera;
    if (c == null) {
      _lastCenter = center;
      _lastZoom = zoom;
      return Future.value();
    }
    return c.moveTo(
      center,
      zoom,
      duration: duration,
      curve: curve,
      bearing: bearing,
      pitch: pitch,
      padding: padding,
    );
  }

  /// Glides so all of [points] fit inside the area left by [padding].
  Future<void> fitPoints(
    List<LatLng> points, {
    EdgeInsets padding = const EdgeInsets.all(48),
    Duration duration = const Duration(milliseconds: 650),
    double maxZoom = 15,
    double? bearing,
    double? pitch,
  }) {
    final c = _camera;
    if (c == null || points.isEmpty) return Future.value();
    return c.fitPoints(
      points,
      padding: padding,
      duration: duration,
      maxZoom: maxZoom,
      bearing: bearing,
      pitch: pitch,
    );
  }

  /// Stops a glide, for example when the user grabs the map.
  void stop() => _camera?.stop();

  /// Where [point] is on screen, or null before the map is on screen.
  Offset? toScreen(LatLng point) => _camera?.toScreen([point]).first;

  /// The closest town or neighbourhood name the map shows around [point],
  /// such as "Gachibowli", within [radius] logical pixels. Read from the
  /// tiles on screen, so it works offline and costs no lookup. Null when
  /// no name is drawn nearby.
  Future<String?> placeNameNear(LatLng point, {double radius = 260}) async {
    final c = _camera;
    if (c == null) return null;
    final at = c.toScreen([point]).first;
    final hits = await c.features(
      Rect.fromCircle(center: at, radius: radius),
      _placeLayers.take(4).toList(),
    );
    if (hits.isEmpty) return null;
    final near = c.toScreen([for (final h in hits) h.point]);
    var best = 0;
    for (var i = 1; i < hits.length; i++) {
      if ((near[i] - at).distance < (near[best] - at).distance) best = i;
    }
    return hits[best].name;
  }
}

/// The map. See the top of this file.
class AppMap extends ConsumerStatefulWidget {
  const AppMap({
    super.key,
    required this.controller,
    required this.initialCenter,
    required this.initialZoom,
    this.initialPitch = 0,
    this.look = MapLook.light,
    this.lines = const [],
    this.areas = const [],
    this.markers = const [],
    this.onTap,
    this.onLongPress,
    this.onLineTap,
    this.onFeatureTap,
    this.onUserMove,
    this.onSettled,
    this.onBearing,
    this.onReady,
    this.interactive = true,
    this.attributionPadding = const EdgeInsets.fromLTRB(8, 0, 0, 6),
  });

  final AppMapController controller;
  final LatLng initialCenter;
  final double initialZoom;
  final double initialPitch;
  final MapLook look;
  final List<MapLine> lines;
  final List<MapArea> areas;
  final List<MapMarker> markers;

  /// A tap on the map that hit no pin and no tappable line.
  final void Function(LatLng point)? onTap;
  final void Function(LatLng point)? onLongPress;

  /// A tap within reach of a line with a [MapLine.tapValue].
  final void Function(String value)? onLineTap;

  /// A tap on a place the map draws: a shop or hospital icon, a town name.
  /// Wins over [onLineTap] and [onTap].
  final void Function(MapFeature feature)? onFeatureTap;

  /// The user started dragging, pinching or flinging the map.
  final VoidCallback? onUserMove;

  /// The camera can move: called once when the map is on screen.
  final VoidCallback? onSettled;
  final ValueChanged<double>? onBearing;
  final VoidCallback? onReady;

  /// False for small previews that only show a route.
  final bool interactive;

  /// Where the "© OpenStreetMap" credit sits (bottom left).
  final EdgeInsets attributionPadding;

  /// Draw a plain stand-in instead of MapLibre. Widget tests set this: there
  /// is no map engine in the test environment. Pins still lay out at their
  /// spots, so tests can find and tap them.
  static bool debugUseStandIn = false;

  /// Places the stand-in map "draws", so tests can tap them.
  static List<MapFeature> debugStandInFeatures = const [];

  @override
  ConsumerState<AppMap> createState() => _AppMapState();
}

class _AppMapState extends ConsumerState<AppMap> {
  List<SavedMap> _saved = const [];
  MapTiles? _tiles;
  Future<String>? _style;
  MapLook? _styleLook;

  @override
  void initState() {
    super.initState();
    if (!AppMap.debugUseStandIn) {
      // Start on the online map straight away; a trip map on the phone takes
      // over once the saved maps are read, and whenever one is saved.
      _restyle(const MapTiles.online());
      ref.listenManual(savedMapsProvider, (_, next) {
        final saved = next.value;
        if (saved == null) return; // still reading, or the folder failed
        _saved = saved;
        unawaited(_pick(widget.controller.center ?? widget.initialCenter));
      }, fireImmediately: true);
    }
  }

  @override
  void didUpdateWidget(AppMap old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) old.controller._camera = null;
    if (old.look != widget.look && _tiles != null) _restyle(_tiles!);
  }

  @override
  void dispose() {
    widget.controller._touches.clear();
    widget.controller._camera = null;
    super.dispose();
  }

  /// Bumped on every pick, so a slow check can't undo a newer one.
  int _pickRun = 0;

  Future<void> _pick(LatLng center) async {
    final run = ++_pickRun;
    final maps = ref.read(offlineMapsProvider);
    final tiles = await pickTiles(
      center: center,
      saved: _saved,
      hasDetail: maps?.hasDetailAt,
    );
    if (!mounted || run != _pickRun) return;
    if (tiles == _tiles && _styleLook == widget.look) return;
    _restyle(tiles);
  }

  void _restyle(MapTiles tiles) {
    final look = widget.look;
    final style = tiles == const MapTiles.online()
        ? onlineMapStyle(look)
        : buildMapStyle(look, tiles);
    // Swapping the style blanks the map for a moment, so it only happens when
    // the tiles or the look really change.
    if (_tiles == null) {
      _tiles = tiles;
      _styleLook = widget.look;
      _style = style;
    } else {
      style.then((_) {
        if (!mounted || look != widget.look || identical(style, _style)) return;
        setState(() {
          _tiles = tiles;
          _styleLook = widget.look;
          _style = style;
        });
      }, onError: (_) {});
    }
  }

  /// Bumped on every tap, so a slow feature lookup can't answer an old one.
  int _tapRun = 0;

  Future<void> _handleTap(LatLng point, Offset screen) async {
    final run = ++_tapRun;
    final onFeatureTap = widget.onFeatureTap;
    final camera = widget.controller._camera;
    if (onFeatureTap != null && camera != null) {
      // A finger is wide: look in a small box, and take the label nearest
      // the touch.
      final hits = await camera.features(
        Rect.fromCircle(center: screen, radius: 14),
        [..._poiLayers, ..._placeLayers],
      );
      if (!mounted || run != _tapRun) return;
      if (hits.isNotEmpty) {
        // Single places (a pharmacy) before area names (the town around it).
        final pois = hits.where((h) => !h.isPlaceName).toList();
        onFeatureTap((pois.isNotEmpty ? pois : hits).first);
        return;
      }
    }
    final onLineTap = widget.onLineTap;
    if (onLineTap != null) {
      final hit = _hitLine(screen);
      if (hit != null) {
        onLineTap(hit);
        return;
      }
    }
    widget.onTap?.call(point);
  }

  /// The tappable line closest to [screen], within a finger's reach.
  String? _hitLine(Offset screen) {
    final camera = widget.controller._camera;
    if (camera == null) return null;
    String? best;
    var bestDist = 18.0;
    for (final line in widget.lines.reversed) {
      final value = line.tapValue;
      if (value == null || line.points.length < 2) continue;
      final pts = camera.toScreen(line.points);
      for (var i = 0; i < pts.length - 1; i++) {
        final d = _distToSegment(screen, pts[i], pts[i + 1]);
        if (d < bestDist) {
          bestDist = d;
          best = value;
        }
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.look == MapLook.dark
        ? const Color(0xFF14202F)
        : const Color(0xFFF4F3F0);
    final Widget map;
    if (AppMap.debugUseStandIn) {
      map = _StandInMap(
        controller: widget.controller,
        initialCenter: widget.initialCenter,
        initialZoom: widget.initialZoom,
        background: background,
        markers: widget.markers,
        onTap: _handleTap,
        onLongPress: widget.onLongPress,
        onReady: widget.onReady,
        onBearing: widget.onBearing,
      );
    } else {
      map = FutureBuilder<String>(
        future: _style,
        builder: (context, snap) {
          final json = snap.data;
          if (json == null) return ColoredBox(color: background);
          return _maplibre(json);
        },
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: background),
        Listener(
          onPointerDown: (event) {
            final c = widget.controller;
            c._touches.add(event.pointer);
            // Stop an app glide before native gesture callbacks mark it idle.
            if (c.isAnimating) c.stop();
            if (c._touches.length == 2) widget.onUserMove?.call();
          },
          onPointerUp: _release,
          onPointerCancel: _release,
          child: map,
        ),
        Positioned(
          left: widget.attributionPadding.left,
          bottom: widget.attributionPadding.bottom,
          child: IgnorePointer(
            child: Text(
              mapAttribution,
              style: TextStyle(
                fontSize: 9.5,
                color: widget.look == MapLook.dark
                    ? Colors.white.withValues(alpha: 0.55)
                    : Colors.black.withValues(alpha: 0.5),
              ),
            ),
          ),
        ),
      ],
    );
  }

  bool _idleDuringTouch = false;
  void _release(PointerEvent event) {
    final c = widget.controller;
    c._touches.remove(event.pointer);
    if (!c.touching && _idleDuringTouch) {
      _idleDuringTouch = false;
      widget.onSettled?.call();
    }
  }

  Widget _maplibre(String styleJson) {
    final c = widget.controller;
    final start = c.center ?? widget.initialCenter;
    return ml.MapLibreMap(
      options: ml.MapOptions(
        style: ml.MapStyle.json(styleJson),
        initCamera: ml.CameraUpdate.position(
          center: _geo(start),
          zoom: (c.zoom ?? widget.initialZoom) - _mlZoomOffset,
          pitch: widget.initialPitch,
        ),
        maxZoom: 19 - _mlZoomOffset,
        gestures: widget.interactive
            ? const ml.MapGestures()
            : const ml.MapGestures.none(),
      ),
      onMapCreated: (map) {
        c._camera = _NativeCamera(map);
        widget.onReady?.call();
      },
      onClick: (e) => _handleTap(_latLng(e.point), e.screenPoint),
      onLongClick: widget.onLongPress == null
          ? null
          : (e) => widget.onLongPress!(_latLng(e.point)),
      onCameraMove: (e) => widget.onBearing?.call(e.camera.bearing.toDouble()),
      onCameraMoveStart: (e) {
        if (e.reason == ml.CameraChangeReason.gesture) {
          final camera = c._camera;
          if (camera is _NativeCamera) {
            camera._run++;
            camera._animating = false;
          }
          widget.onUserMove?.call();
        }
      },
      onIdle: (_) {
        _idleDuringTouch = c.touching;
        if (!c.touching) widget.onSettled?.call();
        final center = c.center;
        if (center != null) unawaited(_pick(center));
      },
      layers: [
        for (final a in widget.areas) ...[
          ml.PolygonLayer(
            polygons: [
              ml.Feature(
                geometry: ml.Polygon.from([
                  [for (final p in a.points) _geo(p)],
                ]),
              ),
            ],
            color: ml.Expression.literal(a.fill),
            outlineColor: ml.Expression.literal(a.outline ?? a.fill),
          ),
        ],
        for (final batch in MapLine.batches(widget.lines))
            _JoinedLine(
              polylines: [
                for(final l in batch) ml.Feature(
                  geometry: ml.LineString.from([
                    for (final p in l.points) _geo(p),
                  ]),
                ),
              ],
              color: ml.Expression.literal(batch.first.color),
              width: ml.Expression.literal(batch.first.width),
              dashArray: batch.first.dashed
                  ? const ml.Expression.literal([1.1, 1.3])
                  : null,
            ),
      ],
      children: [
        Builder(
          builder: (context) {
            final map = ml.MapController.maybeOf(context);
            // Rebuilds on every camera move, so pins stay glued to the map.
            if (map == null || ml.CameraPosition.maybeOf(context) == null) {
              return const SizedBox.shrink();
            }
            return _MarkerStack(
              markers: widget.markers,
              offsets: map.toScreenLocations([
                for (final m in widget.markers) _geo(m.point),
              ]),
            );
          },
        ),
      ],
    );
  }
}

ml.Geographic _geo(LatLng p) =>
    ml.Geographic(lon: p.longitude, lat: p.latitude);
LatLng _latLng(ml.Geographic g) => LatLng(g.lat, g.lon);

double _distToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

// ── Cameras ─────────────────────────────────────────────────────────────────

abstract class _Camera {
  LatLng get center;
  double get zoom;
  double get bearing;
  double get pitch;
  bool get isAnimating;

  Future<void> moveTo(
    LatLng center,
    double zoom, {
    required Duration duration,
    required Curve curve,
    double? bearing,
    double? pitch,
    EdgeInsets? padding,
  });

  Future<void> fitPoints(
    List<LatLng> points, {
    required EdgeInsets padding,
    required Duration duration,
    required double maxZoom,
    double? bearing,
    double? pitch,
  });

  void stop();

  List<Offset> toScreen(List<LatLng> points);

  /// Named features drawn by [layers] inside [box] (screen pixels), nearest
  /// the box's centre first, one per name.
  Future<List<MapFeature>> features(Rect box, List<String> layers);
}

class _NativeCamera implements _Camera {
  _NativeCamera(this.map);

  final ml.MapController map;
  bool _animating = false;
  int _run = 0;

  ml.CameraPosition get _pos => map.getCamera();

  @override
  LatLng get center => _latLng(_pos.center);
  @override
  double get zoom => _pos.zoom.toDouble() + _mlZoomOffset;
  @override
  double get bearing => _pos.bearing.toDouble();
  @override
  double get pitch => _pos.pitch.toDouble();
  @override
  bool get isAnimating => _animating;

  Future<void> _go(
    ml.CameraUpdate update,
    Duration duration,
    Curve curve,
  ) async {
    final run = ++_run;
    final fit = update is ml.CameraUpdateFit;
    if (duration == Duration.zero && !(kIsWeb && fit)) {
      _animating = false;
      return map.moveCamera(update);
    }
    _animating = true;
    try {
      for (var attempt = 0; ; attempt++) {
        final result = await map.animateCamera(
          update,
          animation: ml.CameraAnimation.ease(
            duration: duration == Duration.zero
                ? const Duration(milliseconds: 1)
                : duration,
            curve: curve is Cubic ? curve : Curves.easeInOutCubic,
          ),
        );
        // On the web the map is a page element, and Flutter takes it off
        // the page while another screen covers it (search, say). A fit asked
        // for in that moment can't measure the map, so MapLibre drops it.
        // Wait for the frame that shows the map again, then ask again.
        if (!kIsWeb ||
            !fit ||
            result != ml.CameraAnimationResult.cancelled ||
            run != _run ||
            attempt >= 5) {
          break;
        }
        await SchedulerBinding.instance.endOfFrame;
        if (run != _run) break;
      }
    } on Object {
      // A map that is going away can't move: nothing to do.
    } finally {
      if (run == _run) _animating = false;
    }
  }

  @override
  Future<void> moveTo(
    LatLng center,
    double zoom, {
    required Duration duration,
    required Curve curve,
    double? bearing,
    double? pitch,
    EdgeInsets? padding,
  }) => _go(
    ml.CameraUpdate.position(
      center: _geo(center),
      zoom: zoom - _mlZoomOffset,
      bearing: bearing,
      pitch: pitch,
      padding: padding,
    ),
    duration,
    curve,
  );

  @override
  Future<void> fitPoints(
    List<LatLng> points, {
    required EdgeInsets padding,
    required Duration duration,
    required double maxZoom,
    double? bearing,
    double? pitch,
  }) => _go(
    ml.CameraUpdate.points(
      [for (final p in points) _geo(p)],
      padding: padding,
      maxZoom: maxZoom - _mlZoomOffset,
      bearing: bearing ?? 0,
      pitch: pitch ?? 0,
    ),
    duration,
    Curves.easeInOutCubic,
  );

  @override
  void stop() {
    _run++;
    _animating = false;
    unawaited(map.stopCamera().catchError((_) {}));
  }

  @override
  List<Offset> toScreen(List<LatLng> points) =>
      map.toScreenLocations([for (final p in points) _geo(p)]);

  @override
  Future<List<MapFeature>> features(Rect box, List<String> layers) async {
    final List<ml.RenderedFeature> raw;
    try {
      raw = await map.queryRenderedFeatures(
        ml.QueryGeometry.rect(box),
        layerIds: layers,
      );
    } on Object {
      return const [];
    }
    final out = <MapFeature>[];
    final seen = <String>{};
    for (final f in raw) {
      final feature = _toFeature(f);
      if (feature == null || !seen.add('${feature.kind}|${feature.name}')) {
        continue;
      }
      out.add(feature);
    }
    if (out.length > 1) {
      final at = toScreen([for (final f in out) f.point]);
      final dist = {
        for (var i = 0; i < out.length; i++)
          out[i]: (at[i] - box.center).distance,
      };
      out.sort((a, b) => dist[a]!.compareTo(dist[b]!));
    }
    return out;
  }
}

/// A tile feature as a [MapFeature], or null when it has no usable name or
/// spot. Names follow the style: English, then Latin letters, then local.
MapFeature? _toFeature(ml.RenderedFeature f) {
  final p = f.properties;
  final name = [p['name:en'], p['name_en'], p['name:latin'], p['name']]
      .whereType<String>()
      .map((n) => n.trim())
      .where((n) => n.isNotEmpty)
      .firstOrNull;
  final geometry = f.geometry;
  if (name == null || geometry is! ml.Point) return null;
  final pos = geometry.position;
  return MapFeature(
    name: name,
    kind: (p['class'] ?? p['subclass'] ?? '').toString(),
    point: LatLng(pos.y, pos.x),
    isPlaceName:
        f.sourceLayer == 'place' || f.layerId?.startsWith('place-') == true,
  );
}

/// Flat Web Mercator maths, for the test stand-in.
class _StandInCamera implements _Camera {
  _StandInCamera(this.center, this.zoom, this.onChange);

  @override
  LatLng center;
  @override
  double zoom;
  @override
  double bearing = 0;
  @override
  double pitch = 0;
  Size size = Size.zero;
  EdgeInsets _padding = EdgeInsets.zero;
  Offset get _focus => _padding.deflateRect(Offset.zero & size).center;
  Offset _rotate(Offset vector, double degrees) {
    final radians = degrees * math.pi / 180;
    final cos = math.cos(radians), sin = math.sin(radians);
    return Offset(
      vector.dx * cos - vector.dy * sin,
      vector.dx * sin + vector.dy * cos,
    );
  }

  final VoidCallback onChange;

  @override
  bool get isAnimating => false;

  @override
  List<Offset> toScreen(List<LatLng> points) {
    final c = _world(center, zoom);
    return [
      for (final p in points) _rotate(_world(p, zoom) - c, -bearing) + _focus,
    ];
  }

  @override
  Future<List<MapFeature>> features(Rect box, List<String> layers) async {
    final places = layers.any((l) => l.startsWith('place-'));
    final pois = layers.any((l) => !l.startsWith('place-'));
    return [
      for (final f in AppMap.debugStandInFeatures)
        if ((f.isPlaceName ? places : pois) &&
            box.contains(toScreen([f.point]).first))
          f,
    ];
  }

  LatLng toLatLng(Offset screen) =>
      _unworld(_world(center, zoom) + _rotate(screen - _focus, bearing), zoom);

  @override
  Future<void> moveTo(
    LatLng center,
    double zoom, {
    required Duration duration,
    required Curve curve,
    double? bearing,
    double? pitch,
    EdgeInsets? padding,
  }) {
    this.center = center;
    this.zoom = zoom;
    this.bearing = bearing ?? this.bearing;
    this.pitch = pitch ?? this.pitch;
    _padding = padding ?? EdgeInsets.zero;
    onChange();
    return Future.value();
  }

  @override
  Future<void> fitPoints(
    List<LatLng> points, {
    required EdgeInsets padding,
    required Duration duration,
    required double maxZoom,
    double? bearing,
    double? pitch,
  }) {
    final lats = points.map((p) => p.latitude);
    final lngs = points.map((p) => p.longitude);
    final mid = LatLng(
      (lats.reduce(math.min) + lats.reduce(math.max)) / 2,
      (lngs.reduce(math.min) + lngs.reduce(math.max)) / 2,
    );
    var z = maxZoom;
    final w = math.max(1.0, size.width - padding.horizontal);
    final h = math.max(1.0, size.height - padding.vertical);
    while (z > 1) {
      final a = _world(LatLng(lats.reduce(math.max), lngs.reduce(math.min)), z);
      final b = _world(LatLng(lats.reduce(math.min), lngs.reduce(math.max)), z);
      if ((b.dx - a.dx).abs() <= w && (b.dy - a.dy).abs() <= h) break;
      z -= 0.25;
    }
    return moveTo(
      mid,
      z,
      duration: duration,
      curve: Curves.linear,
      padding: padding,
      bearing: bearing ?? 0,
      pitch: pitch ?? 0,
    );
  }

  @override
  void stop() {}
}

class _StandInMap extends StatefulWidget {
  const _StandInMap({
    required this.controller,
    required this.initialCenter,
    required this.initialZoom,
    required this.background,
    required this.markers,
    required this.onTap,
    required this.onLongPress,
    required this.onReady,
    required this.onBearing,
  });

  final AppMapController controller;
  final LatLng initialCenter;
  final double initialZoom;
  final Color background;
  final List<MapMarker> markers;
  final Future<void> Function(LatLng, Offset) onTap;
  final void Function(LatLng)? onLongPress;
  final VoidCallback? onReady;
  final ValueChanged<double>? onBearing;

  @override
  State<_StandInMap> createState() => _StandInMapState();
}

class _StandInMapState extends State<_StandInMap> {
  late final _StandInCamera _camera = _StandInCamera(
    widget.controller._lastCenter ?? widget.initialCenter,
    widget.controller._lastZoom ?? widget.initialZoom,
    () {
      if (!mounted) return;
      widget.onBearing?.call(widget.controller.bearing);
      setState(() {});
    },
  );

  @override
  void initState() {
    super.initState();
    widget.controller._camera = _camera;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onReady?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _camera.size = box.biggest;
        final offsets = _camera.toScreen([
          for (final m in widget.markers) m.point,
        ]);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) =>
              widget.onTap(_camera.toLatLng(d.localPosition), d.localPosition),
          onLongPressStart: widget.onLongPress == null
              ? null
              : (d) => widget.onLongPress!(_camera.toLatLng(d.localPosition)),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned.fill(child: ColoredBox(color: widget.background)),
              Positioned.fill(
                child: _MarkerStack(markers: widget.markers, offsets: offsets),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Pins laid out at their screen spots. Keyed, so a pin keeps its state when
/// others before it come and go.
class _MarkerStack extends StatelessWidget {
  const _MarkerStack({required this.markers, required this.offsets});

  final List<MapMarker> markers;
  final List<Offset> offsets;

  @override
  Widget build(BuildContext context) {
    final placed = <Rect>[];
    final positions = <int, Offset>{};
    Rect box(int i, Offset at) {
      final m = markers[i];
      if (m.routeLabel) {
        return Rect.fromCenter(center: at, width: m.size.width, height: m.size.height);
      }
      return Rect.fromCenter(
        center: at + Offset(0, m.alignment.y == 1 ? -12 : 0),
        width: 32,
        height: 32,
      );
    }

    // Lay out important pins, time labels, then the nearest secondary POIs.
    // Render in original paint order so the puck stays above everything else.
    for (var pass = 0; pass < 3; pass++) {
      for (var i = 0; i < markers.length; i++) {
        final marker = markers[i];
        final priority = marker.avoidOverlap
            ? 2
            : marker.routeLabel
            ? 1
            : 0;
        if (priority != pass) continue;
        final anchor = offsets[i];
        if (!anchor.isFinite) continue;
        var at = anchor;
        if (pass == 1) {
          // Leave the signal segments visible directly beneath each time.
          for (final dy in const [-23.0, 23.0, -65.0, 65.0, 0.0]) {
            at = anchor + Offset(0, dy);
            if (!placed.any(box(i, at).overlaps)) break;
          }
        }
        final bounds = box(i, at);
        if (pass == 2 && placed.any(bounds.overlaps)) continue;
        placed.add(bounds);
        positions[i] = at;
      }
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (var i = 0; i < markers.length; i++)
          if (positions[i] case final at?)
            Positioned(
              key: markers[i].key,
              left:
                  at.dx -
                  markers[i].size.width / 2 * (markers[i].alignment.x + 1),
              top:
                  at.dy -
                  markers[i].size.height / 2 * (markers[i].alignment.y + 1),
              width: markers[i].size.width,
              height: markers[i].size.height,
              child: markers[i].child,
            ),
      ],
    );
  }
}
