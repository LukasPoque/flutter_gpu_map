import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import '../camera/map_camera.dart';
import '../camera/map_viewport.dart';
import '../data/map_feature.dart';
import '../geo/web_mercator.dart';
import '../labels/label_placer.dart';
import '../labels/marker_atlas.dart';
import '../labels/marker_set.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../layers/marker_layer.dart';
import '../mvt/vector_tile.dart' show GeometryType;
import '../style/style_layer.dart';
import '../terrain/terrain_provider.dart';
import 'fmat_template.dart';
import 'globe_parameters.dart';

/// Draws a [MarkerLayer] without clusters: all its markers as one set of
/// quads of the label material ([MarkerSet]) that is updated in place, with
/// one picture of their icons and texts ([MarkerAtlas]) that is made again
/// only for new ones. No tiles, no `MapData`.
class MarkerRenderer extends MapLayerRenderer<MarkerLayer> {
  /// Creates the renderer of [layer].
  MarkerRenderer(super.layer) {
    node
      ..name = 'markers'
      ..add(_node);
    _set.onColorsChanged = _uploadColors;
  }

  /// The style layer that hits on markers name.
  static const _hitStyle = SymbolStyle(
    id: 'markers',
    textProperties: ['label'],
    allowOverlap: true,
  );

  final Node _node = Node(name: 'marker set');
  final MarkerSet _set = MarkerSet();
  final LayerLabels _labels = LayerLabels();

  PreprocessedMaterial? _material;
  bool _materialFailed = false;
  MeshGeometry? _geometry;

  // The picture made last, and the one the set shows: they differ while
  // the set waits to take the markers that needed the new one. The
  // texture is made of the one the set shows, when it is drawn.
  MarkerAtlas? _built;
  MarkerAtlas? _inUse;
  (MarkerAtlas, Texture2D)? _texture;
  bool _building = false;

  // What the last picture that failed was asked for: it is not asked for
  // again, but other markers are tried.
  _AtlasRequest? _failed;
  bool _stuck = false;

  // Whether the layer has markers the set does not show yet, and a copy of
  // the list the set took, to see a list changed in place.
  bool _pending = true;
  List<MapPin> _taken = const [];
  MarkerTextStyle? _readyStyle;

  // Whether markers left out of a picture were reported.
  bool _saidIcons = false, _saidTexts = false;

  double _clock = 0;
  double _ratio = 1;

  // Where the origin of the set is in the scene in this frame.
  double _originX = 0, _originZ = 0;

  // What the heights of the markers were last read from.
  ViewportTerrain? _ground;
  int? _groundChange;
  MapCamera? _heightsView;
  double _heightsAt = double.negativeInfinity;
  bool _groundWasLoading = false;

  // When the placement of the labels was last told that markers moved.
  double _placedAt = double.negativeInfinity;

  /// The markers as the GPU draws them, for tests.
  @visibleForTesting
  MarkerSet get markerSet => _set;

  @override
  LayerLabels get layerLabels => _labels;

  /// A layer with clusters is drawn from tiles, by another renderer.
  @override
  bool canUpdate(MapLayer newLayer) =>
      newLayer is MarkerLayer && newLayer.cluster == null;

  MarkerTextStyle get _textStyle => (
    color: layer.labelColor,
    halo: layer.labelHaloColor,
    size: layer.labelSize,
    fontFamily: layer.fontFamily,
  );

  @override
  bool get hasHardEdges => false;

  @override
  bool get isLoading =>
      (_material == null && !_materialFailed) || waitsForMarkers;

  /// Whether the layer has markers the set does not show yet and still
  /// waits for their picture, or markers glide: part of [isLoading].
  @visibleForTesting
  bool get waitsForMarkers => (_pending && !_stuck) || _set.isGliding;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    _loadMaterial();
  }

  Future<void> _loadMaterial() async {
    try {
      final template = await FmatTemplate.load('label');
      if (!isAttached) return;
      _material = template.create();
      host.requestFrame();
    } catch (error, stack) {
      _materialFailed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the marker material'),
        ),
      );
    }
  }

  @override
  void didUpdateLayer(MarkerLayer oldLayer) {
    if (!identical(oldLayer.markers, layer.markers) ||
        // The same list, changed in place.
        !listEquals(_taken, layer.markers) ||
        oldLayer.labelColor != layer.labelColor ||
        oldLayer.labelHaloColor != layer.labelHaloColor ||
        oldLayer.labelSize != layer.labelSize ||
        oldLayer.fontFamily != layer.fontFamily ||
        oldLayer.ignorePlacement != layer.ignorePlacement) {
      _pending = true;
      host.requestFrame();
    }
  }

  @override
  void frame(MapFrame frame) {
    final viewport = frame.viewport;
    _clock += frame.deltaSeconds;
    _ratio = frame.pixelRatio.clamp(1.0, 3.0);
    if (_inUse case final atlas? when atlas.pixelRatio != _ratio) {
      _pending = true;
    }
    _keepOriginNear(viewport);
    if (_pending) _take(viewport);
    final ground = viewport.terrain;
    final moved = _set.advanceGlides(
      frame.deltaSeconds,
      heightAt: ground == null
          ? null
          : (x, z) => viewport.sceneHeightAt(_originX + x, _originZ + z),
    );
    _followGround(viewport);

    final material = _material;
    final inUse = _inUse;
    if (material == null || inUse == null || _set.length == 0) {
      // What changed is sent once there is something to draw.
      _node.visible = false;
      if (moved || _set.isGliding) host.requestFrame();
      return;
    }
    _bind(material, inUse);
    _upload(material);
    setGlobe(material, viewport.globe);
    material.parameters
      ..setFloat('units_per_pixel', viewport.unitsPerPixel)
      ..setFloat('camera_distance', viewport.distance)
      ..setVec3('camera_right', Vector3(viewport.rightX, 0, viewport.rightZ))
      ..setVec3('camera_up', Vector3(viewport.upX, viewport.upY, viewport.upZ))
      ..setVec3(
        'view_direction',
        Vector3(viewport.viewX, viewport.viewY, viewport.viewZ),
      );
    _node
      ..visible = true
      ..renderOrder = overlayRenderOrder
      // Spread out by the material, and bent onto the globe: not where
      // their box says.
      ..frustumCulled = false
      ..position = Vector3(_originX, 0, _originZ);

    _labels.add(_set, _originX, _originZ);
    // Gliding markers are placed again with the view's pace, and once
    // more where they stop.
    if (_set.placementChanged &&
        (!_set.isGliding || _clock - _placedAt >= 0.08)) {
      _set.placementChanged = false;
      _placedAt = _clock;
      _labels.changed();
    }
    if (_set.isGliding || _set.placementChanged) host.requestFrame();
  }

  /// Gives the set the markers of the layer, once the picture holds all
  /// their icons and texts; until then the set shows what it showed.
  void _take(MapViewport viewport) {
    final pins = layer.markers;
    final style = _textStyle;
    final icons = <MarkerIcon>{};
    final texts = <String>{};
    MarkerIcon? last;
    for (final pin in pins) {
      // Mostly markers share their icon, which is quicker told than found.
      if (!identical(pin.icon, last)) icons.add(last = pin.icon);
      if (pin.label case final label?) texts.add(label);
    }
    final built = _built;
    if (built == null || !built.holds(icons, texts, style, _ratio)) {
      final request = (icons: icons, texts: texts, style: style, ratio: _ratio);
      // A picture that failed is not made again for the same markers.
      _stuck = _failed?.isFor(request) ?? false;
      if (!_building && !_stuck) unawaited(_buildAtlas(request));
      return;
    }
    _stuck = false;
    if (!identical(built, _inUse)) _reportLeftOut(pins, built);
    final reduceMotion = host.controller.reduceMotion;
    _set.update(
      pins,
      built,
      glideSeconds: reduceMotion
          ? 0
          : layer.glideDuration.inMicroseconds / Duration.microsecondsPerSecond,
      // A move further than the view is wide is a jump.
      farApart:
          math.max(viewport.size.width, viewport.size.height) *
          viewport.unitsPerPixel /
          WebMercator.worldSize,
      ignorePlacement: layer.ignorePlacement,
      jumps: (pin) {
        final dropped = MarkerLayer.dropped[pin] ?? false;
        if (dropped) MarkerLayer.dropped[pin] = null;
        return dropped;
      },
    );
    _inUse = built;
    _taken = List.unmodifiable(pins);
    _pending = false;
    if (_readyStyle != style) {
      _readyStyle = style;
      host.report(MapLayerReady(layer));
    }
  }

  /// Says once per cause that markers were left out of [atlas]: those
  /// whose icon did not fit (not drawn at all), and those whose text did
  /// not fit (drawn without it).
  void _reportLeftOut(List<MapPin> pins, MarkerAtlas atlas) {
    final (:icons, :texts) = atlas.leftOut;
    String markers(int count) =>
        count == 1 ? '1 marker is' : '$count markers are';
    if (icons > 0 && !_saidIcons) {
      final count = pins.where((pin) => atlas.iconCell(pin.icon) == null);
      if (count.isNotEmpty) {
        _saidIcons = true;
        debugPrint(
          'flutter_gpu_map: ${markers(count.length)} left out: their icons '
          'do not fit into one picture of ${MarkerAtlas.maxSide} pixels a '
          'side with the other icons',
        );
      }
    }
    if (texts > 0 && !_saidTexts) {
      final count = pins.where(
        (pin) => switch (pin.label) {
          final String label =>
            atlas.textCell(label) == null && atlas.iconCell(pin.icon) != null,
          null => false,
        },
      );
      if (count.isNotEmpty) {
        _saidTexts = true;
        debugPrint(
          'flutter_gpu_map: ${markers(count.length)} drawn without their '
          'texts, which do not fit into one picture of '
          '${MarkerAtlas.maxSide} pixels a side with the icons and the other '
          'texts',
        );
      }
    }
  }

  Future<void> _buildAtlas(_AtlasRequest request) async {
    _building = true;
    try {
      final atlas = await MarkerAtlas.build(
        icons: request.icons,
        texts: request.texts,
        style: request.style,
        pixelRatio: request.ratio,
      );
      if (!isAttached) return;
      _built = atlas;
      _failed = null;
    } catch (error, stack) {
      _failed = request;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while drawing the pictures of markers'),
        ),
      );
    } finally {
      _building = false;
      if (isAttached) host.requestFrame();
    }
  }

  /// Keeps the origin of the set near the camera, where 32-bit floats are
  /// exact to a fraction of a pixel, and works out where it is in the
  /// scene.
  void _keepOriginNear(MapViewport viewport) {
    var (x, z) = _originOf(viewport);
    final reach = math.min(
      WebMercator.worldSize / 8,
      viewport.unitsPerPixel * (1 << 20),
    );
    if (x.abs() > reach || z.abs() > reach) {
      final cx = viewport.centerX;
      _set.rebase(cx - cx.floorToDouble(), viewport.centerY);
      (x, z) = _originOf(viewport);
    }
    _originX = x;
    _originZ = z;
  }

  /// Where the origin of the set is in the scene of [viewport]: in the copy
  /// of the world nearest to the camera.
  (double, double) _originOf(MapViewport viewport) {
    var dx = _set.originX - viewport.centerX;
    dx -= dx.roundToDouble();
    return (
      dx * WebMercator.worldSize,
      -(_set.originY - viewport.centerY) * WebMercator.worldSize,
    );
  }

  /// Puts the markers on the ground: new ones and those that jumped at
  /// once, all of them again when the ground is another one or changed, and
  /// while the view moves or the terrain loads, at most every 0.4 s.
  void _followGround(MapViewport viewport) {
    final ground = viewport.terrain;
    if (ground == null) {
      if (_ground != null) {
        _ground = null;
        _set.setHeights((_, _) => 0);
      }
      return;
    }
    double heightAt(double x, double z) =>
        viewport.sceneHeightAt(_originX + x, _originZ + z);
    _set.groundNew(heightAt);
    final change = switch (ground) {
      final ChangingGround changing => changing.groundChange,
      _ => null,
    };
    final loading = switch (host.terrain) {
      final TerrainProvider terrain => terrain.isLoading,
      _ => false,
    };
    final asked = identical(ground, _ground);
    final stale =
        change != _groundChange ||
        viewport.camera != _heightsView ||
        loading ||
        _groundWasLoading;
    if (asked && !stale) return;
    if (asked && _clock - _heightsAt < 0.4) {
      // Asked a moment ago: come back.
      host.requestFrame();
      return;
    }
    _ground = ground;
    _groundChange = change;
    _heightsView = viewport.camera;
    _heightsAt = _clock;
    _groundWasLoading = loading;
    _set.setHeights(
      heightAt,
      // A marker keeps its place over small changes of the ground.
      tolerance: viewport.unitsPerPixel * 0.5,
    );
  }

  /// Gives [material] the picture of [atlas], made into a texture the first
  /// time.
  void _bind(PreprocessedMaterial material, MarkerAtlas atlas) {
    if (_texture case (final bound, _) when identical(bound, atlas)) return;
    final texture = Texture2D.fromPixels(
      atlas.pixels,
      atlas.width,
      atlas.height,
      content: TextureContent.data,
      sampling: const TextureSampling(
        mipmaps: false,
        addressMode: gpu.SamplerAddressMode.clampToEdge,
      ),
    );
    _texture = (atlas, texture);
    // On the GPU now; the set needs only the cells.
    atlas.releasePixels();
    material.parameters.setTexture(
      'atlas',
      texture.gpuTexture,
      sampler: texture.sampledSampler,
    );
  }

  /// Sends what changed in the set to the GPU.
  void _upload(PreprocessedMaterial material) {
    final set = _set;
    final quads = set.quads;
    final geometry = _geometry;
    if (geometry == null) {
      _geometry = MeshGeometry.fromArrays(
        positions: quads.positions,
        normals: quads.corners,
        texCoords: quads.uvs,
        tangents: quads.directions,
        colors: quads.colors,
        indices: set.indices,
        storage: GeometryStorage.updatable,
      );
      _node.mesh = Mesh(_geometry!, material);
    } else if (set.rebuildNeeded) {
      geometry.rebuild(
        positions: quads.positions,
        normals: quads.corners,
        texCoords: quads.uvs,
        tangents: quads.directions,
        colors: quads.colors,
        indices: set.indices,
      );
    } else {
      if (set.positionsDirty) geometry.updatePositions(quads.positions);
      if (set.shapesDirty) {
        geometry
          ..updateNormals(quads.corners)
          ..updateTexCoords(quads.uvs);
      }
      if (set.directionsDirty) geometry.updateTangents(quads.directions);
      if (set.colorsDirty) geometry.updateColors(quads.colors);
    }
    set
      ..rebuildNeeded = false
      ..positionsDirty = false
      ..shapesDirty = false
      ..directionsDirty = false
      ..colorsDirty = false;
  }

  /// Sends the fades the placement moved on to the GPU.
  void _uploadColors() {
    final geometry = _geometry;
    if (geometry == null || _set.rebuildNeeded || _set.length == 0) return;
    geometry.updateColors(_set.quads.colors);
    _set.colorsDirty = false;
  }

  MapFeatureHit _hitOf(int index, MapViewport viewport, double ox, double oz) {
    final pin = _set.pinAt(index);
    final sprite = _set.sprites[index];
    final x = ox + sprite.x, y = sprite.y, z = oz + sprite.z;
    final position = viewport.sceneToLatLng(x, z);
    final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
    final properties = {...pin.properties, 'label': ?pin.label};
    // Its place in the list the set shows, and the pin drawn there, which
    // `MarkerLayer.markerOf` gives back also while the set waits for a
    // new picture.
    final feature = MapFeature.point(
      pin.position,
      properties: properties,
      id: index,
    );
    MarkerLayer.drawnPins[feature] = pin;
    return MapFeatureHit(
      layer: layer,
      position: position,
      altitude: y * metersPerUnit,
      distance: viewport.distanceTo(x, y, z) * metersPerUnit,
      overlay: true,
      styleLayer: _hitStyle,
      geometryType: GeometryType.point,
      properties: properties,
      id: index,
      feature: feature,
    );
  }

  @override
  MapHit? hitTest(MapViewport viewport, Offset point) {
    if (!isAttached || _inUse == null) return null;
    final (ox, oz) = _originOf(viewport);
    final order = _set.drawOrder;
    // The one drawn last is on top.
    for (var k = order.length - 1; k >= 0; k--) {
      final i = order[k];
      // Not drawn: not shown by the placement, or not seen.
      if (_set.shown[i] == 0 || _set.pinAt(i).opacity <= 0) continue;
      final sprite = _set.sprites[i];
      if (!LabelPlacer.mayCover(sprite, ox, oz, viewport, point, 2)) continue;
      final measured = LabelPlacer.measure(sprite, ox, oz, viewport);
      if (measured == null || !LabelPlacer.covers(measured, point, 2)) {
        continue;
      }
      return _hitOf(i, viewport, ox, oz);
    }
    return null;
  }

  @override
  List<MapHit> featuresIn(MapViewport viewport, Rect area) {
    if (!isAttached || _inUse == null) return const [];
    final (ox, oz) = _originOf(viewport);
    final hits = <MapHit>[];
    for (final i in _set.drawOrder.reversed) {
      if (_set.shown[i] == 0 || _set.pinAt(i).opacity <= 0) continue;
      final measured = LabelPlacer.measure(_set.sprites[i], ox, oz, viewport);
      if (measured == null || !LabelPlacer.overlaps(measured.boxes, area)) {
        continue;
      }
      hits.add(_hitOf(i, viewport, ox, oz));
    }
    return hits;
  }

  @override
  void dispose() {
    _node
      ..visible = false
      ..mesh = null;
    _geometry = null;
    _texture = null;
    super.dispose();
  }
}

/// What a picture of markers is made for.
typedef _AtlasRequest = ({
  Set<MarkerIcon> icons,
  Set<String> texts,
  MarkerTextStyle style,
  double ratio,
});

extension on _AtlasRequest {
  /// Whether this asks for the same picture as [other].
  bool isFor(_AtlasRequest other) =>
      style == other.style &&
      ratio == other.ratio &&
      setEquals(icons, other.icons) &&
      setEquals(texts, other.texts);
}
