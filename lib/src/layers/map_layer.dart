import 'dart:ui' show Color, Offset, Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MouseCursor;
import 'package:flutter/widgets.dart' show Widget;
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;

import '../camera/map_controller.dart';
import '../camera/map_viewport.dart';
import '../labels/label_placer.dart';
import '../terrain/map_terrain.dart';
import '../tiles3d/cutout.dart';
import 'map_event.dart';
import 'map_hit.dart';

/// Something drawn on a `GpuMap`: a description of what to show, the way
/// a widget describes a piece of UI.
///
/// The package ships `VectorTileLayer`, `RasterTileLayer` and `Tiles3DLayer`.
/// To draw your own content with `flutter_scene`, extend this class and
/// return a [MapLayerRenderer] that adds nodes to the map's scene.
@immutable
abstract class MapLayer {
  /// Const constructor for subclasses.
  const MapLayer();

  /// Whether the layer wants to know about taps on what it draws.
  bool get handlesTaps => false;

  /// Called by the map when a tap hit this layer first: tells whoever
  /// asked the layer for taps. [controller] is the map's.
  void handleTap(MapHit hit, MapController controller) {}

  /// Whether the layer wants to know what the mouse is over (on the web and
  /// on desktops): the map then hit-tests this layer as the mouse moves.
  bool get handlesHover => false;

  /// Called by the map while the mouse moves over something this layer
  /// draws, with what it is over, and once with null when it leaves.
  /// [controller] is the map's.
  void handleHover(MapHit? hit, MapController controller) {}

  /// The mouse cursor over something this layer draws;
  /// [MouseCursor.defer] leaves the cursor as it is.
  MouseCursor get hoverCursor => MouseCursor.defer;

  /// Whether something this layer draws can be dragged: the map then asks
  /// [dragFor] when a drag starts on this layer.
  bool get handlesDrags => false;

  /// Called by the map when a drag starts on [hit] of this layer, at
  /// [point] of the screen. Returns what follows the finger, or null to
  /// let the map pan as usual.
  MapLayerDrag? dragFor(MapHit hit, MapController controller, Offset point) =>
      null;

  /// Creates the object that draws this layer. Called once when the layer
  /// first appears in a map; later rebuilds update that renderer through
  /// [MapLayerRenderer.didUpdateLayer].
  MapLayerRenderer createRenderer();
}

/// A drag of something a layer draws, as [MapLayer.dragFor] starts it.
/// While it lasts the map does not pan.
class MapLayerDrag {
  /// Creates a drag.
  const MapLayerDrag({required this.update, required this.end, this.preview});

  /// Called as the finger moves, with its point on the map's widget.
  final void Function(Offset point) update;

  /// Called when the finger lifts, with its last point.
  final void Function(Offset point) end;

  /// What to show under the finger while the drag lasts: a widget for the
  /// map's stack (a `Positioned`), given the finger's point.
  final Widget Function(Offset point)? preview;
}

/// What a [MapLayerRenderer] can ask of the map it is part of.
abstract interface class MapLayerHost {
  /// The scene the map renders.
  Scene get scene;

  /// The map's camera controller.
  MapController get controller;

  /// The heights of the ground, or null when the map has no terrain.
  MapTerrainSurface? get terrain;

  /// The HTTP client of the map's cache (`GpuMap.cache`), or null without
  /// one. A layer that downloads should use it unless it was given a client
  /// of its own, and must not close it.
  http.Client? get httpClient;

  /// The areas that the layers after [renderer] in the map's layer list
  /// have claimed for themselves (see [MapLayerRenderer.cutouts]).
  List<MapCutout> cutoutsAbove(MapLayerRenderer renderer);

  /// Whether a layer before [renderer] in the map's layer list leaves out
  /// what later layers claim (see [MapLayerRenderer.honorsCutouts]): only
  /// then is it worth working out [MapLayerRenderer.cutouts].
  bool hasCuttableBelow(MapLayerRenderer renderer);

  /// Asks the map to draw another frame. A map stops drawing when nothing
  /// changes; call this whenever a layer has new content to show (a tile
  /// finished loading, an animation is running).
  void requestFrame();

  /// Tells the map that [MapLayerRenderer.attribution] or
  /// [MapLayerRenderer.background] changed.
  void layerMetadataChanged();

  /// Passes [event] on to `MapController.events`: a layer that is ready
  /// ([MapLayerReady]) or a download that failed ([MapLoadError]). Never
  /// put a key or token into an event.
  void report(MapEvent event);
}

/// One frame of the map, as handed to [MapLayerRenderer.frame].
class MapFrame {
  /// Creates a frame description.
  const MapFrame({
    required this.viewport,
    required this.deltaSeconds,
    required this.pixelRatio,
    this.haze,
  });

  /// The camera and widget size, with coordinate conversions.
  final MapViewport viewport;

  /// Seconds since the previous frame.
  final double deltaSeconds;

  /// Physical pixels per logical pixel.
  final double pixelRatio;

  /// The color the map fades into toward the horizon: the haze of the
  /// map's sky (`GpuMap.sky`). Null on a map without a sky; a layer then
  /// fades into its own background color, or fades out.
  final Color? haze;
}

/// Draws one [MapLayer] by maintaining nodes under [node].
///
/// The map's scene uses a floating origin: the camera's center point is
/// always at `(0, 0, 0)`, `+x` is east, `+y` up and `+z` north, in Web
/// Mercator meters. Use [MapViewport.latLngToScene] to place content, and
/// update positions in [frame], because they change whenever the camera
/// moves.
///
/// That is a left-handed space, while the world of flutter_scene is
/// right-handed: the map draws [node] mirrored, with north at `-z` of the
/// engine's world. A model or a mesh made for flutter_scene gets its place
/// from [MapViewport.transformAt], which mirrors it back. A material that
/// moves its vertices gets them, and the eye, in the engine's world.
abstract class MapLayerRenderer<T extends MapLayer> {
  /// Creates the renderer of [layer].
  MapLayerRenderer(T layer) : _layer = layer;

  /// The current configuration.
  T get layer => _layer;
  T _layer;

  /// The root of this layer's content. The map adds it to its scene.
  final Node node = Node();

  /// The map this renderer is attached to.
  MapLayerHost get host => _host!;
  MapLayerHost? _host;

  /// Whether [attach] has run and [dispose] has not.
  bool get isAttached => _host != null;

  /// The position of this layer among the map's layers: 0 for the bottom
  /// one. Set by the map before [attach]; it does not change afterwards.
  int order = 0;

  /// The `Node.renderOrder` for content that lies on the ground, so that the
  /// ground content of the map's layers is painted in layer order. A layer
  /// may use the nine values above it for its own sub-layers.
  double get groundRenderOrder => order * 10.0;

  /// The `Node.renderOrder` for content drawn over every layer of the map,
  /// such as labels.
  double get overlayRenderOrder => 100000 + order * 10.0;

  /// Called once, before the first [frame].
  @mustCallSuper
  void attach(MapLayerHost host) {
    _host = host;
  }

  /// Whether this renderer can take over [newLayer], or must be replaced by
  /// a new one from [MapLayer.createRenderer].
  bool canUpdate(MapLayer newLayer) =>
      newLayer.runtimeType == _layer.runtimeType;

  /// Replaces the configuration; calls [didUpdateLayer] with the previous
  /// one.
  void updateLayer(T newLayer) {
    final old = _layer;
    _layer = newLayer;
    didUpdateLayer(old);
  }

  /// Called after [layer] changed.
  void didUpdateLayer(T oldLayer) {}

  /// Called before every frame the map draws.
  void frame(MapFrame frame);

  /// A widget the map shows over itself for this layer, in its stack (a
  /// `Positioned`), below `GpuMap.children`; it keeps itself up to date.
  /// Null by default.
  Widget? get overlay => null;

  /// The labels this layer shows, which the map places together with those
  /// of its other layers: the map empties it before every [frame], the
  /// layer adds the labels it draws during [frame], and once the frames of
  /// all layers are done the map decides which labels show, from the top
  /// layer down, and fades them toward that. Null (the default) for a layer
  /// without labels, which then costs the placement nothing.
  @internal
  LayerLabels? get layerLabels => null;

  /// What this layer draws in [area] of the screen: everything a tap could
  /// hit there, each feature once. For `MapController.renderedFeatures`.
  /// Empty by default.
  List<MapHit> featuresIn(MapViewport viewport, Rect area) => const [];

  /// Whether the layer is still waiting for data of the current view
  /// (tiles, a style, a tileset) or still fading it in. The map reports
  /// [MapRendered] only after a frame in which no layer is loading. What
  /// failed to load is not waited for. False by default.
  bool get isLoading => false;

  /// Whether the layer shows one thing after the other at the moment, as a
  /// time slider does that is being dragged: the map then counts as moving
  /// although its camera rests, and speed comes before smooth edges.
  @internal
  bool get isPlaying => false;

  /// Tells the layer that the mouse is over it at [hit], or has left it.
  @internal
  void reportHover(MapHit? hit) => layer.handleHover(hit, host.controller);

  /// Whether edges of triangles show in what this layer draws, so that the
  /// map has to smooth them (multisampling, which costs much on a graphics
  /// chip without memory of its own). True by default. A layer that draws
  /// only pictures without visible edges, or fades its edges out in its
  /// material, answers false: a flat map of such layers is drawn faster.
  bool get hasHardEdges => true;

  /// The credit line this layer's data requires, if any.
  String? get attribution => null;

  /// The areas in which the layers before this one should draw nothing,
  /// because this layer shows the same thing better.
  List<MapCutout> get cutouts => const [];

  /// Whether this layer leaves out its content inside the [cutouts] of the
  /// layers after it.
  bool get honorsCutouts => false;

  /// The ground this layer is, if it is one: the camera of the map then
  /// stands on it and turns around the point of it in the middle of the
  /// view. Terrain given to the map itself comes first, then the topmost
  /// layer that has a surface.
  MapGroundSurface? get surface => null;

  /// What of this layer lies under screen point [point], seen through
  /// [viewport]: the nearest thing the line of sight meets, or null when it
  /// meets nothing the layer can tell about. The answer of
  /// `MapController.hitTest`; layers of 3D models implement it.
  MapHit? hitTest(MapViewport viewport, Offset point) => null;

  /// The color the map should show behind everything, if this layer has an
  /// opinion (a vector style's land color, for example).
  Color? get background => null;

  /// Called when the layer leaves the map. Release caches and connections.
  @mustCallSuper
  void dispose() {
    _host = null;
  }
}
