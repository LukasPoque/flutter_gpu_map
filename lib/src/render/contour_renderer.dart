import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/tile_mesh.dart';
import '../labels/label_atlas.dart';
import '../labels/label_placer.dart';
import '../labels/label_set.dart';
import '../layers/contour_layer.dart';
import '../layers/map_event.dart';
import '../layers/map_layer.dart';
import '../style/map_style.dart';
import '../style/style_layer.dart';
import '../style/zoom_value.dart';
import '../terrain/contours.dart';
import '../terrain/elevation_tile.dart';
import '../terrain/terrain_grid.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_fetcher.dart';
import '../tiles/tile_source.dart';
import 'fmat_template.dart';
import 'globe_parameters.dart';

/// One elevation tile and the state of its download.
class _Dem {
  ElevationTile? tile;
  bool loading = true;
  bool failed = false;
  int failures = 0;
  double retryAt = 0;
  int lastUsedFrame = 0;
}

/// The contour lines of one tile, on the GPU.
class _ContourTile {
  _ContourTile(this.id, this.generation);

  final TileId id;
  final int generation;
  bool ready = false;
  MeshGeometry? mesh;
  int lastUsedFrame = 0;

  /// Where heights may be written, waiting to be drawn into [labels].
  List<LabelCandidate>? pendingLabels;
  LabelSet? labels;

  /// The elevation tiles across the edges of this tile's own that were not
  /// there when the lines were traced, so that the lines stop at the last
  /// pixel of their own data. When one arrives the lines are traced again.
  List<ElevationNeighbor> open = const [];
}

class _Slot {
  _Slot(FmatTemplate template, FmatTemplate labelTemplate)
    : material = template.create(),
      labelMaterial = labelTemplate.create();

  final Node node = Node(name: 'contours');
  final Node labelNode = Node(name: 'contour heights');
  final PreprocessedMaterial material;
  final PreprocessedMaterial labelMaterial;
  final Vector4 clip = Vector4(0, 0, 1, 1);

  /// The heights [labelNode] draws.
  LabelSet? labels;
}

typedef _DrawKey = (int wrap, _ContourTile source, TileId target);

/// Draws a [ContourLayer]: downloads elevation tiles, traces their contour
/// lines off the UI thread, and keeps one line mesh per visible tile.
class ContourRenderer extends MapLayerRenderer<ContourLayer> {
  /// Creates the renderer of [layer].
  ContourRenderer(super.layer) {
    _fetcher = TileFetcher(client: layer.httpClient);
    node.name = 'contours';
  }

  /// Squares per side of the height field a tile's lines are traced on.
  static const int _cells = 128;

  /// The deepest tiles lines are traced for; closer views reuse them. The
  /// elevation data ends several zooms before, but tiles of the zoom of the
  /// view keep the heights on the lines as far apart on the screen as on a
  /// wider view.
  static const int _maxTileZoom = 19;

  static const int _maxConcurrentLoads = 4;
  static const int _maxConcurrentBuilds = 2;
  static const int _maxTiles = 120;
  static const int _maxDem = 24;

  late TileFetcher _fetcher;
  ResolvedTileSource? _source;
  bool _resolving = false;
  double _resolveRetryAt = 0;
  int _resolveFailures = 0;

  FmatTemplate? _template;
  FmatTemplate? _labelTemplate;
  int _generation = 0;

  // The heights on the lines: drawn like the names along streets.
  final LabelPlacer _placer = LabelPlacer();
  bool _buildingLabels = false;
  double _lastPlacement = -1;
  Object? _lastPlacementView;
  int _placedSetsVersion = 0;
  int _lastPlacedSetsVersion = -1;
  TerrainProvider? _terrain;
  int _surfaceVersion = 0;

  final _dem = <TileId, _Dem>{};
  final _tiles = <TileId, _ContourTile>{};

  /// The tiles of this frame.
  var _wanted = <TileId>{};
  final _stale = <_ContourTile>[];
  final _slots = <_DrawKey, _Slot>{};
  final _freeSlots = <_Slot>[];

  int _activeLoads = 0;
  int _activeBuilds = 0;
  int _frame = 0;
  double _clock = 0;

  @override
  String? get attribution => _source?.attribution ?? layer.source.attribution;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    // The map's cache, unless the layer brings a client of its own.
    if (layer.httpClient == null && host.httpClient != null) {
      _fetcher.close();
      _fetcher = TileFetcher(client: host.httpClient);
    }
    _loadMaterial();
    _resolveSource();
  }

  @override
  void didUpdateLayer(ContourLayer oldLayer) {
    if (!identical(oldLayer.httpClient, layer.httpClient)) {
      _fetcher.close();
      _fetcher = TileFetcher(client: layer.httpClient ?? host.httpClient);
    }
    if (oldLayer.source != layer.source) {
      _dem.clear();
      _source = null;
      _resolveFailures = 0;
      _resolveRetryAt = 0;
      _resolveSource();
      _restyle();
      host.layerMetadataChanged();
    } else if (oldLayer.interval != layer.interval ||
        oldLayer.majorEvery != layer.majorEvery ||
        oldLayer.color != layer.color ||
        oldLayer.majorColor != layer.majorColor ||
        oldLayer.width != layer.width ||
        oldLayer.majorWidth != layer.majorWidth ||
        oldLayer.labels != layer.labels ||
        oldLayer.labelAllFromZoom != layer.labelAllFromZoom ||
        oldLayer.labelSize != layer.labelSize ||
        oldLayer.labelColor != layer.labelColor ||
        oldLayer.labelHaloColor != layer.labelHaloColor ||
        oldLayer.labelFontFamily != layer.labelFontFamily) {
      _restyle();
    }
    host.requestFrame();
  }

  /// Builds every tile again; the old meshes stay on screen meanwhile.
  void _restyle() {
    _generation++;
    _stale.addAll(_tiles.values.where((t) => t.ready));
    _tiles.clear();
  }

  bool _materialFailed = false;
  bool _loading = true;

  @override
  bool get isLoading => _loading;

  // The elevation source that was last reported ready.
  ResolvedTileSource? _readySource;

  Future<void> _loadMaterial() async {
    try {
      final template = await FmatTemplate.load('flat');
      final labelTemplate = await FmatTemplate.load('label');
      if (!isAttached) return;
      _template = template;
      _labelTemplate = labelTemplate;
      host.requestFrame();
    } catch (error, stack) {
      _materialFailed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the contour material'),
        ),
      );
    }
  }

  Future<void> _resolveSource() async {
    if (_resolving || !isAttached) return;
    _resolving = true;
    final requested = layer.source;
    try {
      final resolved = await _fetcher.resolve(requested);
      if (!isAttached || requested != layer.source) return;
      _source = resolved;
      _resolveFailures = 0;
      host
        ..layerMetadataChanged()
        ..requestFrame();
    } catch (error) {
      if (!isAttached || requested != layer.source) return;
      _resolveFailures++;
      _resolveRetryAt = _clock + _backoff(_resolveFailures);
      debugPrint('flutter_gpu_map: could not read elevation source: $error');
      if (_resolveFailures == 1) {
        host.report(MapLoadError.of(error, layer: layer));
      }
      host.requestFrame();
    } finally {
      _resolving = false;
    }
  }

  static double _backoff(int failures) =>
      (1 << (failures - 1).clamp(0, 5)).toDouble();

  @override
  void frame(MapFrame frame) {
    _frame++;
    _clock += frame.deltaSeconds;
    final template = _template;
    final source = _source;
    if (source == null && !_resolving) {
      if (_clock >= _resolveRetryAt) {
        _resolveSource();
      } else {
        host.requestFrame();
      }
    }
    final viewport = frame.viewport;
    final labelTemplate = _labelTemplate;
    // A source that failed is not waited for; it is tried again later.
    _loading =
        viewport.camera.zoom >= layer.minZoom &&
        ((source == null && (_resolving || _resolveFailures == 0)) ||
            (template == null && !_materialFailed));
    if (template == null ||
        labelTemplate == null ||
        source == null ||
        viewport.camera.zoom < layer.minZoom) {
      _releaseAll();
      return;
    }
    if (!identical(_readySource, source)) {
      _readySource = source;
      host.report(MapLayerReady(layer));
    }

    final terrain = switch (host.terrain) {
      final TerrainProvider provider => provider,
      _ => null,
    };
    final surfaceVersion = terrain?.surfaceVersion ?? 0;
    if (!identical(terrain, _terrain) || surfaceVersion != _surfaceVersion) {
      _terrain = terrain;
      _surfaceVersion = surfaceVersion;
      _restyle();
    }

    final cover = viewport.coverTiles(minZoom: 0, maxZoom: _maxTileZoom);
    _wanted = {for (final covered in cover) covered.id};
    final draws = <_DrawKey>{};
    var waiting = false;
    var pending = false;
    for (final covered in cover) {
      final id = covered.id;
      var own = _tiles[id];
      if (own != null && own.ready && _neighborsCame(own)) {
        // Its lines can now be traced up to the tile beside it. The old
        // ones stay on screen meanwhile.
        _stale.add(own);
        _tiles.remove(id);
        own = null;
      }
      if (own != null && own.ready) {
        draws.add((covered.wrap, own, id));
        continue;
      }
      if (own != null) {
        // Its lines are being traced.
        pending = true;
      } else if (_schedule(source, id)) {
        // Its elevation tile failed: not waited for.
        waiting = true;
      } else if (!(_tiles[id]?.ready ?? false)) {
        pending = true;
      }
      // Meanwhile: this tile as it was drawn before, or the part of a
      // loaded ancestor.
      final previous = _stale.where((t) => t.id == id).firstOrNull;
      if (previous != null) {
        draws.add((covered.wrap, previous, id));
        continue;
      }
      for (var z = id.z - 1; z >= 0 && z >= id.z - 4; z--) {
        final ancestor = _tiles[id.ancestorAt(z)];
        if (ancestor != null && ancestor.ready) {
          draws.add((covered.wrap, ancestor, id));
          break;
        }
      }
    }

    _slots.removeWhere((key, slot) {
      if (draws.contains(key)) return false;
      _release(slot);
      return true;
    });
    final depthLayer = terrain == null ? 0 : 1;
    final depthBias = terrain == null ? 0.0 : viewport.unitsPerPixel * 1.5;
    final fogRange = Vector2(viewport.fadeDistance, viewport.horizonDistance);
    final right = Vector3(viewport.rightX, 0, viewport.rightZ);
    final up = Vector3(viewport.upX, viewport.upY, viewport.upZ);
    final view = Vector3(viewport.viewX, viewport.viewY, viewport.viewZ);
    final placed = <PlacedTile>[];
    var animating = false;
    for (final key in draws) {
      final (wrap, tile, target) = key;
      tile.lastUsedFrame = _frame;
      var slot = _slots[key];
      if (slot == null) {
        slot = _freeSlots.isNotEmpty
            ? _freeSlots.removeLast()
            : _newSlot(template, labelTemplate);
        _slots[key] = slot;
        final d = target.z - tile.id.z;
        final n = (1 << d).toDouble();
        final lx = target.x - (tile.id.x << d);
        final ly = target.y - (tile.id.y << d);
        slot.clip.setValues(lx / n, 1 - (ly + 1) / n, (lx + 1) / n, 1 - ly / n);
        final mesh = tile.mesh;
        slot.node
          ..mesh = mesh == null ? null : Mesh(mesh, slot.material)
          ..visible = mesh != null;
        slot.material.parameters
          ..setFloat('inv_tile_size', 1 / WebMercator.tileSizeUnits(tile.id.z))
          ..setVec4('clip', slot.clip);
      }
      final n = 1 << tile.id.z;
      slot.node.position = Vector3(
        ((tile.id.x + 0.5) / n + wrap - viewport.centerX) *
            WebMercator.worldSize,
        0,
        -((tile.id.y + 0.5) / n - viewport.centerY) * WebMercator.worldSize,
      );
      slot.material
        ..depthLayer = depthLayer
        ..depthBias = depthBias;
      setGlobe(slot.material, viewport.globe);
      slot.node.frustumCulled = viewport.globe.isFlat;
      slot.material.parameters
        ..setFloat('zoom_t', 0)
        ..setFloat('units_per_pixel', viewport.unitsPerPixel)
        ..setFloat('opacity', layer.opacity)
        // Lines fade out toward the horizon rather than into a fog color.
        ..setFloat('fade_out', 1)
        ..setVec2('fog_range', fogRange);

      // Heights are written by the tile that owns the lines, not by one
      // standing in for a part of it, so that none appears twice.
      final labels = target == tile.id ? tile.labels : null;
      if (!identical(slot.labels, labels)) {
        slot.labels = labels;
        slot.labelNode
          ..mesh = labels == null
              ? null
              : Mesh(labels.geometry, slot.labelMaterial)
          ..visible = labels != null;
        if (labels != null) {
          slot.labelMaterial.parameters.setTexture(
            'atlas',
            labels.texture.gpuTexture,
            sampler: labels.texture.sampledSampler,
          );
        }
        _placedSetsVersion++;
      }
      slot.labelNode.position = slot.node.position;
      if (labels != null) {
        placed.add(
          PlacedTile(labels, slot.node.position.x, slot.node.position.z),
        );
        // The numbers keep their size on screen: laid along their lines
        // again for this zoom.
        labels.layout(viewport.unitsPerPixel, viewport.rightX, viewport.rightZ);
        setGlobe(slot.labelMaterial, viewport.globe);
        slot.labelMaterial.parameters
          ..setFloat('units_per_pixel', viewport.unitsPerPixel)
          ..setFloat('camera_distance', viewport.distance)
          ..setFloat('opacity', layer.opacity)
          ..setVec3('camera_right', right)
          ..setVec3('camera_up', up)
          ..setVec3('view_direction', view);
      } else if (target == tile.id &&
          tile.pendingLabels != null &&
          !_buildingLabels) {
        _buildLabels(tile, frame.pixelRatio);
      }
    }

    // Which heights fit beside each other is worked out again when the
    // view or the set of them changed, but not more often than the eye
    // can follow.
    final cameraState = viewport.camera;
    if (placed.isNotEmpty &&
        (_lastPlacedSetsVersion != _placedSetsVersion ||
            (cameraState != _lastPlacementView &&
                _clock - _lastPlacement > 0.08))) {
      _placer.place(placed, viewport);
      _lastPlacement = _clock;
      _lastPlacementView = cameraState;
      _lastPlacedSetsVersion = _placedSetsVersion;
    } else if (placed.isNotEmpty && cameraState != _lastPlacementView) {
      animating = true;
    }
    final seen = <LabelSet>{};
    for (final tile in placed) {
      if (seen.add(tile.labels) && tile.labels.advance(frame.deltaSeconds)) {
        animating = true;
      }
    }

    if (waiting || animating) host.requestFrame();
    _loading = pending || animating;
    if (_frame % 30 == 0) _evict();
  }

  _Slot _newSlot(FmatTemplate template, FmatTemplate labelTemplate) {
    final slot = _Slot(template, labelTemplate);
    slot.node.renderOrder = groundRenderOrder;
    slot.labelNode
      ..renderOrder = overlayRenderOrder
      ..frustumCulled = false
      ..visible = false;
    node
      ..add(slot.node)
      ..add(slot.labelNode);
    return slot;
  }

  void _release(_Slot slot) {
    slot.node
      ..visible = false
      ..mesh = null;
    slot.labelNode
      ..visible = false
      ..mesh = null;
    if (slot.labels != null) {
      slot.labels = null;
      _placedSetsVersion++;
    }
    _freeSlots.add(slot);
  }

  /// How the heights are written: the style the label atlas draws with.
  MapStyle get _labelStyle => MapStyle(
    name: 'contour heights',
    source: const VectorTileSource.xyz(''),
    layers: [
      SymbolStyle(
        id: 'contour-heights',
        sourceLayer: 'contours',
        textProperties: const ['height'],
        placement: SymbolPlacement.line,
        size: ZoomDouble(layer.labelSize),
        color: ZoomColor(layer.labelColor),
        haloColor: ZoomColor(layer.labelHaloColor),
        fontFamily: layer.labelFontFamily,
        // Wide enough to interrupt the line under the number.
        haloWidth: const ZoomDouble(2.4),
        fontWeight: 500,
        padding: 4,
      ),
    ],
  );

  /// Draws the heights of [tile] into an atlas.
  Future<void> _buildLabels(_ContourTile tile, double pixelRatio) async {
    final candidates = tile.pendingLabels;
    if (candidates == null) return;
    tile.pendingLabels = null;
    _buildingLabels = true;
    try {
      final atlas = await buildLabelAtlas(
        candidates,
        _labelStyle,
        tile.id.z,
        pixelRatio: pixelRatio,
        maxLabels: 96,
      );
      if (atlas == null || !isAttached) return;
      tile.labels = LabelSet(atlas);
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription(
            'while drawing the contour heights of tile ${tile.id}',
          ),
        ),
      );
    } finally {
      _buildingLabels = false;
      if (isAttached) host.requestFrame();
    }
  }

  void _releaseAll() {
    if (_slots.isEmpty) return;
    _slots.values.forEach(_release);
    _slots.clear();
  }

  /// Starts what tile [id] still needs: its elevation tile, then its lines.
  /// Returns whether a failed download is waiting to be retried.
  bool _schedule(ResolvedTileSource source, TileId id) {
    // 128 heights per side: the elevation tile one zoom up.
    final demZoom = math.min(
      math.max(id.z - 1, source.minZoom),
      math.max(source.minZoom, source.maxZoom),
    );
    if (demZoom > id.z) {
      _tiles[id] = _ContourTile(id, _generation)..ready = true;
      return false;
    }
    final demId = id.ancestorAt(demZoom);
    var dem = _dem[demId];
    if (dem == null) {
      if (_activeLoads >= _maxConcurrentLoads) return false;
      dem = _dem[demId] = _Dem();
      _load(source, demId, dem);
      return false;
    }
    dem.lastUsedFrame = _frame;
    if (dem.loading) return false;
    if (dem.failed) {
      if (_clock < dem.retryAt) return true;
      if (_activeLoads < _maxConcurrentLoads) _load(source, demId, dem);
      return false;
    }
    final heights = dem.tile;
    if (heights == null || heights.min == heights.max) {
      // No data, or all at one height: no lines.
      _tiles[id] = _ContourTile(id, _generation)..ready = true;
      return false;
    }
    // The ground along an edge of the elevation tile is known only together
    // with the tile across it: without, the lines of two map tiles would
    // not meet there.
    final around = <(int, int), ElevationTile>{};
    final open = <ElevationNeighbor>[];
    var pending = false;
    for (final neighbor in elevationNeighbors(id, demId)) {
      var other = _dem[neighbor.dem];
      if (other == null) {
        // Asked for only when the tile across the edge is drawn too, which
        // needs these heights anyway.
        if (!_wanted.contains(neighbor.beside)) {
          open.add(neighbor);
          continue;
        }
        if (_activeLoads >= _maxConcurrentLoads) {
          pending = true;
          continue;
        }
        other = _dem[neighbor.dem] = _Dem();
        _load(source, neighbor.dem, other);
      }
      other.lastUsedFrame = _frame;
      if (other.loading) {
        pending = true;
      } else if (other.tile case final loaded?) {
        around[(neighbor.dx, neighbor.dy)] = loaded;
      } else if (other.failed) {
        open.add(neighbor);
      }
    }
    if (pending) return false;
    final terrain = _terrain?.gridFor(id);
    if (terrain != null && !terrain.isFinal) return false;
    if (_activeBuilds < _maxConcurrentBuilds) {
      _build(id, demId, heights, terrain, around, open);
    }
    return false;
  }

  /// Whether elevation that [tile] was traced without is there now, or is
  /// about to be asked for because the tile across that edge is drawn.
  bool _neighborsCame(_ContourTile tile) {
    for (final neighbor in tile.open) {
      final dem = _dem[neighbor.dem];
      if (dem == null ? _wanted.contains(neighbor.beside) : dem.tile != null) {
        return true;
      }
    }
    return false;
  }

  Future<void> _load(ResolvedTileSource source, TileId id, _Dem dem) async {
    dem
      ..loading = true
      ..failed = false;
    _activeLoads++;
    final fetcher = _fetcher;
    final encoding = layer.source.encoding;
    try {
      final bytes = await fetcher.fetch(source, id);
      if (bytes != null && isAttached) {
        try {
          // The sea stays flat even where the data holds the sea floor.
          dem.tile = await decodeElevationImage(bytes, encoding, 0);
        } on Object {
          debugPrint('flutter_gpu_map: could not decode elevation tile $id');
          if (isAttached) {
            host.report(
              MapLoadError(
                message: 'could not decode elevation tile $id',
                layer: layer,
              ),
            );
          }
        }
      }
      dem
        ..loading = false
        ..failures = 0;
    } catch (error) {
      dem
        ..loading = false
        ..failed = true
        ..failures += 1
        ..retryAt = _clock + _backoff(dem.failures);
      if (dem.failures == 1) {
        debugPrint('flutter_gpu_map: $error');
        if (isAttached) host.report(MapLoadError.of(error, layer: layer));
      }
    } finally {
      _activeLoads--;
      if (isAttached) host.requestFrame();
    }
  }

  static List<double> _linear(Color color) => [
    contourLinear(color.r),
    contourLinear(color.g),
    contourLinear(color.b),
    color.a,
  ];

  Future<void> _build(
    TileId id,
    TileId demId,
    ElevationTile dem,
    TerrainGrid? terrain,
    Map<(int, int), ElevationTile> around,
    List<ElevationNeighbor> open,
  ) async {
    final tile = _tiles[id] = _ContourTile(id, _generation)..open = open;
    _activeBuilds++;
    try {
      final job = ContourBuildJob(
        tile: id,
        heights: sampleHeights(
          id,
          _cells,
          demId,
          dem,
          neighbors: around.isEmpty ? null : (dx, dy) => around[(dx, dy)],
        ),
        cells: _cells,
        interval: layer.interval ?? contourIntervalFor(id.z),
        majorEvery: layer.majorEvery,
        color: _linear(layer.color),
        majorColor: _linear(layer.majorColor),
        width: layer.width,
        majorWidth: layer.majorWidth,
        terrain: terrain,
        labelSize: layer.labels ? layer.labelSize : 0,
        labelAll: id.z >= layer.labelAllFromZoom,
      );
      final data = kIsWeb
          ? buildContourMesh(job)
          : await compute(
              buildContourMesh,
              job,
              debugLabel: 'flutter_gpu_map contours $id',
            );
      if (!isAttached || !identical(_tiles[id], tile)) return;
      _upload(tile, data.mesh, terrain);
      if (data.labels.isNotEmpty) tile.pendingLabels = data.labels;
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while tracing contours of tile $id'),
        ),
      );
    } finally {
      _activeBuilds--;
      tile.ready = true;
      // The stand-in from before a restyle has done its job.
      _stale.removeWhere((t) => t.id == id);
      if (isAttached) host.requestFrame();
    }
  }

  void _upload(_ContourTile tile, FlatMeshData data, TerrainGrid? terrain) {
    if (data.isEmpty) return;
    final half = WebMercator.tileSizeUnits(tile.id.z) / 2;
    tile.mesh = MeshGeometry.fromArrays(
      positions: data.positions,
      normals: data.extrusions,
      texCoords: data.widths,
      texCoords1: data.slopes,
      tangents: data.lineInfo,
      colors: data.colors,
      indices: data.indices,
      bounds: Aabb3.minMax(
        Vector3(-half, (terrain?.minHeight ?? 0) - 1, -half),
        Vector3(half, (terrain?.maxHeight ?? 0) + 1, half),
      ),
      retainCpuData: false,
    );
  }

  void _evict() {
    _stale.removeWhere((t) => t.lastUsedFrame < _frame - 60);
    if (_dem.length > _maxDem) {
      final old = [
        for (final entry in _dem.entries)
          if (!entry.value.loading && entry.value.lastUsedFrame < _frame - 2)
            entry,
      ]..sort((a, b) => a.value.lastUsedFrame.compareTo(b.value.lastUsedFrame));
      for (final entry in old.take(_dem.length - _maxDem * 3 ~/ 4)) {
        _dem.remove(entry.key);
      }
    }
    if (_tiles.length > _maxTiles) {
      final old = [
        for (final tile in _tiles.values)
          if (tile.ready && tile.lastUsedFrame < _frame - 2) tile,
      ]..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
      for (final tile in old.take(_tiles.length - _maxTiles * 3 ~/ 4)) {
        _tiles.remove(tile.id);
      }
    }
  }

  @override
  void dispose() {
    _releaseAll();
    _tiles.clear();
    _stale.clear();
    _dem.clear();
    _fetcher.close();
    super.dispose();
  }
}
