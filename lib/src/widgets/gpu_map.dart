import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kDebugMode, kIsWeb;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart' show Vector2, Vector3, Vector4;

import '../cache/map_cache.dart';
import '../camera/camera_bounds.dart';
import '../camera/map_camera.dart';
import '../camera/map_controller.dart';
import '../camera/map_globe.dart';
import '../camera/map_viewport.dart';
import '../camera/scene_camera.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../labels/label_placer.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../render/color_space.dart';
import '../render/fmat_template.dart';
import '../render/globe_parameters.dart';
import '../render/world_space.dart';
import '../layers/vector_tile_layer.dart';
import '../terrain/map_terrain.dart';
import '../terrain/terrain_provider.dart';
import '../tiles3d/cutout.dart';
import 'edge_smoothing.dart';
import 'map_attribution.dart';
import 'hover_tracker.dart';
import 'map_gestures.dart';
import 'map_marker.dart';
import 'map_sky.dart';
import 'motion_smoothing.dart';

/// An interactive map rendered with `flutter_scene`.
///
/// With no arguments it shows OpenStreetMap vector tiles of the whole world:
///
/// ```dart
/// const GpuMap()
/// ```
///
/// Usually you say where to look and what to draw:
///
/// ```dart
/// GpuMap(
///   initialCamera: const MapCamera(
///     center: LatLng(52.52, 13.405),
///     zoom: 15,
///     pitch: 50,
///   ),
///   layers: const [VectorTileLayer()],
/// )
/// ```
///
/// The map fills the space it is given. Move it from code with a
/// [MapController].
class GpuMap extends StatefulWidget {
  /// Creates a map.
  const GpuMap({
    super.key,
    this.initialCamera,
    this.controller,
    this.layers = const [VectorTileLayer()],
    this.terrain,
    this.cache,
    this.projection = MapProjection.globe,
    this.interactive = true,
    this.interactions = MapInteractions.all,
    this.cameraBounds,
    this.cameraBoundsMode = CameraBoundsMode.view,
    this.padding,
    this.semanticsLabel,
    this.minZoom = 0,
    this.maxZoom = 22,
    this.maxPitch,
    this.sky = const MapSky(),
    this.backgroundColor,
    this.spaceColor = const Color(0xFF0B1220),
    this.showAttribution = true,
    this.attributionBuilder,
    this.onTap,
    this.onLongPress,
    this.onCameraChanged,
    this.onCameraIdle,
    this.children = const [],
  });

  /// Where the map looks when it first appears. Later changes are ignored;
  /// move a live map through its [controller].
  ///
  /// When null, the map starts at the [controller]'s camera (the whole world
  /// for a new controller).
  final MapCamera? initialCamera;

  /// Moves the map from code and reports its camera. Optional: without one
  /// the map manages its own.
  final MapController? controller;

  /// What to draw, bottom layer first.
  final List<MapLayer> layers;

  /// Gives the ground real heights, so that mountains rise when the camera
  /// is tilted. Null (the default) keeps the map flat.
  final MapTerrain? terrain;

  /// The shape of the map: a globe when zoomed out (the default), or flat
  /// at every zoom.
  final MapProjection projection;

  /// Keeps what the map downloads, so that it is fast the next time and
  /// there without a connection. Every layer and the terrain use it, except
  /// layers that were given an `httpClient` of their own. See [MapCache].
  final MapCache? cache;

  /// Whether the user can pan, zoom, rotate and tilt the map.
  final bool interactive;

  /// Which gestures move the camera when the map is [interactive]: turn
  /// off rotating and tilting for a map that stays north up and flat, say.
  final MapInteractions interactions;

  /// The area the camera is kept in, by gestures and from code alike. Null
  /// (the default) is the whole world.
  ///
  /// By default the whole view stays inside, the part under [padding]
  /// too: no place outside the area shows, and the camera zooms in where
  /// the area is smaller than the view. See [cameraBoundsMode].
  final LatLngBounds? cameraBounds;

  /// What [cameraBounds] keeps inside its area.
  ///
  /// [CameraBoundsMode.view] (the default) keeps the whole view in it, as
  /// the view is when it looks straight down, turned with the bearing; a
  /// tilted view can reach past the area in the distance.
  /// [CameraBoundsMode.center] keeps only the center of the camera in it:
  /// the edges of the view then show the map around the area, and
  /// [minZoom] keeps the user from zooming out of it.
  final CameraBoundsMode cameraBoundsMode;

  /// The part of the map that the app covers, such as a bottom sheet or a
  /// side panel: the camera center is drawn in the middle of what is left
  /// free. Null leaves the [controller]'s padding as it is; to animate it
  /// with a sheet that slides, set `MapController.padding` or pass a
  /// `padding` to `MapController.animateTo` instead.
  final EdgeInsets? padding;

  /// What a screen reader says the map is; "Map" by default. It also
  /// reads the place and the zoom, and zooms with the increase and
  /// decrease actions.
  final String? semanticsLabel;

  /// The lowest zoom level the camera can reach.
  final double minZoom;

  /// The highest zoom level the camera can reach.
  final double maxZoom;

  /// The steepest tilt the camera can reach, in degrees from straight down.
  ///
  /// Left out, it is 80° on a map with a [sky] and 60° on one without:
  /// from about 72° the horizon is in view, and without a sky there is
  /// only the background color above it.
  final double? maxPitch;

  /// The sky above the horizon of a tilted map: by default one that goes
  /// with the map, a day sky over a light map and a night sky over a dark
  /// one. Null draws no sky. See [MapSky].
  final MapSky? sky;

  /// The color behind the map content. Defaults to the background of the
  /// first layer that has one (the land color of a vector style).
  final Color? backgroundColor;

  /// The color around the globe, when the map is zoomed out far enough to
  /// be one.
  final Color spaceColor;

  /// Whether to show the data credits of the layers in the bottom right
  /// corner. Most tile providers, OpenStreetMap included, require them:
  /// when you turn this off, show the credits elsewhere in your app.
  final bool showAttribution;

  /// Draws the credits of the layers instead of the map's own credit line:
  /// a widget for the map's stack (a `Positioned`), given the credits.
  /// Called also when there are none. Most tile providers, OpenStreetMap
  /// included, require their credits to be visible.
  final Widget Function(BuildContext context, List<String> credits)?
  attributionBuilder;

  /// Called when the map is tapped, with the tapped location. Null when the
  /// tap was above the horizon.
  final ValueChanged<LatLng?>? onTap;

  /// Called when the map is long-pressed, with the pressed location.
  final ValueChanged<LatLng?>? onLongPress;

  /// Called whenever the camera moves, by gesture, animation or controller.
  final ValueChanged<MapCamera>? onCameraChanged;

  /// Called when the camera has come to rest after it moved: the gesture
  /// is over, its momentum has run out, an animation has ended. The moment
  /// to load what belongs to the new view (see
  /// `MapController.visibleBounds`).
  final ValueChanged<MapCamera>? onCameraIdle;

  /// Widgets drawn over the map: [MapMarker]s pinned to places, buttons, a
  /// search field. They are laid out in a [Stack] that fills the map, so
  /// [Positioned] and [Align] work as usual.
  final List<Widget> children;

  /// The controller of the map that [context] is inside of: for widgets in
  /// [children] that follow or move the camera.
  static MapController controllerOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_GpuMapScope>();
    assert(scope != null, 'No GpuMap found above this widget.');
    return scope!.controller;
  }

  @override
  State<GpuMap> createState() => _GpuMapState();
}

class _GpuMapScope extends InheritedWidget {
  const _GpuMapScope({
    required this.controller,
    required this.size,
    required super.child,
  });

  final MapController controller;

  /// The size the map was laid out with. The controller does not notify
  /// when it learns the size (that happens while the map builds), so
  /// widgets that place themselves on the map are rebuilt through this.
  final Size size;

  @override
  bool updateShouldNotify(_GpuMapScope oldWidget) =>
      oldWidget.controller != controller || oldWidget.size != size;
}

/// The map has a sun and an even light, and no shadows or further lights.
final _sceneFeatures = SceneFeatures.define(const {});

class _GpuMapState extends State<GpuMap>
    with SingleTickerProviderStateMixin
    implements MapLayerHost {
  // Null when Flutter GPU is not available: in widget tests, or in an app
  // that has not enabled it for the platform. The map then shows its
  // background, children and gestures, but draws no layers.
  Scene? _scene;
  Object? _sceneError;
  // Without a scene nothing ticks the controller, so camera animations get
  // their own ticker.
  Ticker? _fallbackTicker;
  Duration _fallbackElapsed = Duration.zero;
  final List<MapLayerRenderer> _renderers = [];
  final List<Node> _inScene = [];
  TerrainProvider? _terrain;
  MapController? _ownController;
  Camera _sceneCamera = PerspectiveCamera();

  // The body of the globe: the land of a vector map and the caps at the
  // poles. Shown while the map is bent.
  /// What everything on the map is under, in the coordinates of the map.
  final Node _root = mapRoot();

  final Node _globeNode = Node(name: 'globe')
    ..frustumCulled = false
    ..renderOrder = -1000000
    ..visible = false;
  FmatMaterial? _globeMaterial;

  // The sky. The engine's gradient sky is the built-in one, and what a sky
  // of the app's own gives way to while the map turns into a globe.
  GradientSkySource? _gradientSky;
  Skybox? _gradientBox;
  Skybox? _customBox;
  MapSkyBuilder? _customBuilder;

  // How much of a globe the map was when the background was last painted.
  double _paintedGlobe = 0;
  Size _size = Size.zero;
  double _pixelRatio = 1;

  // The map draws only while something changes.
  bool _active = true;
  bool _frameRequested = true;
  int _idleFrames = 0;

  MapController get _controller => widget.controller ?? _ownController!;

  @override
  Scene get scene => _scene!;

  @override
  MapController get controller => _controller;

  @override
  MapTerrainSurface? get terrain => _terrain;

  @override
  http.Client? get httpClient => widget.cache?.client;

  @override
  List<MapCutout> cutoutsAbove(MapLayerRenderer renderer) => [
    for (final other in _renderers)
      if (other.order > renderer.order) ...other.cutouts,
  ];

  @override
  bool hasCuttableBelow(MapLayerRenderer renderer) => _renderers.any(
    (other) => other.order < renderer.order && other.honorsCutouts,
  );

  @override
  void initState() {
    super.initState();
    _createScene();
    if (widget.controller == null) _ownController = MapController();
    final initial = widget.initialCamera;
    if (initial != null) _controller.jumpTo(initial);
    final padding = widget.padding;
    if (padding != null) _controller.padding = padding;
    _controller
      ..addListener(_onCameraChanged)
      ..hitTester = _hitTest
      ..featureQuerier = _featuresIn
      ..snapshotter = _snapshot;
    _controller.featureStatesChanged.addListener(requestFrame);
    _syncTerrain();
    _syncLayers();
  }

  /// Creates, updates or removes the terrain to match the widget.
  void _syncTerrain() {
    final scene = _scene;
    if (scene == null) return;
    final wanted = widget.terrain;
    var terrain = _terrain;
    if (wanted == null) {
      if (terrain == null) return;
      _root.remove(terrain.node);
      terrain.dispose();
      _terrain = null;
    } else if (terrain == null) {
      terrain = _terrain = TerrainProvider(
        wanted,
        onChanged: requestFrame,
        onError: (error) {
          if (mounted) _controller.emit(MapLoadError.of(error));
        },
        httpClient: widget.cache?.client,
      );
      _root.add(terrain.node);
      terrain.load();
    } else {
      terrain.config = wanted;
    }
    _controller.terrain = _terrain;
    _controller.projection = widget.projection;
  }

  @override
  void didUpdateWidget(GpuMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      final previous = oldWidget.controller ?? _ownController!;
      previous.removeListener(_onCameraChanged);
      if (widget.controller == null) {
        _ownController = MapController(camera: previous.camera);
      } else {
        _ownController?.dispose();
        _ownController = null;
      }
      previous
        ..terrain = null
        ..hitTester = null
        ..featureQuerier = null
        ..snapshotter = null;
      previous.featureStatesChanged.removeListener(requestFrame);
      _controller
        ..addListener(_onCameraChanged)
        ..hitTester = _hitTest
        ..featureQuerier = _featuresIn
        ..snapshotter = _snapshot;
      _controller.featureStatesChanged.addListener(requestFrame);
    }
    final padding = widget.padding;
    if (padding != null &&
        (padding != oldWidget.padding ||
            oldWidget.controller != widget.controller)) {
      _controller.padding = padding;
    }
    if (oldWidget.sky != widget.sky) requestFrame();
    if (!identical(oldWidget.cache, widget.cache)) {
      // Everything that downloads starts over with the new client.
      while (_renderers.isNotEmpty) {
        _remove(_renderers.removeLast());
      }
      final terrain = _terrain;
      if (terrain != null) {
        _root.remove(terrain.node);
        terrain.dispose();
        _terrain = null;
      }
    }
    _syncTerrain();
    _syncLayers();
    requestFrame();
  }

  void _createScene() {
    final Scene scene;
    try {
      scene = Scene();
    } catch (error) {
      _sceneError = error;
      _fallbackTicker = createTicker((elapsed) {
        final delta = elapsed - _fallbackElapsed;
        _fallbackElapsed = elapsed;
        _controller.tick(delta.inMicroseconds / 1e6);
        if (!_controller.isAnimating) _fallbackTicker?.stop();
      });
      if (!_warned) {
        _warned = true;
        debugPrint(
          'flutter_gpu_map: Flutter GPU is not available, so the map draws no '
          'layers. Enable Flutter GPU for this platform (see "Setup" in the '
          'flutter_gpu_map README). This is expected in widget tests.\n$error',
        );
      }
      return;
    }
    // Map colors are authored in sRGB and must come out unchanged.
    scene.toneMapping = ToneMappingMode.linear;
    // The engine would raise the near plane to the nearest node bounds. The
    // map's materials move their vertices beyond those bounds (the globe's
    // bend, line widths, labels), and a near plane fitted while flying over
    // the globe could stay further out than the far plane. The camera's own
    // near plane already grows with its distance.
    scene.fitNearPlane = false;
    // The engine shows the last picture again while the graphics card is this
    // many pictures behind. With one, as it has on Windows, a picture that
    // takes a little longer than the display shows the last one costs a whole
    // turn of the display, and the card waits for work.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      scene.maxGpuFramesInFlight = 2;
    }
    // Lit content (3D Tiles, models added by custom layers) gets an even
    // ambient light and a sun from the same side the vector buildings are
    // shaded from, with ambient + sun adding up to the surface's own color.
    scene.environment = EnvironmentMap.constantDiffuse(Vector3.all(0.45));
    scene.directionalLight = DirectionalLight(
      direction: toWorld(0.45, -0.75, 0.5),
      intensity: 1.9,
    );
    scene.features = _sceneFeatures;
    _scene = scene;
    // Skies are made with the north of the map.
    scene.environmentTransform = skyTurn();
    scene.add(_root);
    _root.add(_globeNode);
    _loadGlobe();
  }

  Future<void> _loadGlobe() async {
    try {
      final template = await FmatTemplate.load('globe');
      if (!mounted) return;
      final material = template.create();
      _globeMaterial = material;
      _globeNode.mesh = Mesh(_worldGrid(), material);
      requestFrame();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the globe material'),
        ),
      );
    }
  }

  /// The flat map of the whole world as a grid: half a turn east and west
  /// of the origin, and so far north and south of the equator that, bent
  /// onto the globe, it closes at the poles.
  static MeshGeometry _worldGrid() {
    const columns = 96;
    // North of the equator, in Earth radii on the flat map: evenly to the
    // edge of the map at pi, then in longer and longer steps to the pole.
    final north = <double>[
      for (var i = 0; i <= 32; i++) math.pi * i / 32,
      3.5, 4, 4.7, 5.5, 6.5, 8, //
    ];
    final rows = <double>[
      for (final y in north.reversed.take(north.length - 1)) -y,
      ...north,
    ];
    const side = columns + 1;
    final positions = Float32List(side * rows.length * 3);
    final normals = Float32List(side * rows.length * 3);
    for (var j = 0; j < rows.length; j++) {
      for (var i = 0; i < side; i++) {
        final v = j * side + i;
        positions[v * 3] =
            (i / columns * 2 - 1) * math.pi * WebMercator.earthRadius;
        positions[v * 3 + 2] = rows[j] * WebMercator.earthRadius;
        normals[v * 3 + 1] = 1;
      }
    }
    final indices = <int>[];
    for (var j = 0; j + 1 < rows.length; j++) {
      for (var i = 0; i < columns; i++) {
        final v = j * side + i;
        indices
          ..addAll([v, v + side + 1, v + 1])
          ..addAll([v, v + side, v + side + 1]);
      }
    }
    return MeshGeometry.fromArrays(
      positions: positions,
      normals: normals,
      indices: indices,
      retainCpuData: false,
    );
  }

  static bool _warned = false;

  /// Matches renderers to the widget's layers, keeping a renderer when the
  /// layer at its position is still of the same kind.
  void _syncLayers() {
    final scene = _scene;
    if (scene == null) return;
    final layers = widget.layers;
    // A rebuild of the widget with equal layers changes nothing on screen,
    // and is no new view for MapRendered.
    if (layers.length != _renderers.length) _rendered.changed();
    for (var i = 0; i < layers.length; i++) {
      final layer = layers[i];
      if (i < _renderers.length && _renderers[i].canUpdate(layer)) {
        final old = _renderers[i].layer;
        if (!identical(old, layer)) {
          if (old != layer) _rendered.changed();
          _renderers[i].updateLayer(layer);
        }
        continue;
      }
      _rendered.changed();
      final renderer = layer.createRenderer()..order = i;
      if (i < _renderers.length) {
        _remove(_renderers[i]);
        _renderers[i] = renderer;
      } else {
        _renderers.add(renderer);
      }
      renderer.attach(this);
    }
    while (_renderers.length > layers.length) {
      _remove(_renderers.removeLast());
    }
    // Scene order follows layer order.
    _inScene.forEach(_root.remove);
    _inScene
      ..clear()
      ..addAll(_renderers.map((r) => r.node));
    _inScene.forEach(_root.add);
  }

  void _remove(MapLayerRenderer renderer) {
    if (_inScene.remove(renderer.node)) _root.remove(renderer.node);
    renderer.dispose();
  }

  void _onCameraChanged() {
    _rendered.changed();
    // What lies under a resting mouse changes with the view.
    if (_hoverPoint != null) _hoverDirty = true;
    requestFrame();
    widget.onCameraChanged?.call(_controller.camera);
    _moved = true;
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleAfter, _checkIdle);
  }

  /// Tells when a view is completely drawn, for [MapRendered].
  final _rendered = RenderTracker();

  /// Finds the places of the labels of all layers together.
  final _labels = LabelPlacement();

  /// Whether the scene is drawn with multisampling.
  final _smoothing = EdgeSmoothing();
  final _motion = MotionSmoothing();

  // The view of the last frame, and how many frames the engine had held back
  // by then.
  (MapCamera, Size)? _lastView;
  int _heldFrames = 0;

  @override
  void report(MapEvent event) {
    if (mounted) _controller.emit(event);
  }

  // The camera is at rest when nothing has moved it for this long and
  // nothing is about to.
  static const _idleAfter = Duration(milliseconds: 80);
  Timer? _idleTimer;
  bool _moved = false;

  void _checkIdle() {
    if (!mounted || !_moved) return;
    if (_controller.isMoving) {
      // A finger rests on the map, or an animation pauses: ask again.
      _idleTimer = Timer(_idleAfter, _checkIdle);
      return;
    }
    _moved = false;
    widget.onCameraIdle?.call(_controller.camera);
  }

  @override
  void requestFrame() {
    _frameRequested = true;
    if (_scene == null) {
      final ticker = _fallbackTicker;
      if (ticker != null && !ticker.isActive && _controller.isAnimating) {
        _fallbackElapsed = Duration.zero;
        ticker.start();
      }
      return;
    }
    if (_active || !mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // In the middle of build, layout or paint: wake up afterwards.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_active) setState(() => _active = true);
      });
    } else {
      setState(() => _active = true);
    }
  }

  @override
  void layerMetadataChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _onTick(Duration elapsed, double deltaSeconds) {
    if (_size.isEmpty) return;
    _frameRequested = false;
    _controller.tick(deltaSeconds);

    final terrain = _terrain;
    // What the camera stands on: the terrain, or else the topmost layer
    // that is a ground of its own.
    MapGroundSurface? surface = terrain;
    for (var i = _renderers.length - 1; surface == null && i >= 0; i--) {
      surface = _renderers[i].surface;
    }
    _controller.terrain = surface;
    if (surface != null) {
      final center = WebMercator.project(_controller.camera.center.wrapped);
      if (surface.advance(deltaSeconds, center.x, center.y)) {
        _frameRequested = true;
      }
    }
    _controller.projection = widget.projection;
    if (_controller.keepAboveGround(deltaSeconds)) _frameRequested = true;
    final viewport = MapViewport(
      _controller.camera,
      _size,
      terrain: surface,
      projection: widget.projection,
      hazeStart: widget.sky?.hazeStart ?? MapSky.defaultHazeStart,
      hazeEnd: widget.sky?.hazeEnd ?? MapSky.defaultHazeEnd,
      padding: _controller.padding,
    );
    final haze = _updateSky(_scene!, viewport);
    terrain?.frame(viewport, _background, haze: haze);

    // The body of the globe, in the color of the land.
    final globe = viewport.globe;
    final globeMaterial = _globeMaterial;
    // A layer that is the ground itself (a model of the whole Earth) is
    // its own globe; coarse as such models are from afar, their surface
    // lies kilometers off the true one and must not be hidden by this body.
    // Under a sky of the app's own it is also the ground out to the
    // horizon of the flat map, where the tiles end and that sky would show
    // its lower half.
    final ownSky = globe.isFlat && (widget.sky?.isCustom ?? false);
    final hasBody =
        (!globe.isFlat || ownSky) &&
        globeMaterial != null &&
        !_renderers.any((renderer) => renderer.surface != null);
    _globeNode.visible = hasBody;
    if (globeMaterial != null && hasBody) {
      final land = linearFromColor(_background);
      setGlobe(globeMaterial, globe);
      final fog = haze == null ? land : linearFromColor(haze);
      globeMaterial.parameters
        ..setVec4('color', Vector4(land.x, land.y, land.z, 1))
        ..setVec4('fog_color', Vector4(fog.x, fog.y, fog.z, ownSky ? 1 : 0))
        ..setVec2(
          'fog_range',
          Vector2(viewport.fadeDistance, viewport.horizonDistance),
        );
      // The grid's rows are north of the equator, the scene's of the
      // camera's center. Two pixels under the map (and under the lowest
      // ground of a map with terrain), so that the map is always in front
      // of it.
      _globeNode.position = Vector3(
        0,
        (ownSky ? surface?.minHeight ?? 0 : 0) - 2 * viewport.unitsPerPixel,
        -globe.mercatorY,
      );
    }
    // Around the globe is space: the background changes with the map.
    if ((globe.mix - _paintedGlobe).abs() > 0.004 ||
        (globe.mix == 0) != (_paintedGlobe == 0)) {
      setState(() => _paintedGlobe = globe.mix);
    }
    _sceneCamera = sceneCameraOf(
      viewport,
      near: viewport.distance * 0.02,
      // Under a sky of the app's own the ground reaches nearly to the
      // horizon, so that little of the sky's lower half is left to see.
      far: ownSky
          ? math.max(viewport.farDistance * 1.5, viewport.distance * 80)
          : viewport.farDistance * 1.5,
    );
    final frame = MapFrame(
      viewport: viewport,
      deltaSeconds: deltaSeconds,
      pixelRatio: _pixelRatio,
      haze: haze,
    );
    for (final renderer in _renderers) {
      renderer.layerLabels?.begin();
      renderer.frame(frame);
    }
    // The labels of all layers find their places together, those of the
    // top layer first, as MapLibre places them.
    final labelsBusy = _labels.frame(
      [
        for (var i = _renderers.length - 1; i >= 0; i--)
          ?_renderers[i].layerLabels,
      ],
      viewport,
      deltaSeconds,
    );
    if (labelsBusy) _frameRequested = true;
    _smoothing.frame(
      viewport,
      _renderers,
      deltaSeconds,
      hasTerrain: terrain != null,
    );
    final view = (viewport.camera, _size), held = _scene!.pacedFrameCount;
    _motion.frame(
      deltaSeconds,
      moved:
          _lastView != null && view != _lastView ||
          _renderers.any((each) => each.isPlaying),
      isNew: held == _heldFrames,
      isSmoothed: _smoothing.isOn,
    );
    _lastView = view;
    _heldFrames = held;
    // A picture in full quality follows as soon as the map rests.
    if (_motion.isOff) _frameRequested = true;
    final antiAliasing = _smoothing.isOn && !_motion.isOff
        ? AntiAliasingMode.auto
        : AntiAliasingMode.none;
    if (_scene!.antiAliasingMode != antiAliasing) {
      _scene!.antiAliasingMode = antiAliasing;
    }
    if (_smoothing.isSettling) _frameRequested = true;
    _updateHover(viewport);
    final busy =
        labelsBusy ||
        _motion.isOff ||
        _controller.isMoving ||
        // A layer moved the camera (following the user's location): this
        // frame shows a camera that is already gone.
        _controller.camera != viewport.camera ||
        (_terrain?.isLoading ?? false) ||
        _renderers.any((renderer) => renderer.isLoading);
    if (_rendered.frame(busy: busy)) {
      final camera = _controller.camera;
      final controller = _controller;
      // After the frame that shows it.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) controller.emit(MapRendered(camera));
      });
    }

    if (_frameRequested || _controller.isAnimating) {
      _idleFrames = 0;
    } else if (++_idleFrames > 3) {
      setState(() => _active = false);
    }
  }

  /// Shows the sky of this frame. Returns the color the map fades into
  /// toward the horizon, or null on a map without a sky.
  Color? _updateSky(Scene scene, MapViewport viewport) {
    final sky = widget.sky;
    if (sky == null) {
      scene.skybox = null;
      return null;
    }
    final land = _background;
    final globe = viewport.globe.mix;
    final gradient = _gradientSky ??= GradientSkySource();
    final gradientBox = _gradientBox ??= Skybox(gradient);
    final builder = sky.builder;
    if (builder != null) {
      final haze = sky.hazeColor ?? land;
      if (globe <= 0) {
        if (!identical(_customBuilder, builder)) {
          _customBuilder = builder;
          _customBox = Skybox(builder(scene));
        }
        scene.skybox = _customBox;
      } else {
        // That sky belongs to the flat map; around the globe is space.
        final colors = SkyColors(
          MapSky(zenithColor: haze, horizonColor: haze),
          land: haze,
          space: widget.spaceColor,
          globe: globe,
        );
        gradient
          ..zenithColor = colors.zenith
          ..horizonColor = colors.horizon
          ..groundColor = colors.ground
          ..sunColor = Vector3.zero();
        scene.skybox = gradientBox;
      }
      return haze;
    }
    final colors = SkyColors(
      sky,
      land: land,
      space: widget.spaceColor,
      globe: globe,
    );
    gradient
      ..zenithColor = colors.zenith
      ..horizonColor = colors.horizon
      ..groundColor = colors.ground;
    final sun = sky.sun;
    if (sun == null) {
      gradient.sunColor = Vector3.zero();
    } else {
      final direction = sun.direction;
      final strength = 1.6 * sun.intensity * colors.sunScale;
      gradient
        ..sunDirection = Vector3(direction.x, direction.y, direction.z)
        ..sunColor = linearFromColor(sun.color) * strength;
    }
    scene.skybox = gradientBox;
    return SkyColors.toColor(
      colors.haze(
        height: viewport.eyeY - viewport.centerElevation,
        reach: viewport.horizonDistance,
      ),
    );
  }

  Color get _background {
    final explicit = widget.backgroundColor;
    if (explicit != null) return explicit;
    for (final renderer in _renderers) {
      final color = renderer.background;
      if (color != null) return color;
    }
    if (_scene == null) {
      for (final layer in widget.layers) {
        if (layer is VectorTileLayer && !layer.labelsOnly) {
          return layer.effectiveStyle.background;
        }
      }
    }
    return const Color(0xFFF2EFE9);
  }

  LatLng? _locate(Offset point) => _controller.screenToLatLng(point);

  /// What of the layers lies under [point]: the nearest thing one of them
  /// can tell about.
  MapHit? _hitTest(Offset point) {
    final viewport = _controller.viewport;
    if (viewport == null) return null;
    MapHit? first;
    // From the bottom layer up: what is drawn over everything comes
    // before the rest, then what is nearest, then the layer on top.
    for (final renderer in _renderers) {
      final hit = renderer.hitTest(viewport, point);
      if (hit == null) continue;
      if (first == null ||
          (hit.overlay != first.overlay
              ? hit.overlay
              : hit.distance <= first.distance * (1 + 1e-9) + 1e-6)) {
        first = hit;
      }
    }
    return first;
  }

  /// What the layers draw in [area] of the screen.
  List<MapHit> _featuresIn(Rect area) {
    final viewport = _controller.viewport;
    if (viewport == null) return const [];
    return [
      for (final renderer in _renderers) ...renderer.featuresIn(viewport, area),
    ];
  }

  // Where the mouse is over the map, while a layer wants to know.
  Offset? _hoverPoint;
  bool _hoverDirty = false;
  final _hover = HoverTracker<MapLayerRenderer>();
  MouseCursor _cursor = MouseCursor.defer;

  void _hovered(Offset? point) {
    if (point == null) {
      _hoverPoint = null;
      _hoverDirty = false;
      _hover.leave(_reportHover);
      _setCursor(MouseCursor.defer);
      return;
    }
    if (!widget.layers.any((layer) => layer.handlesHover)) return;
    _hoverPoint = point;
    _hoverDirty = true;
    // Hit-tested once per frame, however fast the mouse moves.
    requestFrame();
  }

  void _reportHover(MapLayerRenderer renderer, MapHit? hit) =>
      renderer.reportHover(hit);

  /// Asks the layers that want it what the mouse is over now.
  void _updateHover(MapViewport viewport) {
    final point = _hoverPoint;
    if (!_hoverDirty || point == null) return;
    _hoverDirty = false;
    _hover.update({
      for (final renderer in _renderers)
        if (renderer.layer.handlesHover)
          renderer: renderer.hitTest(viewport, point),
    }, _reportHover);
    _setCursor(_hover.cursor((renderer) => renderer.layer.hoverCursor));
  }

  void _setCursor(MouseCursor cursor) {
    if (cursor == _cursor || !mounted) return;
    setState(() => _cursor = cursor);
  }

  final _wholeKey = GlobalKey(debugLabel: 'map with its children');
  final _mapKey = GlobalKey(debugLabel: 'map');

  /// The map as a picture, for `MapController.snapshot`.
  Future<ui.Image> _snapshot({
    required bool withChildren,
    double? pixelRatio,
  }) async {
    final ratio = pixelRatio ?? _pixelRatio;
    final key = withChildren ? _wholeKey : _mapKey;
    final boundary = key.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary || !mounted) {
      throw StateError('The map is not on the screen.');
    }
    final image = await boundary.toImage(pixelRatio: ratio);
    if (withChildren) return image;
    // The credits of the data belong in every picture of the map.
    final credits = _attributions().join(' · ');
    if (credits.isEmpty || !widget.showAttribution) return image;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawImage(image, Offset.zero, Paint())
      ..scale(ratio);
    final width = image.width / ratio, height = image.height / ratio;
    final text = TextPainter(
      text: TextSpan(
        text: credits,
        style: const TextStyle(fontSize: 10, color: Color(0xDD000000)),
      ),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.right,
    )..layout(maxWidth: math.max(width - 12, 1));
    final box = Rect.fromLTWH(
      width - text.width - 12,
      height - text.height - 4,
      text.width + 12,
      text.height + 4,
    );
    canvas.drawRect(box, Paint()..color = const Color(0xB3FFFFFF));
    text.paint(canvas, box.topLeft + const Offset(6, 2));
    text.dispose();
    final picture = recorder.endRecording();
    final framed = await picture.toImage(image.width, image.height);
    picture.dispose();
    image.dispose();
    return framed;
  }

  // The picture of what is being dragged, under the finger.
  Widget? _dragPreview;

  /// A drag that starts at [point]: what of a layer to drag there, if
  /// anything.
  MapLayerDrag? _dragAt(Offset point) {
    if (!widget.layers.any((layer) => layer.handlesDrags)) return null;
    final hit = _hitTest(point);
    if (hit == null || !hit.layer.handlesDrags) return null;
    final drag = hit.layer.dragFor(hit, _controller, point);
    if (drag == null) return null;
    final preview = drag.preview;
    return MapLayerDrag(
      update: (point) {
        drag.update(point);
        if (preview != null && mounted) {
          setState(() => _dragPreview = preview(point));
        }
      },
      end: (point) {
        drag.end(point);
        if (mounted) setState(() => _dragPreview = null);
      },
    );
  }

  /// A tap at [point]: tells the layer whose model was hit, then the map.
  void _tapped(Offset point) {
    final hit = _hitTest(point);
    hit?.layer.handleTap(hit, _controller);
    // On a model the tap is where the model is, not the ground behind it.
    widget.onTap?.call(hit?.position ?? _locate(point));
  }

  @override
  Widget build(BuildContext context) {
    _pixelRatio = MediaQuery.devicePixelRatioOf(context);
    // Moves of the camera jump instead of gliding when the platform asks
    // for less motion.
    _controller.reduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, child) {
        final camera = _controller.camera;
        final center = camera.center.wrapped;
        String degrees(double value, String plus, String minus) =>
            '${value.abs().toStringAsFixed(3)}° ${value >= 0 ? plus : minus}';
        final place =
            '${degrees(center.latitude, 'N', 'S')}, '
            '${degrees(center.longitude, 'E', 'W')}';
        String at(double zoom) => '$place, zoom ${zoom.toStringAsFixed(1)}';
        return Semantics(
          container: true,
          label: widget.semanticsLabel ?? 'Map',
          value: at(camera.zoom),
          increasedValue: at(camera.zoom + 1),
          decreasedValue: at(camera.zoom - 1),
          onIncrease: () => _controller.animateTo(zoom: camera.zoom + 1),
          onDecrease: () => _controller.animateTo(zoom: camera.zoom - 1),
          child: child,
        );
      },
      child: _map(context),
    );
  }

  /// The credits of everything on the map.
  Set<String> _attributions() => uniqueCredits([
    for (final renderer in _renderers) renderer.attribution,
    _terrain?.attribution,
  ]);

  Widget _map(BuildContext context) {
    final onTap = widget.onTap;
    final layersTakeTaps = widget.layers.any((layer) => layer.handlesTaps);
    final onLongPress = widget.onLongPress;
    final attributions = _attributions();
    final scene = _scene;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size != _size) {
          _size = size;
          _idleFrames = 0;
          _active = true;
        }
        if (!size.isEmpty) {
          _controller.attach(
            size,
            minZoom: widget.minZoom,
            maxZoom: widget.maxZoom,
            maxPitch: widget.maxPitch ?? (widget.sky == null ? 60 : 80),
            bounds: widget.cameraBounds,
            boundsMode: widget.cameraBoundsMode,
            hazeStart: widget.sky?.hazeStart ?? MapSky.defaultHazeStart,
            hazeEnd: widget.sky?.hazeEnd ?? MapSky.defaultHazeEnd,
          );
        }
        return _GpuMapScope(
          controller: _controller,
          size: size,
          child: RepaintBoundary(
            key: _wholeKey,
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    key: _mapKey,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          color: Color.lerp(
                            _background,
                            widget.spaceColor,
                            _paintedGlobe,
                          )!,
                        ),
                        MapGestures(
                          controller: _controller,
                          enabled: widget.interactive,
                          interactions: widget.interactions,
                          onTap: onTap == null && !layersTakeTaps
                              ? null
                              : _tapped,
                          onLongPress: onLongPress == null
                              ? null
                              : (p) => onLongPress(_locate(p)),
                          onHover: _hovered,
                          cursor: _cursor,
                          dragAt: _dragAt,
                          child: scene == null
                              ? _Unavailable('$_sceneError')
                              : SceneView(
                                  scene,
                                  cameraBuilder: (_) => _sceneCamera,
                                  onTick: _onTick,
                                  autoTick: _active,
                                  // Hold the view back until the engine's shaders
                                  // are loaded.
                                  loadingBuilder: (_, _) =>
                                      const SizedBox.expand(),
                                ),
                        ),
                      ],
                    ),
                  ),
                  for (final renderer in _renderers) ?renderer.overlay,
                  ...widget.children,
                  ?_dragPreview,
                  if (widget.attributionBuilder case final build?)
                    build(context, attributions.toList())
                  else if (widget.showAttribution && attributions.isNotEmpty)
                    MapAttribution(attributions.join(' · ')),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _controller
      ..removeListener(_onCameraChanged)
      ..hitTester = null
      ..featureQuerier = null
      ..snapshotter = null;
    _controller.featureStatesChanged.removeListener(requestFrame);
    _renderers.forEach(_remove);
    _renderers.clear();
    _controller.terrain = null;
    _terrain?.dispose();
    _ownController?.dispose();
    _scene?.dispose();
    _fallbackTicker?.dispose();
    super.dispose();
  }
}

/// Shown in place of the map when Flutter GPU cannot be used.
class _Unavailable extends StatelessWidget {
  const _Unavailable(this.details);

  final String details;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          kDebugMode
              ? 'The map cannot be drawn: Flutter GPU is not available.\n'
                    'Enable it for this platform, see "Setup" in the '
                    'flutter_gpu_map README.\n\n$details'
              : 'The map cannot be shown on this device.',
          textAlign: TextAlign.center,
          maxLines: 12,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 12,
            height: 1.3,
            color: Color(0x99000000),
            decoration: TextDecoration.none,
            fontWeight: FontWeight.normal,
          ),
        ),
      ),
    );
  }
}
