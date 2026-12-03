// The one map widget the app uses, drawn by MapLibre.
//
// Screens describe what goes on the map (lines, areas, pins) with the small
// types below and drive the camera through [AppMapController]. Pins are
// ordinary Flutter widgets that MapLibre keeps glued to their spot every
// frame, so they animate, take taps and read out to screen readers like any
// other widget.
//
// Tiles: a trip map saved on the phone when it covers the view, otherwise the
// world map online (see map_style.dart).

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
  });

  /// Keeps the pin's state (running animations, focus) when pins before it
  /// in the list come and go. Give every pin that can appear or vanish one.
  final Key? key;

  final LatLng point;
  final Size size;
  final Widget child;

  /// Which point of the widget sits on [point]: [Alignment.bottomCenter] for
  /// a pin whose tip marks the spot.
  final Alignment alignment;
}

/// MapLibre counts zoom on 512-pixel tiles, so its zoom 12 shows what
/// Google Maps and OpenStreetMap call zoom 13. The app speaks the usual
/// (256-pixel) zoom everywhere; only the MapLibre calls convert.
const _mlZoomOffset = 1.0;

/// Moves the map's camera. Create one per screen, hand it to [AppMap].
///
/// Zoom levels are the usual web-map ones (13 is a town, 16 a street), the
/// same numbers the app used before MapLibre.
class AppMapController {
  _Camera? _camera;
  LatLng? _lastCenter;
  double? _lastZoom;

  bool get isReady => _camera != null;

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
    this.onUserMove,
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

  /// The user started dragging, pinching or flinging the map.
  final VoidCallback? onUserMove;

  /// The camera can move: called once when the map is on screen.
  final VoidCallback? onReady;

  /// False for small previews that only show a route.
  final bool interactive;

  /// Where the "© OpenStreetMap" credit sits (bottom left).
  final EdgeInsets attributionPadding;

  /// Draw a plain stand-in instead of MapLibre. Widget tests set this: there
  /// is no map engine in the test environment. Pins still lay out at their
  /// spots, so tests can find and tap them.
  static bool debugUseStandIn = false;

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
      // Start on the world map straight away; a trip map on the phone takes
      // over once the saved maps are read, and whenever one is saved.
      _restyle(
        mapTilesUrl.isEmpty
            ? const MapTiles.developmentOnly()
            : const MapTiles.vector(mapTilesUrl),
      );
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
    final style = buildMapStyle(widget.look, tiles);
    // Swapping the style blanks the map for a moment, so it only happens when
    // the tiles or the look really change.
    if (_tiles == null) {
      _tiles = tiles;
      _styleLook = widget.look;
      _style = style;
    } else {
      style.then((_) {
        if (!mounted) return;
        setState(() {
          _tiles = tiles;
          _styleLook = widget.look;
          _style = style;
        });
      }, onError: (_) {});
    }
  }

  void _handleTap(LatLng point, Offset screen) {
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
        map,
        Positioned(
          left: widget.attributionPadding.left,
          bottom: widget.attributionPadding.bottom,
          child: IgnorePointer(
            child: Text(
              _tiles is DevelopmentTiles
                  ? '© OpenStreetMap contributors'
                  : mapAttribution,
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
        for (final l in widget.lines)
          if (l.points.length >= 2)
            ml.PolylineLayer(
              polylines: [
                ml.Feature(
                  geometry: ml.LineString.from([
                    for (final p in l.points) _geo(p),
                  ]),
                ),
              ],
              color: ml.Expression.literal(l.color),
              width: ml.Expression.literal(l.width),
              dashArray: l.dashed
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
  final VoidCallback onChange;

  @override
  bool get isAnimating => false;

  static Offset _world(LatLng p, double zoom) {
    final scale = 256 * math.pow(2, zoom).toDouble();
    final x = (p.longitude + 180) / 360 * scale;
    final lat = p.latitude.clamp(-85.0, 85.0) * math.pi / 180;
    final y =
        (1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * scale;
    return Offset(x, y);
  }

  static LatLng _unworld(Offset o, double zoom) {
    final scale = 256 * math.pow(2, zoom).toDouble();
    final lon = o.dx / scale * 360 - 180;
    final n = math.pi - 2 * math.pi * o.dy / scale;
    final lat = 180 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n)));
    return LatLng(lat, lon);
  }

  @override
  List<Offset> toScreen(List<LatLng> points) {
    final c = _world(center, zoom);
    return [
      for (final p in points)
        _world(p, zoom) - c + Offset(size.width / 2, size.height / 2),
    ];
  }

  LatLng toLatLng(Offset screen) => _unworld(
    _world(center, zoom) + screen - Offset(size.width / 2, size.height / 2),
    zoom,
  );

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
    return moveTo(mid, z, duration: duration, curve: Curves.linear);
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
  });

  final AppMapController controller;
  final LatLng initialCenter;
  final double initialZoom;
  final Color background;
  final List<MapMarker> markers;
  final void Function(LatLng, Offset) onTap;
  final void Function(LatLng)? onLongPress;
  final VoidCallback? onReady;

  @override
  State<_StandInMap> createState() => _StandInMapState();
}

class _StandInMapState extends State<_StandInMap> {
  late final _StandInCamera _camera = _StandInCamera(
    widget.controller._lastCenter ?? widget.initialCenter,
    widget.controller._lastZoom ?? widget.initialZoom,
    () {
      if (mounted) setState(() {});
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
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (var i = 0; i < markers.length; i++)
          Positioned(
            key: markers[i].key,
            left:
                offsets[i].dx -
                markers[i].size.width / 2 * (markers[i].alignment.x + 1),
            top:
                offsets[i].dy -
                markers[i].size.height / 2 * (markers[i].alignment.y + 1),
            width: markers[i].size.width,
            height: markers[i].size.height,
            child: markers[i].child,
          ),
      ],
    );
  }
}
