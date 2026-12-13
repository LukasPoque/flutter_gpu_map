import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/tile_mesh.dart';
import '../layers/contour_layer.dart';
import '../layers/map_layer.dart';
import '../terrain/contours.dart';
import '../terrain/elevation_tile.dart';
import '../terrain/terrain_grid.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_fetcher.dart';
import 'fmat_template.dart';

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
}

class _Slot {
  _Slot(FmatTemplate template) : material = template.create();

  final Node node = Node(name: 'contours');
  final PreprocessedMaterial material;
  final Vector4 clip = Vector4(0, 0, 1, 1);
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

  /// The deepest tiles lines are traced for; closer views reuse them.
  static const int _maxTileZoom = 14;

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
  int _generation = 0;
  TerrainProvider? _terrain;
  int _surfaceVersion = 0;

  final _dem = <TileId, _Dem>{};
  final _tiles = <TileId, _ContourTile>{};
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
        oldLayer.majorWidth != layer.majorWidth) {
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

  Future<void> _loadMaterial() async {
    try {
      final template = await FmatTemplate.load('flat');
      if (!isAttached) return;
      _template = template;
      host.requestFrame();
    } catch (error, stack) {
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
    if (template == null ||
        source == null ||
        viewport.camera.zoom < layer.minZoom) {
      _releaseAll();
      return;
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
    final draws = <_DrawKey>{};
    var waiting = false;
    for (final covered in cover) {
      final id = covered.id;
      final own = _tiles[id];
      if (own != null && own.ready) {
        draws.add((covered.wrap, own, id));
        continue;
      }
      if (own == null && _schedule(source, id)) waiting = true;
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
    for (final key in draws) {
      final (wrap, tile, target) = key;
      tile.lastUsedFrame = _frame;
      var slot = _slots[key];
      if (slot == null) {
        slot = _freeSlots.isNotEmpty
            ? _freeSlots.removeLast()
            : _newSlot(template);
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
      slot.material.parameters
        ..setFloat('zoom_t', 0)
        ..setFloat('units_per_pixel', viewport.unitsPerPixel)
        ..setFloat('opacity', layer.opacity)
        // Lines fade out toward the horizon rather than into a fog color.
        ..setFloat('fade_out', 1)
        ..setVec2('fog_range', fogRange);
    }

    if (waiting) host.requestFrame();
    if (_frame % 30 == 0) _evict();
  }

  _Slot _newSlot(FmatTemplate template) {
    final slot = _Slot(template);
    slot.node.renderOrder = groundRenderOrder;
    node.add(slot.node);
    return slot;
  }

  void _release(_Slot slot) {
    slot.node
      ..visible = false
      ..mesh = null;
    _freeSlots.add(slot);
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
    final terrain = _terrain?.gridFor(id);
    if (terrain != null && !terrain.isFinal) return false;
    if (_activeBuilds < _maxConcurrentBuilds) {
      _build(id, demId, heights, terrain);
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
      if (dem.failures == 1) debugPrint('flutter_gpu_map: $error');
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
  ) async {
    final tile = _tiles[id] = _ContourTile(id, _generation);
    _activeBuilds++;
    try {
      final job = ContourBuildJob(
        tile: id,
        heights: sampleHeights(id, _cells, demId, dem),
        cells: _cells,
        interval: layer.interval ?? contourIntervalFor(id.z),
        majorEvery: layer.majorEvery,
        color: _linear(layer.color),
        majorColor: _linear(layer.majorColor),
        width: layer.width,
        majorWidth: layer.majorWidth,
        terrain: terrain,
      );
      final data = kIsWeb
          ? buildContourMesh(job)
          : await compute(
              buildContourMesh,
              job,
              debugLabel: 'flutter_gpu_map contours $id',
            );
      if (!isAttached || !identical(_tiles[id], tile)) return;
      _upload(tile, data, terrain);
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
