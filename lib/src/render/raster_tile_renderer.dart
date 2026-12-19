import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../layers/map_event.dart';
import '../layers/map_layer.dart';
import '../terrain/terrain_grid.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_fetcher.dart';
import 'fmat_template.dart';
import 'globe_parameters.dart';
import 'image_tile_layer.dart';

/// The part of the image of tile [source] that shows tile [target], which is
/// [source] itself or one of its descendants: offset `u, v` and size `w, h`
/// in texture coordinates (`v` grows south, like image rows).
({double u, double v, double w, double h}) rasterUvRect(
  TileId source,
  TileId target,
) {
  assert(target.isDescendantOrSelf(source));
  final d = target.z - source.z;
  final n = (1 << d).toDouble();
  return (
    u: (target.x - (source.x << d)) / n,
    v: (target.y - (source.y << d)) / n,
    w: 1 / n,
    h: 1 / n,
  );
}

/// The zoom offset a tile grid of [tileSize] pixel tiles needs in
/// `MapViewport.coverTiles`, including the half level that makes image tiles
/// switch where they are scaled least.
double rasterZoomOffset(int tileSize) =>
    math.log(WebMercator.tileSize / tileSize) / math.ln2 + 0.5;

/// A square of side 1 on the ground around the origin, with `uv` running
/// from the north-west corner: what an image is drawn on over one tile
/// where there is no terrain. It is a grid of small squares rather than one
/// large one, so that it can bend with the globe.
MeshGeometry groundQuadMesh() {
  const cells = 16;
  const side = cells + 1;
  final positions = Float32List(side * side * 3);
  final normals = Float32List(side * side * 3);
  final uvs = Float32List(side * side * 2);
  for (var j = 0; j < side; j++) {
    for (var i = 0; i < side; i++) {
      final v = j * side + i;
      positions[v * 3] = i / cells - 0.5;
      positions[v * 3 + 2] = 0.5 - j / cells;
      normals[v * 3 + 1] = 1;
      uvs[v * 2] = i / cells;
      uvs[v * 2 + 1] = j / cells;
    }
  }
  final indices = <int>[];
  for (var j = 0; j < cells; j++) {
    for (var i = 0; i < cells; i++) {
      final v = j * side + i;
      indices
        ..addAll([v, v + 1, v + side + 1])
        ..addAll([v, v + side + 1, v + side]);
    }
  }
  return MeshGeometry.fromArrays(
    positions: positions,
    normals: normals,
    texCoords: uvs,
    indices: indices,
    bounds: Aabb3.minMax(Vector3(-0.5, -0.01, -0.5), Vector3(0.5, 0.01, 0.5)),
    retainCpuData: false,
  );
}

/// One tile's image and the state of its download.
class _RasterTile {
  _RasterTile(this.id);

  final TileId id;
  Texture2D? texture;
  bool loading = true;
  bool failed = false;
  int failures = 0;

  /// When a failed download may be tried again (frame clock, seconds).
  double retryAt = 0;

  int lastUsedFrame = 0;

  /// 0..1: how far the image has faded in.
  double fade = 0;
  int lastFadeFrame = -1;

  bool get isReady => texture != null;
}

/// One quad on the map with its own material instance.
class _Slot {
  _Slot(FmatTemplate template) : material = template.create();

  final Node node = Node(name: 'raster tile');
  final PreprocessedMaterial material;
  final Vector4 uvRect = Vector4(0, 0, 1, 1);

  /// The terrain surface the node's mesh follows; null for the flat quad.
  TerrainGrid? grid;
  bool hasMesh = false;
}

/// What one [_Slot] draws: the image of [source] on the ground of [target]
/// in world copy [wrap].
typedef _DrawKey = (int wrap, _RasterTile source, TileId target);

/// Draws an [ImageTileLayer]: decides which tiles the camera needs, loads
/// their images, and keeps one textured quad per visible tile.
class RasterTileRenderer extends MapLayerRenderer<ImageTileLayer> {
  /// Creates the renderer of [layer].
  RasterTileRenderer(super.layer) {
    _fetcher = TileFetcher(client: layer.httpClient);
    node.name = 'raster tiles';
  }

  static const int _maxConcurrentLoads = 6;
  static const int _maxTiles = 192;
  static const double _fadeSeconds = 0.25;

  late TileFetcher _fetcher;
  ResolvedTileSource? _source;
  bool _resolving = false;
  double _resolveRetryAt = 0;
  int _resolveFailures = 0;

  /// Bumped when the source changes, so that late downloads are dropped.
  int _generation = 0;

  FmatTemplate? _template;
  MeshGeometry? _quad;

  final _tiles = <TileId, _RasterTile>{};
  final _slots = <_DrawKey, _Slot>{};
  final _freeSlots = <_Slot>[];

  int _activeLoads = 0;
  int _frame = 0;
  double _clock = 0;
  bool _highDpi = false;

  @override
  String? get attribution =>
      _source?.attribution ?? layer.tileSource.attribution;

  /// The number of quads drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles => _slots.length;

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
  void didUpdateLayer(ImageTileLayer oldLayer) {
    if (!identical(oldLayer.httpClient, layer.httpClient)) {
      _fetcher.close();
      _fetcher = TileFetcher(client: layer.httpClient ?? host.httpClient);
      _raw.clear();
    }
    if (oldLayer.tileSource != layer.tileSource) {
      _raw.clear();
      _generation++;
      _dropAll();
      _source = null;
      _resolveFailures = 0;
      _resolveRetryAt = 0;
      _resolveSource();
      host.layerMetadataChanged();
    } else if (oldLayer.pictureKey != layer.pictureKey) {
      // Same tiles, drawn differently: make the pictures again.
      _generation++;
      _dropAll();
    }
    host.requestFrame();
  }

  bool _materialFailed = false;
  bool _loading = true;

  @override
  bool get isLoading => _loading;

  // The tile source that was last reported ready.
  ResolvedTileSource? _readySource;

  Future<void> _loadMaterial() async {
    try {
      final template = await FmatTemplate.load('raster');
      if (!isAttached) return;
      _template = template;
      host.requestFrame();
    } catch (error, stack) {
      _materialFailed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the raster tile material'),
        ),
      );
    }
  }

  Future<void> _resolveSource() async {
    if (_resolving || !isAttached) return;
    _resolving = true;
    final requested = layer.tileSource;
    try {
      final resolved = await _fetcher.resolve(requested);
      if (!isAttached || requested != layer.tileSource) return;
      _source = resolved;
      _resolveFailures = 0;
      host
        ..layerMetadataChanged()
        ..requestFrame();
    } catch (error) {
      if (!isAttached || requested != layer.tileSource) return;
      _resolveFailures++;
      _resolveRetryAt = _clock + _backoff(_resolveFailures);
      debugPrint('flutter_gpu_map: could not read tile source: $error');
      if (_resolveFailures == 1) {
        host.report(MapLoadError.of(error, layer: layer));
      }
      host.requestFrame();
    } finally {
      _resolving = false;
      // The source may have changed while the request was in flight.
      if (isAttached && _source == null && requested != layer.tileSource) {
        unawaited(_resolveSource());
      }
    }
  }

  static double _backoff(int failures) =>
      (1 << (failures - 1).clamp(0, 5)).toDouble();

  @override
  void frame(MapFrame frame) {
    _frame++;
    _clock += frame.deltaSeconds;
    _highDpi = frame.pixelRatio >= 1.5;
    final template = _template;
    final source = _source;
    if (source == null && !_resolving) {
      if (_clock >= _resolveRetryAt) {
        _resolveSource();
      } else {
        host.requestFrame();
      }
    }
    // A source that failed is not waited for; it is tried again later.
    _loading =
        (source == null && (_resolving || _resolveFailures == 0)) ||
        (template == null && !_materialFailed);
    if (template == null || source == null) return;
    if (!identical(_readySource, source)) {
      _readySource = source;
      host.report(MapLayerReady(layer));
    }

    final viewport = frame.viewport;
    final cover = viewport.coverTiles(
      minZoom: source.minZoom,
      maxZoom: source.maxZoom,
      maxTiles: _maxTiles,
      zoomOffset: rasterZoomOffset(layer.tileSize),
    );

    // Decide what to draw for every tile of the cover. A tile whose own image
    // is missing or still fading in shows the best loaded stand-in under it.
    final draws = <_DrawKey, bool>{};
    final wanted = <TileId>[];
    var animating = false;
    for (final covered in cover) {
      final id = covered.id;
      final own = _tiles[id];
      if (own != null && own.isReady) {
        if (own.fade < 1 && own.lastFadeFrame != _frame) {
          own
            ..fade = (own.fade + frame.deltaSeconds / _fadeSeconds).clamp(
              0.0,
              1.0,
            )
            ..lastFadeFrame = _frame;
        }
        draws[(covered.wrap, own, id)] = true;
        if (own.fade >= 1) continue;
        animating = true;
      } else {
        wanted.add(id);
      }
      _addStandIns(draws, covered.wrap, id, source.minZoom);
    }

    // Loads ask for a frame when they finish; only a retry that is waiting
    // for its time needs the clock to keep running.
    if (_schedule(source, wanted)) animating = true;

    _slots.removeWhere((key, slot) {
      if (draws.containsKey(key)) return false;
      _release(slot);
      return true;
    });
    final fadeRange = Vector2(viewport.fadeDistance, viewport.horizonDistance);
    final below = groundRenderOrder, above = groundRenderOrder + 1;
    final terrain = switch (host.terrain) {
      final TerrainProvider provider => provider,
      _ => null,
    };
    // On terrain the image lies on the bare ground, which fills the depth
    // buffer: stay just in front of it.
    final depthBias = terrain == null ? 0.0 : viewport.unitsPerPixel * 1.5;
    draws.forEach((key, own) {
      final (wrap, tile, target) = key;
      tile.lastUsedFrame = _frame;
      var slot = _slots[key];
      if (slot == null) {
        slot = _acquire(template);
        _slots[key] = slot;
        final texture = tile.texture!;
        final rect = rasterUvRect(tile.id, target);
        slot.uvRect.setValues(rect.u, rect.v, rect.w, rect.h);
        slot.material.parameters
          ..setTexture(
            'image',
            texture.gpuTexture,
            sampler: texture.sampledSampler,
          )
          ..setVec4('uv_rect', slot.uvRect);
        slot.node.visible = true;
      }
      final grid = terrain?.gridFor(target);
      if (!slot.hasMesh || !identical(slot.grid, grid)) {
        slot
          ..grid = grid
          ..hasMesh = true
          ..node.mesh = Mesh(
            grid == null ? _quad ??= groundQuadMesh() : terrain!.meshFor(grid),
            slot.material,
          );
      }
      slot.material
        ..depthLayer = terrain == null ? 0 : 1
        ..depthBias = depthBias;
      final n = 1 << target.z;
      final size = WebMercator.tileSizeUnits(target.z);
      slot.node
        ..renderOrder = own ? above : below
        ..position = Vector3(
          ((target.x + 0.5) / n + wrap - viewport.centerX) *
              WebMercator.worldSize,
          0,
          -((target.y + 0.5) / n - viewport.centerY) * WebMercator.worldSize,
        )
        ..scale = Vector3(size, 1, size);
      setGlobe(slot.material, viewport.globe);
      slot.node.frustumCulled = viewport.globe.isFlat;
      slot.material.parameters
        ..setFloat('opacity', layer.opacity * (own ? tile.fade : 1.0))
        ..setVec2('fade_range', fadeRange);
    });

    if (animating) host.requestFrame();
    _loading =
        draws.keys.any((key) => key.$2.fade < 1 && key.$2.id == key.$3) ||
        wanted.any((id) {
          final tile = _tiles[id];
          // Not asked for yet, or on its way; a failed download is not
          // waited for, nor a tile that turned out to be empty.
          return tile == null || tile.loading;
        });
    if (_frame % 30 == 0) _evict();
  }

  /// Adds what to show on tile [id] while its own image is not (fully)
  /// there: the part of the nearest loaded ancestor, or else loaded children.
  void _addStandIns(
    Map<_DrawKey, bool> draws,
    int wrap,
    TileId id,
    int minZoom,
  ) {
    for (var z = id.z - 1; z >= minZoom && z >= id.z - 8; z--) {
      final ancestor = _tiles[id.ancestorAt(z)];
      if (ancestor != null && ancestor.isReady) {
        draws.putIfAbsent((wrap, ancestor, id), () => false);
        return;
      }
    }
    for (final child in id.children) {
      final tile = _tiles[child];
      if (tile != null && tile.isReady) {
        draws.putIfAbsent((wrap, tile, child), () => false);
      }
    }
  }

  /// Starts downloads for [wanted], nearest first. Returns whether a failed
  /// download is waiting to be retried.
  bool _schedule(ResolvedTileSource source, List<TileId> wanted) {
    var waiting = false;
    for (final id in wanted) {
      final free = _activeLoads < _maxConcurrentLoads;
      final tile = _tiles[id];
      if (tile == null) {
        if (free) _load(source, _tiles[id] = _RasterTile(id));
      } else if (tile.failed) {
        if (_clock < tile.retryAt) {
          waiting = true;
        } else if (free) {
          _load(source, tile);
        }
      }
    }
    return waiting;
  }

  Future<void> _load(ResolvedTileSource source, _RasterTile tile) async {
    tile
      ..loading = true
      ..failed = false;
    _activeLoads++;
    final generation = _generation;
    final fetcher = _fetcher;
    try {
      final withNeighbors = layer.neighborhood > 0;
      final List<Uint8List?>? around;
      Uint8List? bytes;
      if (withNeighbors) {
        around = await _around(source, tile.id, fetcher);
        // What is around a tile reaches into it even when it is empty.
        bytes = around[4] ?? Uint8List(0);
      } else {
        around = null;
        bytes = await fetcher.fetch(source, tile.id, highDpi: _highDpi);
      }
      if (bytes != null && isAttached && generation == _generation) {
        try {
          final picture = around == null
              ? await layer.pictureOf(bytes, tile.id)
              : await layer.pictureWith(bytes, tile.id, around);
          if (generation == _generation) tile.texture = picture;
        } on Object {
          // Not an image we can read. The same bytes would fail again, so
          // the tile stays empty rather than being retried.
          debugPrint('flutter_gpu_map: could not decode tile ${tile.id}');
          if (isAttached) {
            host.report(
              MapLoadError(
                message: 'could not decode tile ${tile.id}',
                layer: layer,
              ),
            );
          }
        }
      }
      tile
        ..loading = false
        ..failures = 0;
    } catch (error) {
      tile
        ..loading = false
        ..failed = true
        ..failures += 1
        ..retryAt = _clock + _backoff(tile.failures);
      if (tile.failures == 1) {
        debugPrint('flutter_gpu_map: $error');
        if (isAttached) host.report(MapLoadError.of(error, layer: layer));
      }
    } finally {
      _activeLoads--;
      if (isAttached) host.requestFrame();
    }
  }

  // The downloads of a layer whose pictures are made from the tiles around
  // each tile too: every tile is wanted up to nine times.
  final _raw = <TileId, Future<Uint8List?>>{};
  static const int _maxRaw = 96;

  Future<Uint8List?> _rawTile(
    ResolvedTileSource source,
    TileId id,
    TileFetcher fetcher,
  ) {
    final known = _raw.remove(id);
    final download = known ?? fetcher.fetch(source, id, highDpi: _highDpi);
    // The most recently used last.
    _raw[id] = download;
    if (known == null) {
      // A failed download is tried again the next time.
      download.then<void>((_) {}, onError: (Object _) => _raw.remove(id));
      if (_raw.length > _maxRaw) _raw.remove(_raw.keys.first);
    }
    return download;
  }

  /// The nine tiles around and including [id], row by row from the
  /// north-west. The download of [id] itself must succeed; a neighbor that
  /// cannot be had counts as empty.
  Future<List<Uint8List?>> _around(
    ResolvedTileSource source,
    TileId id,
    TileFetcher fetcher,
  ) {
    final n = 1 << id.z;
    return Future.wait([
      for (var dy = -1; dy <= 1; dy++)
        for (var dx = -1; dx <= 1; dx++)
          if (id.y + dy < 0 || id.y + dy >= n)
            Future<Uint8List?>.value()
          else if (dx == 0 && dy == 0)
            _rawTile(source, id, fetcher)
          else
            _rawTile(
              source,
              // East of the last column is the first one.
              TileId(id.z, (id.x + dx) % n, id.y + dy),
              fetcher,
            ).then<Uint8List?>((bytes) => bytes, onError: (Object _) => null),
    ]);
  }

  _Slot _acquire(FmatTemplate template) {
    if (_freeSlots.isNotEmpty) return _freeSlots.removeLast();
    final slot = _Slot(template);
    node.add(slot.node);
    return slot;
  }

  void _release(_Slot slot) {
    slot.node.visible = false;
    _freeSlots.add(slot);
  }

  void _evict() {
    final max = math.max(layer.maxCachedTiles, _slots.length);
    if (_tiles.length <= max) return;
    final candidates = [
      for (final tile in _tiles.values)
        if (!tile.loading && tile.lastUsedFrame < _frame - 2) tile,
    ]..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    final excess = _tiles.length - max * 3 ~/ 4;
    for (final tile in candidates.take(excess)) {
      _tiles.remove(tile.id);
    }
  }

  void _dropAll() {
    _slots.values.forEach(_release);
    _slots.clear();
    _tiles.clear();
  }

  @override
  void dispose() {
    _dropAll();
    _fetcher.close();
    super.dispose();
  }
}
