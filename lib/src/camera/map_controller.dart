import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show EdgeInsets;

import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../layers/vector_tile_layer.dart';
import '../tiles/tile_source.dart';
import 'camera_bounds.dart';
import 'map_camera.dart';
import 'map_globe.dart';
import 'map_viewport.dart';

/// How the camera follows the location of the user (see
/// `UserLocationLayer`).
enum MapFollowMode {
  /// The camera stays where the user puts it.
  none,

  /// The camera keeps the location in the middle of the view.
  position,

  /// The camera keeps the location in the middle and turns the map so that
  /// the user's heading points up.
  heading,
}

/// Moves a `GpuMap` and reports where it is looking.
///
/// Create one, hand it to the map, and call it from anywhere:
///
/// ```dart
/// final controller = MapController();
///
/// GpuMap(controller: controller);
///
/// controller.flyTo(center: const LatLng(48.8584, 2.2945), zoom: 16);
/// ```
///
/// It is a [ChangeNotifier]: listeners are called whenever [camera] changes,
/// including during gestures and animations.
class MapController extends ChangeNotifier {
  /// Creates a controller looking at [camera] (the whole world by default).
  MapController({
    MapCamera camera = const MapCamera(center: LatLng(20, 0), zoom: 1),
  }) : _camera = camera;

  MapCamera _camera;
  Size? _size;
  ViewportTerrain? _terrain;
  MapProjection _projection = MapProjection.globe;
  double _minZoom = 0;
  double _maxZoom = 22;
  double _maxPitch = 60;
  double _hazeStart = 5;
  double _hazeEnd = 9;
  EdgeInsets _padding = EdgeInsets.zero;

  MapViewport _view(MapCamera camera, Size size) => MapViewport(
    camera,
    size,
    terrain: _terrain,
    projection: _projection,
    hazeStart: _hazeStart,
    hazeEnd: _hazeEnd,
    padding: _padding,
  );

  _CameraAnimation? _animation;
  Offset _fling = Offset.zero;
  double? _zoomTarget;
  Offset? _zoomFocal;

  /// Where the map is looking right now.
  MapCamera get camera => _camera;

  final StreamController<MapEvent> _events =
      StreamController<MapEvent>.broadcast();

  /// What happens while the map loads: layers that are ready, views that
  /// are completely drawn, downloads that failed. See [MapEvent].
  ///
  /// A broadcast stream: any number of listeners, each hears what happens
  /// after it started listening. It ends when the controller is disposed.
  ///
  /// ```dart
  /// await controller.events.firstWhere((e) => e is MapRendered);
  /// ```
  Stream<MapEvent> get events => _events.stream;

  /// Called by the map and its layers to report [event].
  @internal
  void emit(MapEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  /// The part of the map that the app covers, in logical pixels: a sheet
  /// at the bottom, a panel at the side. The camera center is drawn in the
  /// middle of what is left free, and every camera move, [fitBounds] and
  /// the zoom without a focal point work there.
  ///
  /// Setting it moves the picture at once; [animateTo] and [flyTo] take a
  /// `padding` to move it along with the camera, for a sheet that slides
  /// open.
  ///
  /// The limits of the camera ([bounds], the edges of the world) count
  /// the whole map, the covered part too.
  EdgeInsets get padding => _padding;

  set padding(EdgeInsets value) {
    if (value == _padding) return;
    _padding = value;
    // The view lies elsewhere around the camera center now: keep it in.
    _camera = _clamp(_camera);
    notifyListeners();
  }

  // Feature states by tile source.
  final Map<TileSource, _FeatureStates> _states = {};

  /// Called when a feature state changes, so that the map draws again.
  @internal
  final ChangeNotifier featureStatesChanged = ChangeNotifier();

  TileSource _sourceOf(MapLayer layer) => switch (layer) {
    final VectorTileLayer vector => vector.effectiveStyle.source,
    _ => throw ArgumentError.value(
      layer,
      'layer',
      'has no features with states: only vector layers have them',
    ),
  };

  /// Sets values of the feature state of feature [id] of [layer]: flags or
  /// values the style can depend on through `Filter.state`, such as
  /// `{'hover': true}` or `{'selected': true}`. They are added to what the
  /// feature has; a value of null removes its key.
  ///
  /// A feature is named by its [id] in the tiles: `MapFeatureHit.stateId`
  /// of a tap or a hover. A state belongs to the tile source of the layer,
  /// so every layer of that source sees it; with [sourceLayer] it applies
  /// only to features of that layer of the tiles.
  ///
  /// Only the tiles that hold the feature are built again, from the data
  /// in memory: nothing is downloaded.
  ///
  /// ```dart
  /// VectorTileLayer(
  ///   style: style, // with a FillStyle(filter: Filter.state('hover'), ...)
  ///   onHover: (hit) {
  ///     if (hovered != null) controller.setFeatureState(layer, hovered!, {'hover': null});
  ///     hovered = hit?.stateId;
  ///     if (hovered != null) controller.setFeatureState(layer, hovered!, {'hover': true});
  ///   },
  /// )
  /// ```
  void setFeatureState(
    MapLayer layer,
    int id,
    Map<String, Object?> state, {
    String? sourceLayer,
  }) {
    final states = _states.putIfAbsent(_sourceOf(layer), _FeatureStates.new);
    final key = (sourceLayer, id);
    final merged = {...?states.byFeature[key], ...state}
      ..removeWhere((_, value) => value == null);
    if (merged.isEmpty) {
      states.byFeature.remove(key);
    } else {
      states.byFeature[key] = merged;
    }
    states.changed(id);
    featureStatesChanged.notifyListeners();
  }

  /// Removes feature states of [layer]'s source: the value [key], or all
  /// values without [key]; of feature [id], or of every feature without
  /// [id]; of the states kept for [sourceLayer], or of those of every
  /// source layer without it.
  ///
  /// ```dart
  /// controller.removeFeatureState(layer, key: 'hover');  // nothing hovered
  /// controller.removeFeatureState(layer, id: 7);         // all of feature 7
  /// controller.removeFeatureState(layer);                // everything
  /// ```
  void removeFeatureState(
    MapLayer layer, {
    int? id,
    String? key,
    String? sourceLayer,
  }) {
    final states = _states[_sourceOf(layer)];
    if (states == null) return;
    final changed = <int>{};
    for (final entry in states.byFeature.entries.toList()) {
      final (layerName, featureId) = entry.key;
      if (id != null && featureId != id) continue;
      if (sourceLayer != null && layerName != sourceLayer) continue;
      if (key == null) {
        states.byFeature.remove(entry.key);
      } else {
        if (!entry.value.containsKey(key)) continue;
        final rest = {...entry.value}..remove(key);
        if (rest.isEmpty) {
          states.byFeature.remove(entry.key);
        } else {
          states.byFeature[entry.key] = rest;
        }
      }
      changed.add(featureId);
    }
    if (changed.isEmpty) return;
    changed.forEach(states.changed);
    featureStatesChanged.notifyListeners();
  }

  /// The feature state of feature [id] of [layer] (of [sourceLayer] only,
  /// when given): empty when it has none.
  Map<String, Object?> featureState(
    MapLayer layer,
    int id, {
    String? sourceLayer,
  }) => Map.unmodifiable(
    _states[_sourceOf(layer)]?.byFeature[(sourceLayer, id)] ?? const {},
  );

  /// How often the feature states of [source] changed.
  @internal
  int featureStateVersion(TileSource source) => _states[source]?.version ?? 0;

  /// The features of [source] whose states changed after [version]; null
  /// when that is too long ago to tell, which means all.
  @internal
  Set<int>? featureStatesChangedSince(TileSource source, int version) {
    final states = _states[source];
    return states == null ? const {} : states.changedSince(version);
  }

  /// The feature states of [source], for building its tiles.
  @internal
  Map<(String?, int), Map<String, Object?>> statesOf(TileSource source) =>
      Map.of(_states[source]?.byFeature ?? const {});

  MapFollowMode _followMode = MapFollowMode.none;

  /// Whether the camera follows the location of the user that a
  /// `UserLocationLayer` of the map shows. A drag of the map ends it;
  /// zooming keeps it, around the location; turning the map ends
  /// [MapFollowMode.heading] and keeps following the position.
  MapFollowMode get followMode => _followMode;

  set followMode(MapFollowMode value) {
    if (value == _followMode) return;
    _followMode = value;
    notifyListeners();
  }

  /// Called by the layer of the user's location while the camera follows
  /// it: moves the center to [center] and, in [MapFollowMode.heading],
  /// turns the map to [heading]. Zoom, tilt and running zooms stay.
  @internal
  void follow(LatLng center, {double? heading}) {
    if (_followMode == MapFollowMode.none) return;
    _set(
      _camera.copyWith(
        center: center,
        bearing: _followMode == MapFollowMode.heading ? heading : null,
      ),
    );
  }

  /// The size of the attached map in logical pixels, or null while the
  /// controller is not attached to a laid-out map.
  Size? get size => _size;

  /// The current view with its coordinate conversions, or null while the
  /// controller is not attached to a laid-out map.
  MapViewport? get viewport {
    final size = _size;
    return size == null ? null : _view(_camera, size);
  }

  /// Whether a camera animation or gesture momentum is running.
  bool get isAnimating =>
      _animation != null || _fling != Offset.zero || _zoomTarget != null;

  /// The lowest zoom gestures and camera moves can reach.
  double get minZoom => _minZoom;

  /// The highest zoom gestures and camera moves can reach.
  double get maxZoom => _maxZoom;

  /// The steepest tilt gestures and camera moves can reach, in degrees.
  double get maxPitch => _maxPitch;

  /// Jumps to [camera] without animating.
  void jumpTo(MapCamera camera) {
    _leaveFollowing(camera.center, camera.bearing);
    stop();
    _set(camera);
  }

  // A camera move from code that goes to another place ends following the
  // user's location, and one that turns the map ends turning with the
  // heading: the app asked for that view.
  void _leaveFollowing(LatLng? center, double? bearing) {
    if (_followMode == MapFollowMode.none) return;
    if (center != null && center != _camera.center) {
      followMode = MapFollowMode.none;
    } else if (bearing != null &&
        bearing != _camera.bearing &&
        _followMode == MapFollowMode.heading) {
      followMode = MapFollowMode.position;
    }
  }

  /// Jumps to a camera that differs from the current one in the given
  /// fields.
  void moveTo({LatLng? center, double? zoom, double? bearing, double? pitch}) {
    jumpTo(
      _camera.copyWith(
        center: center,
        zoom: zoom,
        bearing: bearing,
        pitch: pitch,
      ),
    );
  }

  /// Glides to a camera that differs from the current one in the given
  /// fields, and to [padding] when it is given. The future completes when
  /// the animation ends or is interrupted.
  Future<void> animateTo({
    LatLng? center,
    double? zoom,
    double? bearing,
    double? pitch,
    EdgeInsets? padding,
    Duration duration = const Duration(milliseconds: 600),
    Curve curve = Curves.easeInOutCubic,
  }) {
    _leaveFollowing(center, bearing);
    final from = _camera;
    // Kept in with the padding it arrives with.
    final to = _clamp(
      from.copyWith(center: center, zoom: zoom, bearing: bearing, pitch: pitch),
      padding,
    );
    final a = WebMercator.project(from.center);
    final b = WebMercator.project(to.center);
    var dx = b.x - a.x;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    final rest = MapCamera.lerp;
    return _start(duration, (t) {
      final e = curve.transform(t);
      return rest(from, to, e).copyWith(
        center: WebMercator.unproject(a.x + dx * e, a.y + (b.y - a.y) * e),
      );
    }, padding: _paddingTo(padding, curve));
  }

  // How the padding moves during an animation toward [target], or null when
  // it stays.
  EdgeInsets Function(double t)? _paddingTo(EdgeInsets? target, Curve curve) {
    if (target == null || target == _padding) return null;
    final from = _padding;
    return (t) => EdgeInsets.lerp(from, target, curve.transform(t))!;
  }

  /// Flies to a camera that differs from the current one in the given
  /// fields, zooming out on the way when the destination is far, so the
  /// journey stays readable.
  ///
  /// The duration follows from the distance unless [duration] is given.
  /// [padding], when given, is reached on the way.
  Future<void> flyTo({
    LatLng? center,
    double? zoom,
    double? bearing,
    double? pitch,
    EdgeInsets? padding,
    Duration? duration,
    Curve curve = Curves.easeInOut,
  }) {
    _leaveFollowing(center, bearing);
    final from = _camera;
    final to = _clamp(
      from.copyWith(center: center, zoom: zoom, bearing: bearing, pitch: pitch),
      padding,
    );
    final size = _size ?? const Size(800, 600);
    final a = WebMercator.project(from.center);
    final b = WebMercator.project(to.center);
    var dx = b.x - a.x;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    final dy = b.y - a.y;

    // The smooth zoom-and-pan path of van Wijk and Nuij (2003), in pixels at
    // the starting zoom.
    const rho = 1.42;
    const rho2 = rho * rho;
    final pixelsPerUnit =
        1 / (WebMercator.unitsPerPixel(from.zoom) / WebMercator.worldSize);
    final w0 = math.max(size.width, size.height);
    final w1 = w0 / math.pow(2, to.zoom - from.zoom);
    final u1 = math.sqrt(dx * dx + dy * dy) * pixelsPerUnit;

    double r(double b) => math.log(-b + math.sqrt(b * b + 1));
    double cosh(double x) => (math.exp(x) + math.exp(-x)) / 2;
    double sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;
    double tanh(double x) => sinh(x) / cosh(x);

    final double length;
    final double Function(double s) width;
    final double Function(double s) along;
    if (u1 < 1e-6) {
      final direction = w1 < w0 ? -1.0 : 1.0;
      length = (math.log(w1 / w0)).abs() / rho;
      width = (s) => w0 * math.exp(direction * rho * s);
      along = (s) => 0;
    } else {
      final b0 =
          (w1 * w1 - w0 * w0 + rho2 * rho2 * u1 * u1) / (2 * w0 * rho2 * u1);
      final b1 =
          (w1 * w1 - w0 * w0 - rho2 * rho2 * u1 * u1) / (2 * w1 * rho2 * u1);
      final r0 = r(b0);
      final r1 = r(b1);
      length = (r1 - r0) / rho;
      width = (s) => w0 * cosh(r0) / cosh(r0 + rho * s);
      along = (s) =>
          w0 * (cosh(r0) * tanh(r0 + rho * s) - sinh(r0)) / rho2 / u1;
    }
    if (!length.isFinite || length < 1e-6) {
      return animateTo(
        center: to.center,
        zoom: to.zoom,
        bearing: to.bearing,
        pitch: to.pitch,
        padding: padding,
        duration: duration ?? const Duration(milliseconds: 400),
      );
    }
    final time =
        duration ??
        Duration(
          milliseconds: (length / 1.2 * 1000).clamp(500.0, 6000.0).round(),
        );
    return _start(time, (t) {
      if (t >= 1) return to;
      final e = curve.transform(t);
      final s = e * length;
      final u = along(s);
      final turn = MapCamera.lerp(from, to, e);
      return MapCamera(
        center: WebMercator.unproject(a.x + dx * u, a.y + dy * u),
        zoom: from.zoom + math.log(w0 / width(s)) / math.ln2,
        bearing: turn.bearing,
        pitch: turn.pitch,
      );
    }, padding: _paddingTo(padding, curve));
  }

  /// Shows all of [bounds], leaving [padding] logical pixels free at the
  /// edges of what the controller's own [MapController.padding] leaves
  /// free. Animates unless [duration] is [Duration.zero].
  ///
  /// Does nothing until the map has been laid out.
  Future<void> fitBounds(
    LatLngBounds bounds, {
    EdgeInsets padding = const EdgeInsets.all(40),
    Duration duration = const Duration(milliseconds: 800),
  }) {
    final size = _size;
    if (size == null) return Future.value();
    final sw = WebMercator.project(bounds.southwest);
    final ne = WebMercator.project(bounds.northeast);
    var spanX = ne.x - sw.x;
    if (spanX < 0) spanX += 1;
    final spanY = (sw.y - ne.y).abs();
    final free = _padding + padding;
    final width = math.max(size.width - free.horizontal, 1.0);
    final height = math.max(size.height - free.vertical, 1.0);
    final zoomX = math.log(width / (spanX * WebMercator.tileSize)) / math.ln2;
    final zoomY = math.log(height / (spanY * WebMercator.tileSize)) / math.ln2;
    var zoom = math.min(zoomX, zoomY);
    if (!zoom.isFinite) zoom = _camera.zoom;
    zoom = zoom.clamp(_minZoom, math.max(_minZoom, math.min(_maxZoom, 18.0)));
    // Shift the center so the bounds sit in the middle of the padded area.
    // The camera center is already drawn in the middle of what the
    // controller's padding leaves free; only [padding] moves it from there.
    final scale = WebMercator.tileSize * math.pow(2, zoom);
    final centerX =
        sw.x + spanX / 2 - (padding.left - padding.right) / 2 / scale;
    final centerY =
        (sw.y + ne.y) / 2 - (padding.top - padding.bottom) / 2 / scale;
    final target = MapCamera(
      center: WebMercator.unproject(centerX, centerY),
      zoom: zoom,
    );
    if (duration == Duration.zero) {
      jumpTo(target);
      return Future.value();
    }
    return flyTo(
      center: target.center,
      zoom: target.zoom,
      bearing: 0,
      pitch: 0,
      duration: duration,
    );
  }

  /// Stops any running animation and gesture momentum where it is.
  void stop() {
    _endAnimation();
    _fling = Offset.zero;
    _zoomTarget = null;
  }

  // Ends the running animation where it is. Its padding goes to where it
  // was going: a sheet that the padding follows does not stop halfway.
  void _endAnimation() {
    final animation = _animation;
    if (animation == null) return;
    _animation = null;
    if (animation.padding case final to?) padding = to(1);
    animation.completer.complete();
  }

  /// Moves the map so that the ground under screen point [from] ends up
  /// under [to], the way a finger drags it.
  void drag(Offset from, Offset to) {
    followMode = MapFollowMode.none;
    final first = viewport;
    if (first == null) return;
    // On the globe one step is not exact: the place that was grabbed is
    // brought under the pointer in a few.
    final grabbed = first.globe.isFlat ? null : first.screenToLatLng(from);
    var start = from;
    for (var step = 0; step < (grabbed == null ? 1 : 3); step++) {
      final view = step == 0 ? first : viewport!;
      if (step > 0) {
        final now = view.latLngToScreen(grabbed!);
        if (now == null || (now - to).distance < 0.5) return;
        start = now;
      }
      final a = view.screenToScene(start);
      if (a == null) return;
      // Both points on one level plane, at the height of the ground that
      // was grabbed, so that it stays under the pointer.
      final b = view.screenToScene(to, planeY: a.y);
      if (b == null) return;
      var dx = a.x - b.x;
      var dz = a.z - b.z;
      // Near the horizon a pixel spans a lot of ground; keep the map from
      // shooting away.
      final limit = view.unitsPerPixel * view.size.longestSide;
      final length = math.sqrt(dx * dx + dz * dz);
      if (length > limit) {
        dx *= limit / length;
        dz *= limit / length;
      }
      _set(
        _camera.copyWith(
          center: WebMercator.unproject(
            view.centerX + dx / WebMercator.worldSize,
            (view.centerY - dz / WebMercator.worldSize).clamp(0.0, 1.0),
          ),
        ),
      );
    }
  }

  /// Changes the zoom by [delta] levels, keeping the ground under [focal]
  /// (the center of the map by default) in place.
  void zoomBy(double delta, {Offset? focal}) {
    _around(focal, (c) => c.copyWith(zoom: c.zoom + delta));
  }

  /// Turns the map by [degrees] clockwise around [focal] (the center of the
  /// map by default).
  void rotateBy(double degrees, {Offset? focal}) {
    if (_followMode == MapFollowMode.heading) {
      followMode = MapFollowMode.position;
    }
    _around(focal, (c) => c.copyWith(bearing: c.bearing + degrees));
  }

  /// Tilts the camera by [degrees] toward the horizon.
  void pitchBy(double degrees) {
    _set(_camera.copyWith(pitch: _camera.pitch + degrees));
  }

  /// Smoothly zooms by [delta] levels around [focal], adding to a zoom that
  /// is already under way. This is what the scroll wheel does.
  void zoomSmoothlyBy(double delta, {Offset? focal}) {
    _endAnimation();
    if (reduceMotion) {
      _fling = Offset.zero;
      _zoomTarget = null;
      final zoom = (_camera.zoom + delta).clamp(_effectiveMinZoom, _maxZoom);
      zoomBy(zoom - _camera.zoom, focal: focal);
      return;
    }
    _fling = Offset.zero;
    _zoomTarget = ((_zoomTarget ?? _camera.zoom) + delta).clamp(
      _effectiveMinZoom,
      _maxZoom,
    );
    _zoomFocal = focal;
    notifyListeners();
  }

  /// Lets the map coast on from a drag that ended at [velocity] logical
  /// pixels per second.
  void fling(Offset velocity) {
    if (velocity.distance < 80) return;
    final speed = math.min(velocity.distance, 6000.0);
    _fling = velocity / velocity.distance * speed;
    notifyListeners();
  }

  /// The geographic coordinate under screen point [point] (relative to the
  /// map's top left corner), or null above the horizon or before layout.
  LatLng? screenToLatLng(Offset point) => viewport?.screenToLatLng(point);

  /// The screen position of [latLng] at [altitude] meters, relative to the
  /// map's top left corner, or null behind the camera or before layout.
  Offset? latLngToScreen(LatLng latLng, {double altitude = 0}) =>
      viewport?.latLngToScreen(latLng, altitude: altitude);

  /// The geographic bounds of the visible ground, or null before layout.
  LatLngBounds? get visibleBounds => viewport?.visibleBounds;

  // Applies [change] and then shifts the center so the ground point under
  // [focal] stays where it was.
  void _around(Offset? focal, MapCamera Function(MapCamera) change) {
    final size = _size;
    // While following, the location stays in the middle.
    if (_followMode != MapFollowMode.none) focal = null;
    if (focal == null || size == null) {
      _set(change(_camera));
      return;
    }
    final before = _view(_camera, size);
    final anchor = before.screenToScene(focal);
    // The zoom, bearing and tilt within their limits (an area can raise
    // the zoom), the center where it was: the anchor moves it from there,
    // and only then is it kept in the area and the world. A center kept in
    // first and moved by the anchor after would move twice.
    final changed = change(_camera);
    var next = _clamp(changed).copyWith(center: changed.center);
    if (anchor != null) {
      final after = _view(next, size);
      final moved = after.screenToScene(focal, planeY: anchor.y);
      if (moved != null) {
        next = next.copyWith(
          center: WebMercator.unproject(
            after.centerX + (anchor.x - moved.x) / WebMercator.worldSize,
            after.centerY - (anchor.z - moved.z) / WebMercator.worldSize,
          ),
        );
      }
    }
    _set(next);
  }

  /// The lowest zoom of this view: [minZoom], or higher where a lower zoom
  /// would show more than the height of the world, or, with
  /// [CameraBoundsMode.view], more than the area of [bounds] at the
  /// current bearing.
  @internal
  double get effectiveMinZoom => _effectiveMinZoom;

  double get _effectiveMinZoom {
    final world = _worldMinZoom;
    final bounds = _bounds, size = _size;
    if (bounds == null ||
        size == null ||
        _boundsMode != CameraBoundsMode.view) {
      return world;
    }
    final fit = CameraArea(
      bounds,
    ).fitZoom(ViewReach(size, _padding, _camera.bearing));
    return math.min(math.max(world, fit), _maxZoom);
  }

  // [minZoom], or higher where a lower zoom would show more than the
  // height of the world, but never above [maxZoom].
  double get _worldMinZoom {
    final size = _size;
    if (size == null) return _minZoom;
    // Never show more than one world's height.
    final fit = math.log(size.height / WebMercator.tileSize) / math.ln2;
    return math.min(math.max(_minZoom, fit), _maxZoom);
  }

  // [camera] within the limits: zoom, tilt, the area of [bounds] and the
  // world, for the view with [padding] (the controller's when null).
  MapCamera _clamp(MapCamera camera, [EdgeInsets? padding]) {
    padding ??= _padding;
    var zoom = camera.zoom.clamp(_worldMinZoom, _maxZoom);
    var bearing = camera.bearing % 360;
    if (bearing > 180) bearing -= 360;
    final pitch = camera.pitch.clamp(0.0, _maxPitch);
    var wrapped = camera.center.wrapped;
    final bounds = _bounds;
    final size = _size;
    if (bounds != null &&
        size != null &&
        _boundsMode == CameraBoundsMode.view) {
      // The whole view in the area, as it is when it looks straight down,
      // zoomed in as far as it takes to fit. The area lies in the world,
      // so this keeps the view in the world too.
      final area = CameraArea(bounds);
      final reach = ViewReach(size, padding, bearing);
      zoom = math.min(math.max(zoom, area.fitZoom(reach)), _maxZoom);
      final p = WebMercator.project(wrapped);
      final kept = area.keep(p.x, p.y, zoom, reach);
      // A center that needs no move is kept exactly as given, also when
      // the area lies in the copy of the world beside it.
      final stays =
          kept.y == p.y &&
          (kept.x == p.x || kept.x == p.x + 1 || kept.x == p.x - 1);
      return MapCamera(
        center: stays ? wrapped : WebMercator.unproject(kept.x, kept.y).wrapped,
        zoom: zoom,
        bearing: bearing,
        pitch: pitch,
      );
    }
    if (bounds != null) {
      final latitude = wrapped.latitude.clamp(bounds.south, bounds.north);
      final longitude = _keepLongitude(wrapped.longitude, bounds);
      if (latitude != wrapped.latitude || longitude != wrapped.longitude) {
        wrapped = LatLng(latitude, longitude).wrapped;
      }
    }
    final p = WebMercator.project(wrapped);
    var y = p.y;
    if (size != null) {
      // Keep the view inside the square world: half the height of the
      // widget north and south of its middle. With padding the middle of
      // the widget is not the camera center; [shift] is how far south of
      // it the middle lies, with the bearing.
      final perPixel = WebMercator.unitsPerPixel(zoom) / WebMercator.worldSize;
      final half = size.height / 2 * perPixel;
      final center = middleOf(size, padding);
      final b = bearing * math.pi / 180;
      final shift =
          ((size.width / 2 - center.dx) * math.sin(b) +
              (size.height / 2 - center.dy) * math.cos(b)) *
          perPixel;
      final middle = y + shift;
      if (half >= 0.5) {
        y = 0.5 - shift;
      } else if (middle < half) {
        y = half - shift;
      } else if (middle > 1 - half) {
        y = 1 - half - shift;
      }
      y = y.clamp(0.0, 1.0);
    } else {
      y = y.clamp(0.0, 1.0);
    }
    return MapCamera(
      // A center that needs no clamping is kept exactly as given, without a
      // round trip through the projection.
      center: y == p.y ? wrapped : WebMercator.unproject(p.x, y),
      zoom: zoom,
      bearing: bearing,
      pitch: pitch,
    );
  }

  // [longitude] (in -180 to 180) kept in the longitudes of [bounds]: as
  // given when it lies in them, else at the nearest edge. An area across
  // the antimeridian has its west edge east of its east edge (170 to -170)
  // or its east edge past 180 (170 to 190); one of 360 degrees or more
  // keeps no longitude out. The result may lie past 180.
  static double _keepLongitude(double longitude, LatLngBounds bounds) {
    final west = bounds.west;
    var east = bounds.east;
    if (east - west >= 360) return longitude;
    while (east < west) {
      east += 360;
    }
    double away(double value) => value < west
        ? west - value
        : value > east
        ? value - east
        : 0;
    // The copy of the longitude, a turn east or west, nearest to the area.
    var nearest = longitude;
    for (final other in [longitude + 360, longitude - 360]) {
      if (away(other) < away(nearest)) nearest = other;
    }
    if (away(nearest) == 0) return longitude;
    return nearest.clamp(west, east);
  }

  void _set(MapCamera camera) {
    final clamped = _clamp(camera);
    if (clamped == _camera) return;
    // A caller that changes the tilt asks for that tilt.
    if (clamped.pitch != _camera.pitch) _wantedPitch = clamped.pitch;
    _camera = clamped;
    notifyListeners();
  }

  /// Set by the map when the platform asks for less motion: camera moves
  /// then jump to their end.
  @internal
  bool reduceMotion = false;

  Future<void> _start(
    Duration duration,
    MapCamera Function(double t) at, {
    EdgeInsets Function(double t)? padding,
  }) {
    stop();
    if (reduceMotion) duration = Duration.zero;
    if (duration <= Duration.zero) {
      if (padding != null) this.padding = padding(1);
      _set(at(1));
      return Future.value();
    }
    final animation = _CameraAnimation(duration, at, padding);
    _animation = animation;
    notifyListeners();
    return animation.completer.future;
  }

  /// Called by the map when it is laid out, with its size and limits.
  @internal
  void attach(
    Size size, {
    required double minZoom,
    required double maxZoom,
    required double maxPitch,
    LatLngBounds? bounds,
    CameraBoundsMode boundsMode = CameraBoundsMode.view,
    double hazeStart = 5,
    double hazeEnd = 9,
  }) {
    // Where a view fades and ends does not move the camera.
    _hazeStart = hazeStart;
    _hazeEnd = hazeEnd;
    final changed =
        size != _size ||
        minZoom != _minZoom ||
        maxZoom != _maxZoom ||
        maxPitch != _maxPitch ||
        bounds != _bounds ||
        boundsMode != _boundsMode;
    if (!changed) return;
    _bounds = bounds;
    _boundsMode = boundsMode;
    _size = size;
    _minZoom = minZoom;
    _maxZoom = math.max(maxZoom, minZoom);
    _maxPitch = maxPitch.clamp(0.0, 85.0);
    final before = _camera;
    _camera = _clamp(_camera);
    // New limits moved the camera. The map is building now, which its
    // listeners must not interrupt: they hear of it right after.
    if (_camera != before) _notifyAfterBuild();
  }

  bool _notifyScheduled = false;
  bool _disposed = false;

  void _notifyAfterBuild() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  /// Called by the map when its terrain appears, changes or goes away.
  @internal
  set terrain(ViewportTerrain? value) => _terrain = value;

  /// The tilt that was asked for, by a gesture or from code. The ground can
  /// keep the camera from it for a while ([keepAboveGround]).
  double? _wantedPitch;

  /// Keeps the eye of the camera out of the ground: a camera that is tilted
  /// far stands low and well behind the place it looks at, where a slope
  /// may rise. The tilt is lowered as far as it takes, which lifts the eye
  /// over the slope and changes nothing else of the view, and it eases back
  /// to the tilt that was asked for when the ground allows it again.
  ///
  /// Called by the map before every frame; returns whether the tilt is
  /// still changing.
  @internal
  bool keepAboveGround(double deltaSeconds) {
    final terrain = _terrain;
    final size = _size;
    if (terrain == null || size == null) return false;

    bool clear(double pitch) {
      final view = _view(_camera.copyWith(pitch: pitch), size);
      // Well clear of the near plane, which lies a fiftieth of the way
      // to the center: an eye that only just clears a slope sees little
      // but that slope. (On level ground the eye is this high at a tilt
      // of 85 degrees, the steepest a map allows.)
      return view.eyeClearance >= view.distance * 0.07;
    }

    final pitch = _camera.pitch;
    final wanted = math.max(_wantedPitch ?? pitch, pitch);
    if (!clear(pitch)) {
      var lower = pitch;
      while (lower > 0 && !clear(lower)) {
        lower = math.max(0.0, lower - 0.5);
      }
      _setPitch(lower);
      return true;
    }
    if (pitch >= wanted) return false;
    // Back toward the tilt that was asked for, as far as the ground allows.
    var higher = math.min(wanted, pitch + 60 * deltaSeconds.clamp(0.0, 0.1));
    while (higher > pitch && !clear(higher)) {
      higher -= 0.5;
    }
    if (higher <= pitch + 0.01) return false;
    _setPitch(higher);
    return higher < wanted;
  }

  /// Changes the tilt without changing the tilt that was asked for.
  void _setPitch(double pitch) {
    final wanted = _wantedPitch ?? _camera.pitch;
    _set(_camera.copyWith(pitch: pitch));
    _wantedPitch = wanted;
  }

  /// Set by the map's gestures: whether fingers are moving the camera.
  /// The end of a gesture is a change for listeners: the map then draws a
  /// frame and sees that the camera rests.
  @internal
  bool get gestureActive => _gestureActive;
  @internal
  set gestureActive(bool value) {
    if (value == _gestureActive) return;
    _gestureActive = value;
    if (!value) notifyListeners();
  }

  bool _gestureActive = false;

  /// Whether the camera is moving or about to: an animation or momentum is
  /// running, or a gesture is under way.
  bool get isMoving => isAnimating || gestureActive;

  /// The area the camera is kept in, or null for the whole world; set by
  /// `GpuMap.cameraBounds`. [boundsMode] says what of the camera stays in
  /// it.
  LatLngBounds? get bounds => _bounds;
  LatLngBounds? _bounds;

  /// What of the camera [bounds] keeps inside its area: the whole view
  /// ([CameraBoundsMode.view]) or only its center; set by
  /// `GpuMap.cameraBoundsMode`.
  CameraBoundsMode get boundsMode => _boundsMode;
  CameraBoundsMode _boundsMode = CameraBoundsMode.view;

  /// Set by the map: asks its layers what lies under a point of the screen.
  @internal
  MapHit? Function(Offset point)? hitTester;

  /// Set by the map: takes a picture of it.
  @internal
  Future<ui.Image> Function({required bool withChildren, double? pixelRatio})?
  snapshotter;

  /// The map as a picture, as large as it is on the screen times
  /// [pixelRatio] (the screen's by default): everything the map draws,
  /// its labels and its credit line. With [withChildren] also the widgets
  /// over it (`GpuMap.children`: markers, popups, controls), exactly as
  /// on the screen.
  ///
  /// It is the frame on the screen now; wait for a [MapRendered] after a
  /// camera move for a picture with everything loaded:
  ///
  /// ```dart
  /// controller.jumpTo(camera);
  /// await controller.events.firstWhere((event) => event is MapRendered);
  /// final image = await controller.snapshot();
  /// final png = await image.toByteData(format: ui.ImageByteFormat.png);
  /// ```
  ///
  /// Throws a [StateError] while the map is not on the screen. Dispose the
  /// image when done with it.
  Future<ui.Image> snapshot({bool withChildren = false, double? pixelRatio}) {
    final take = snapshotter;
    if (take == null) {
      return Future.error(StateError('The map is not on the screen.'));
    }
    return take(withChildren: withChildren, pixelRatio: pixelRatio);
  }

  /// Set by the map: asks its layers what they draw in an area of the
  /// screen.
  @internal
  List<MapHit> Function(Rect area)? featureQuerier;

  /// Everything the layers draw in [area] of the screen (the whole map when
  /// left out): the features of vector maps and of the app's own data, the
  /// labels and markers that show. A feature with an id comes once per
  /// style layer that draws it; one without an id once per tile it lies
  /// in. Empty before the map is laid out.
  ///
  /// For a list beside the map of what is in view, or a box selection:
  ///
  /// ```dart
  /// final shops = controller
  ///     .renderedFeatures()
  ///     .whereType<MapFeatureHit>()
  ///     .where((hit) => hit.properties['class'] == 'shop');
  /// ```
  ///
  /// Models of 3D Tiles layers are not listed; ask [hitTest] for them.
  List<MapHit> renderedFeatures({Rect? area}) {
    final size = _size, query = featureQuerier;
    if (size == null || query == null) return const [];
    return query(area ?? Offset.zero & size);
  }

  /// What lies under screen point [point]: the nearest thing a layer of the
  /// map can tell about, such as the model of a 3D Tiles layer with the
  /// feature that was hit and its properties (a `Tiles3DHit`). Null when
  /// there is nothing there but the ground; see [screenToLatLng] for that.
  MapHit? hitTest(Offset point) => hitTester?.call(point);

  /// Called by the map with the shape it draws.
  @internal
  set projection(MapProjection value) => _projection = value;

  /// Called by the map before every frame: advances animations and gesture
  /// momentum by [deltaSeconds].
  @internal
  void tick(double deltaSeconds) {
    final dt = deltaSeconds.clamp(0.0, 0.1);
    final animation = _animation;
    if (animation != null) {
      animation.elapsed += dt;
      final t = (animation.elapsed / (animation.duration.inMicroseconds / 1e6))
          .clamp(0.0, 1.0);
      final padding = animation.padding;
      if (padding != null) this.padding = padding(t);
      _set(animation.at(t));
      if (t >= 1 && identical(_animation, animation)) {
        _animation = null;
        animation.completer.complete();
        notifyListeners();
      }
    }
    if (_fling != Offset.zero) {
      final size = _size;
      if (size == null) {
        _fling = Offset.zero;
      } else {
        final before = _camera;
        final center = _view(_camera, size).centerOnScreen;
        drag(center, center + _fling * dt);
        _fling *= math.exp(-dt * 5.5);
        // Slowed down, or stopped at the edge of the area or the world.
        // (No time has passed in the first frame after a rest: that is no
        // edge.)
        if (_fling.distance < 12 || (dt > 0 && _camera == before)) {
          _fling = Offset.zero;
          notifyListeners();
        }
      }
    }
    final target = _zoomTarget;
    if (target != null) {
      final remaining = target - _camera.zoom;
      if (remaining.abs() < 0.002) {
        zoomBy(remaining, focal: _zoomFocal);
        _zoomTarget = null;
        notifyListeners();
      } else {
        final before = _camera.zoom;
        zoomBy(remaining * (1 - math.exp(-dt * 14)), focal: _zoomFocal);
        // A limit was hit; nothing left to do. (No time has passed in the
        // first frame after a rest: that is no limit.)
        if (dt > 0 && _camera.zoom == before) {
          _zoomTarget = null;
          notifyListeners();
        }
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final animation = _animation;
    _animation = null;
    if (animation != null && !animation.completer.isCompleted) {
      animation.completer.complete();
    }
    _events.close();
    featureStatesChanged.dispose();
    super.dispose();
  }
}

class _CameraAnimation {
  _CameraAnimation(this.duration, this.at, this.padding);

  final Duration duration;
  final MapCamera Function(double t) at;
  final EdgeInsets Function(double t)? padding;
  final Completer<void> completer = Completer<void>();
  double elapsed = 0;
}

/// The feature states of one tile source, and a log of what changed.
class _FeatureStates {
  final byFeature = <(String?, int), Map<String, Object?>>{};
  int version = 0;
  final _log = <(int, int)>[];

  void changed(int id) {
    version++;
    _log.add((version, id));
    if (_log.length > 4096) _log.removeRange(0, 2048);
  }

  // Answers of this version, by the version they were asked from: every
  // tile of a layer asks, most of them from the same one.
  final _answers = <int, Set<int>?>{};
  int _answered = -1;

  Set<int>? changedSince(int since) {
    if (since >= version) return const {};
    if (_answered != version) {
      _answers.clear();
      _answered = version;
    }
    return _answers.putIfAbsent(since, () {
      if (_log.isEmpty || _log.first.$1 > since + 1) return null;
      // The log is in order: look from the end.
      final ids = <int>{};
      for (var i = _log.length - 1; i >= 0 && _log[i].$1 > since; i--) {
        ids.add(_log[i].$2);
      }
      return ids;
    });
  }
}
