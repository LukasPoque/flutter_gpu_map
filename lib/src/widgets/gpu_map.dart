import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart' show Vector3;

import '../cache/map_cache.dart';
import '../camera/map_camera.dart';
import '../camera/map_controller.dart';
import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../layers/map_layer.dart';
import '../layers/vector_tile_layer.dart';
import '../terrain/map_terrain.dart';
import '../terrain/terrain_provider.dart';
import '../tiles3d/cutout.dart';
import 'map_gestures.dart';
import 'map_marker.dart';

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
    this.interactive = true,
    this.minZoom = 0,
    this.maxZoom = 22,
    this.maxPitch = 60,
    this.backgroundColor,
    this.showAttribution = true,
    this.onTap,
    this.onLongPress,
    this.onCameraChanged,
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

  /// Keeps what the map downloads, so that it is fast the next time and
  /// there without a connection. Every layer and the terrain use it, except
  /// layers that were given an `httpClient` of their own. See [MapCache].
  final MapCache? cache;

  /// Whether the user can pan, zoom, rotate and tilt the map.
  final bool interactive;

  /// The lowest zoom level the camera can reach.
  final double minZoom;

  /// The highest zoom level the camera can reach.
  final double maxZoom;

  /// The steepest tilt the camera can reach, in degrees from straight down.
  final double maxPitch;

  /// The color behind the map content. Defaults to the background of the
  /// first layer that has one (the land color of a vector style).
  final Color? backgroundColor;

  /// Whether to show the data credits of the layers in the bottom right
  /// corner. Most tile providers, OpenStreetMap included, require them:
  /// when you turn this off, show the credits elsewhere in your app.
  final bool showAttribution;

  /// Called when the map is tapped, with the tapped location. Null when the
  /// tap was above the horizon.
  final ValueChanged<LatLng?>? onTap;

  /// Called when the map is long-pressed, with the pressed location.
  final ValueChanged<LatLng?>? onLongPress;

  /// Called whenever the camera moves, by gesture, animation or controller.
  final ValueChanged<MapCamera>? onCameraChanged;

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
  const _GpuMapScope({required this.controller, required super.child});

  final MapController controller;

  @override
  bool updateShouldNotify(_GpuMapScope oldWidget) =>
      oldWidget.controller != controller;
}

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
  PerspectiveCamera _sceneCamera = PerspectiveCamera();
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
    _controller.addListener(_onCameraChanged);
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
      scene.remove(terrain.node);
      terrain.dispose();
      _terrain = null;
    } else if (terrain == null) {
      terrain = _terrain = TerrainProvider(
        wanted,
        onChanged: requestFrame,
        httpClient: widget.cache?.client,
      );
      scene.add(terrain.node);
      terrain.load();
    } else {
      terrain.config = wanted;
    }
    _controller.terrain = _terrain;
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
      previous.terrain = null;
      _controller.addListener(_onCameraChanged);
    }
    if (!identical(oldWidget.cache, widget.cache)) {
      // Everything that downloads starts over with the new client.
      while (_renderers.isNotEmpty) {
        _remove(_renderers.removeLast());
      }
      final terrain = _terrain;
      if (terrain != null) {
        _scene?.remove(terrain.node);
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
    // Lit content (3D Tiles, models added by custom layers) gets an even
    // ambient light and a sun from the same side the vector buildings are
    // shaded from, with ambient + sun adding up to the surface's own color.
    scene.environment = EnvironmentMap.constantDiffuse(Vector3.all(0.45));
    scene.directionalLight = DirectionalLight(
      direction: Vector3(0.45, -0.75, 0.5),
      intensity: 1.9,
    );
    _scene = scene;
  }

  static bool _warned = false;

  /// Matches renderers to the widget's layers, keeping a renderer when the
  /// layer at its position is still of the same kind.
  void _syncLayers() {
    final scene = _scene;
    if (scene == null) return;
    final layers = widget.layers;
    for (var i = 0; i < layers.length; i++) {
      final layer = layers[i];
      if (i < _renderers.length && _renderers[i].canUpdate(layer)) {
        if (!identical(_renderers[i].layer, layer)) {
          _renderers[i].updateLayer(layer);
        }
        continue;
      }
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
    _inScene.forEach(scene.remove);
    _inScene
      ..clear()
      ..addAll(_renderers.map((r) => r.node));
    _inScene.forEach(scene.add);
  }

  void _remove(MapLayerRenderer renderer) {
    if (_inScene.remove(renderer.node)) _scene?.remove(renderer.node);
    renderer.dispose();
  }

  void _onCameraChanged() {
    requestFrame();
    widget.onCameraChanged?.call(_controller.camera);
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
    final viewport = MapViewport(_controller.camera, _size, terrain: surface);
    terrain?.frame(viewport, _background);
    _sceneCamera = PerspectiveCamera(
      fovRadiansY: MapViewport.fieldOfView,
      position: Vector3(viewport.eyeX, viewport.eyeY, viewport.eyeZ),
      target: Vector3(0, viewport.centerElevation, 0),
      up: Vector3(viewport.upX, viewport.upY, viewport.upZ),
      fovNear: viewport.distance * 0.02,
      fovFar: viewport.farDistance * 1.5,
    );
    final frame = MapFrame(
      viewport: viewport,
      deltaSeconds: deltaSeconds,
      pixelRatio: _pixelRatio,
    );
    for (final renderer in _renderers) {
      renderer.frame(frame);
    }

    if (_frameRequested || _controller.isAnimating) {
      _idleFrames = 0;
    } else if (++_idleFrames > 3) {
      setState(() => _active = false);
    }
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
        if (layer is VectorTileLayer) return layer.effectiveStyle.background;
      }
    }
    return const Color(0xFFF2EFE9);
  }

  LatLng? _locate(Offset point) => _controller.screenToLatLng(point);

  @override
  Widget build(BuildContext context) {
    _pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final onTap = widget.onTap;
    final onLongPress = widget.onLongPress;
    final attributions = <String>{
      for (final renderer in _renderers) ?renderer.attribution,
      ?_terrain?.attribution,
    };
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
            maxPitch: widget.maxPitch,
          );
        }
        return _GpuMapScope(
          controller: _controller,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: _background),
                MapGestures(
                  controller: _controller,
                  enabled: widget.interactive,
                  onTap: onTap == null ? null : (p) => onTap(_locate(p)),
                  onLongPress: onLongPress == null
                      ? null
                      : (p) => onLongPress(_locate(p)),
                  child: scene == null
                      ? _Unavailable('$_sceneError')
                      : SceneView(
                          scene,
                          cameraBuilder: (_) => _sceneCamera,
                          onTick: _onTick,
                          autoTick: _active,
                          // Hold the view back until the engine's shaders
                          // are loaded.
                          loadingBuilder: (_, _) => const SizedBox.expand(),
                        ),
                ),
                ...widget.children,
                if (widget.showAttribution && attributions.isNotEmpty)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: _Attribution(attributions.join(' · ')),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_onCameraChanged);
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

class _Attribution extends StatelessWidget {
  const _Attribution(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: Color(0xB3FFFFFF),
          borderRadius: BorderRadius.only(topLeft: Radius.circular(4)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 10,
              height: 1.2,
              color: Color(0xDD000000),
              decoration: TextDecoration.none,
              fontWeight: FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}
