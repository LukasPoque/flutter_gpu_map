import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart';

import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../render/color_space.dart';
import '../render/fmat_template.dart';
import '../render/globe_parameters.dart';
import '../render/retry.dart';
import '../tiles/tile_fetcher.dart';
import '../tiles/url_privacy.dart';
import 'elevation_tile.dart';
import 'map_terrain.dart';
import 'terrain_grid.dart';
import 'terrain_mesh.dart';

/// Turns the bytes of an elevation image into heights.
typedef ElevationDecoder =
    Future<ElevationTile> Function(
      Uint8List bytes,
      ElevationEncoding encoding,
      double minElevation,
    );

/// Decodes an elevation image with the platform's image codecs.
Future<ElevationTile> decodeElevationImage(
  Uint8List bytes,
  ElevationEncoding encoding,
  double minElevation,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    final image = frame.image;
    try {
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (data == null) throw StateError('The image has no pixels.');
      return ElevationTile.decode(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        image.width,
        image.height,
        encoding,
        minElevation: minElevation,
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

/// One elevation tile and the state of its download.
class _Dem {
  ElevationTile? tile;
  bool loading = true;
  bool failed = false;
  int failures = 0;
  double retryAt = 0;
  int lastUsedFrame = 0;

  /// Downloaded (or known to be missing); nothing more will come.
  bool get isSettled => !loading && !failed;
}

class _OwnGrid {
  _OwnGrid(this.grid, this.demVersion);

  final TerrainGrid grid;

  /// The state of the elevation cache a provisional [grid] was built from.
  final int demVersion;
  int lastUsedFrame = 0;
}

class _View {
  _View(this.source, this.grid);

  final TerrainGrid source;
  final TerrainGrid grid;
  int lastUsedFrame = 0;
}

class _GridMesh {
  _GridMesh(this.geometry);

  final MeshGeometry geometry;
  int lastUsedFrame = 0;
}

class _Slot {
  _Slot(FmatTemplate template) : material = template.create();

  final Node node = Node(name: 'terrain tile');
  final PreprocessedMaterial material;
  TerrainGrid? grid;
}

/// The ground of a map with terrain: downloads elevation tiles, turns them
/// into [TerrainGrid]s for the tiles the map layers draw, and draws the bare
/// ground itself.
///
/// Every tile the camera needs (the "cover") owns a grid sampled from the
/// elevation data. A layer tile inside a cover tile gets the matching part of
/// that grid, so what layers drape on the ground lies exactly on it.
class TerrainProvider implements MapTerrainSurface, MapGroundSurface {
  /// Creates the terrain described by [config]. [onChanged] is called when
  /// new heights arrive and the map should draw again, [onError] when the
  /// elevation source or an elevation tile cannot be loaded (once per tile
  /// until it loads again).
  TerrainProvider(
    MapTerrain config, {
    required this.onChanged,
    this.onError,
    http.Client? httpClient,
    ElevationDecoder decoder = decodeElevationImage,
  }) : _config = config,
       _decoder = decoder,
       _fetcher = TileFetcher(client: httpClient);

  /// The number of grid squares along the side of a cover tile.
  static const int gridCells = 32;

  /// The deepest zoom of cover tiles. Closer views reuse these tiles, like a
  /// vector map reuses its deepest tiles.
  static const int maxCoverZoom = 14;

  /// A grid is sampled from the elevation tile this many zoom levels above
  /// its own tile: two heights per grid square, and sixteen tiles served by
  /// one download.
  static const int _demZoomBack = 2;

  static const int _maxConcurrentLoads = 6;
  static const int _maxDem = 72;
  static const int _maxGrids = 400;
  static const int _maxViews = 800;
  static const int _maxMeshes = 600;

  /// Called when the terrain has new data to show.
  final VoidCallback onChanged;

  /// Called when the elevation source or an elevation tile cannot be
  /// loaded.
  final void Function(Object error)? onError;

  /// Whether elevation data is still on its way: the source, or tiles
  /// that were asked for. What failed is not waited for.
  bool get isLoading =>
      (_source == null && _resolved.failures == 0 && !_disposed) ||
      _queue.isNotEmpty ||
      _activeLoads > 0;

  /// The root of the bare ground. The map adds it to its scene.
  final Node node = Node(name: 'terrain');

  final TileFetcher _fetcher;
  final ElevationDecoder _decoder;
  MapTerrain _config;

  // Heights that failed are asked for again when a grid is made that needs
  // them: the grids that wait for them are made again then.
  late final RetryClock _clock = RetryClock(() {
    _demVersion++;
    onChanged();
  });

  // The elevation source: its addresses and zoom levels.
  late final RetryingLoad<ResolvedTileSource> _resolved = RetryingLoad(
    clock: _clock,
    onLoaded: (_) => _demVersion++,
    onFailed: (error) {
      debugPrint(
        'flutter_gpu_map: could not read elevation source: '
        '${withoutSecrets('$error')}',
      );
      onError?.call(error);
    },
    onSettled: onChanged,
  );
  ResolvedTileSource? get _source => _resolved.value;
  bool _disposed = false;

  /// Bumped when the configuration changes: what was made from the one
  /// before is out of date.
  int _generation = 0;

  /// Bumped whenever an elevation tile arrives or turns out to be missing.
  int _demVersion = 0;

  final _dem = <TileId, _Dem>{};
  final _grids = <TileId, _OwnGrid>{};
  final _views = <TileId, _View>{};
  final Map<TerrainGrid, _GridMesh> _meshes = Map.identity();
  final Map<TerrainGrid, _GridMesh> _skirtMeshes = Map.identity();
  var _cover = <TileId>{};

  FmatTemplate? _template;
  final _slots = <(int, TileId), _Slot>{};
  final _freeSlots = <_Slot>[];

  int _activeLoads = 0;
  int _frame = 0;
  double _centerElevation = 0;
  bool _centerKnown = false;
  double _minHeight = 0;
  double _maxHeight = 0;

  /// The terrain description in effect.
  MapTerrain get config => _config;

  /// Changes whenever the surface as a whole does (another source, another
  /// exaggeration): what was laid on the old surface must be built again.
  int get surfaceVersion => _generation;

  /// Replaces the terrain description.
  set config(MapTerrain value) {
    if (value == _config) return;
    final old = _config;
    _config = value;
    _generation++;
    _grids.clear();
    _views.clear();
    if (old.source != value.source || old.minElevation != value.minElevation) {
      // Downloads under way for the old tiles find their tile gone.
      _dem.clear();
      _queue.clear();
      _demVersion++;
    }
    // The next frame starts loading the new one.
    if (old.source != value.source) _resolved.stop();
    onChanged();
  }

  /// The credit line of the elevation data.
  String? get attribution => _source?.attribution ?? _config.source.attribution;

  @override
  double get centerElevation => _centerElevation;

  @override
  double get minHeight => _minHeight;

  @override
  double get maxHeight => _maxHeight;

  /// Loads the material of the bare ground.
  Future<void> load() async {
    try {
      final template = await FmatTemplate.load('terrain');
      if (_disposed) return;
      _template = template;
      onChanged();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the terrain material'),
        ),
      );
    }
  }

  void _resolveSource() {
    final source = _config.source;
    _resolved.start(() => _fetcher.resolve(source));
  }

  /// Moves the camera's ground height toward the terrain under [center]
  /// (normalized Mercator). Call before building the frame's viewport.
  /// Returns whether the height is still moving.
  @override
  bool advance(double deltaSeconds, double centerX, double centerY) {
    _clock.advance(deltaSeconds);
    final target = sceneHeightAt(centerX, centerY);
    if (!_centerKnown) {
      // Nothing to ease from on the first frames.
      _centerElevation = target;
      _centerKnown = target != 0;
      return false;
    }
    final difference = target - _centerElevation;
    if (difference.abs() < 0.01) {
      _centerElevation = target;
      return false;
    }
    _centerElevation +=
        difference * (1 - math.exp(-deltaSeconds.clamp(0.0, 0.1) * 12));
    return true;
  }

  /// Chooses the tiles of this frame, starts their downloads and draws the
  /// bare ground in [background], fading into [haze] toward the horizon
  /// when the map has a sky.
  void frame(MapViewport viewport, ui.Color background, {ui.Color? haze}) {
    _frame++;
    if (_resolved.isStarted) {
      _resolved.retry();
    } else {
      _resolveSource();
    }
    final cover = viewport.coverTiles(minZoom: 0, maxZoom: maxCoverZoom);
    _cover = {for (final covered in cover) covered.id};

    var low = double.infinity, high = double.negativeInfinity;
    final template = _template;
    final draws = <(int, TileId)>{};
    final color = linearFromColor(background);
    final colorParameter = Vector4(color.x, color.y, color.z, 1);
    final fog = haze == null ? null : linearFromColor(haze);
    final fogColor = fog == null
        ? Vector4(1, 1, 1, 0)
        : Vector4(fog.x, fog.y, fog.z, 1);
    final fogRange = Vector2(viewport.fadeDistance, viewport.horizonDistance);
    for (final covered in cover) {
      final grid = _ownGrid(covered.id);
      if (grid.minHeight < low) low = grid.minHeight;
      if (grid.maxHeight > high) high = grid.maxHeight;
      if (template == null) continue;

      final key = (covered.wrap, covered.id);
      draws.add(key);
      var slot = _slots[key];
      if (slot == null) {
        slot = _freeSlots.isNotEmpty
            ? _freeSlots.removeLast()
            : _newSlot(template);
        slot.node.visible = true;
        slot.grid = null;
        _slots[key] = slot;
      }
      final id = covered.id;
      final size = WebMercator.tileSizeUnits(id.z);
      if (!identical(slot.grid, grid)) {
        slot.grid = grid;
        slot.node.mesh = Mesh(meshFor(grid, skirt: true), slot.material);
      }
      final n = 1 << id.z;
      slot.node
        ..position = Vector3(
          ((id.x + 0.5) / n + covered.wrap - viewport.centerX) *
              WebMercator.worldSize,
          0,
          -((id.y + 0.5) / n - viewport.centerY) * WebMercator.worldSize,
        )
        ..scale = Vector3(size, 1, size);
      setGlobe(slot.material, viewport.globe);
      slot.node.frustumCulled = viewport.globe.isFlat;
      slot.material.parameters
        ..setVec4('color', colorParameter)
        ..setVec4('fog_color', fogColor)
        ..setVec2('fog_range', fogRange);
    }
    _minHeight = low.isFinite ? math.min(low, 0) : 0;
    _maxHeight = high.isFinite ? math.max(high, 0) : 0;

    _slots.removeWhere((key, slot) {
      if (draws.contains(key)) return false;
      slot.node.visible = false;
      _freeSlots.add(slot);
      return true;
    });
    if (_frame % 30 == 0) _evict();
  }

  _Slot _newSlot(FmatTemplate template) {
    final slot = _Slot(template);
    node.add(slot.node);
    return slot;
  }

  /// The surface to drape [tile] on: the matching part of the grid of the
  /// cover tile it lies in, or a grid of its own when it is larger than the
  /// cover tiles there.
  ///
  /// The same object is returned until better heights are known, so callers
  /// can compare by identity to see whether to rebuild.
  TerrainGrid gridFor(TileId tile) {
    for (var z = tile.z; z >= 0 && z >= tile.z - 8; z--) {
      final ancestor = tile.ancestorAt(z);
      if (!_cover.contains(ancestor)) continue;
      final own = _ownGrid(ancestor);
      if (z == tile.z) return own;
      final cached = _views[tile];
      if (cached != null && identical(cached.source, own)) {
        cached.lastUsedFrame = _frame;
        return cached.grid;
      }
      final view = _View(own, own.restrictTo(tile))..lastUsedFrame = _frame;
      _views[tile] = view;
      return view.grid;
    }
    return _ownGrid(tile);
  }

  /// The GPU mesh of [grid], shared by everything that draws it. See
  /// [buildTerrainMesh]; with [skirt] the edges get a wall that hides the
  /// gaps to neighboring tiles.
  MeshGeometry meshFor(TerrainGrid grid, {bool skirt = false}) {
    final cache = skirt ? _skirtMeshes : _meshes;
    final mesh = cache[grid] ??= _GridMesh(
      buildTerrainMesh(
        grid,
        // A grid square on a 45 degree slope rises by its own width.
        skirt: skirt ? WebMercator.tileSizeUnits(grid.tile.z) / 24 : 0,
      ),
    );
    mesh.lastUsedFrame = _frame;
    return mesh.geometry;
  }

  TerrainGrid _ownGrid(TileId tile) {
    final cached = _grids[tile];
    if (cached != null &&
        (cached.grid.isFinal || cached.demVersion == _demVersion)) {
      cached.lastUsedFrame = _frame;
      return cached.grid;
    }
    final grid = _buildGrid(tile);
    // Keep the old object when nothing changed, so nobody rebuilds for it.
    if (cached != null && !grid.isFinal && _sameHeights(cached.grid, grid)) {
      _grids[tile] = _OwnGrid(cached.grid, _demVersion)..lastUsedFrame = _frame;
      return cached.grid;
    }
    _grids[tile] = _OwnGrid(grid, _demVersion)..lastUsedFrame = _frame;
    return grid;
  }

  static bool _sameHeights(TerrainGrid a, TerrainGrid b) {
    if (a.cells != b.cells) return false;
    for (var i = 0; i < a.heights.length; i++) {
      if (a.heights[i] != b.heights[i]) return false;
    }
    return true;
  }

  TerrainGrid _buildGrid(TileId tile) {
    final source = _source;
    if (source == null) return TerrainGrid.flat(tile, isFinal: false);
    final wantedZoom = math.min(
      math.max(tile.z - _demZoomBack, source.minZoom),
      math.max(source.minZoom, source.maxZoom),
    );
    if (wantedZoom > tile.z) {
      // The data starts deeper than this tile; nothing to sample.
      return TerrainGrid.flat(tile, isFinal: true);
    }
    final wantedId = tile.ancestorAt(wantedZoom);
    final wanted = _request(source, wantedId);
    if (wanted.tile case final dem?) {
      return _sampleBesideOthers(source, tile, wantedId, dem);
    }
    // Meanwhile, or instead when there is no such tile: the nearest loaded
    // ancestor.
    final isFinal = wanted.isSettled;
    for (var z = wantedZoom - 1; z >= source.minZoom; z--) {
      final id = tile.ancestorAt(z);
      final dem = _dem[id];
      if (dem?.tile case final loaded?) {
        dem!.lastUsedFrame = _frame;
        return _sample(tile, id, loaded, isFinal: isFinal);
      }
    }
    return TerrainGrid.flat(tile, isFinal: isFinal);
  }

  /// The grid of [tile] from its elevation tile [dem], made to meet the
  /// grids of the tiles beside it.
  ///
  /// Where [tile] lies on an edge of [dem], the ground there is known only
  /// from [dem] and the elevation tile across the edge together. Two grids
  /// that each stopped at their own last pixel would stand apart by the
  /// height the ground gains over one pixel: a step of many meters on a
  /// steep slope. So along such an edge:
  ///
  /// * a grid that is already final beside this one gives its heights, since
  ///   layers have built on them;
  /// * otherwise the elevation tile across the edge is read, and waited for
  ///   while it is on its way (the grid is provisional until then);
  /// * otherwise, at the rim of the view, the grid ends at its own last
  ///   pixel, and whoever comes to lie beside it later takes its edge.
  TerrainGrid _sampleBesideOthers(
    ResolvedTileSource source,
    TileId tile,
    TileId demId,
    ElevationTile dem,
  ) {
    final finished = <(int, int, TerrainGrid)>[];
    final around = <(int, int), ElevationTile>{};
    var waiting = false;
    for (final neighbor in elevationNeighbors(tile, demId)) {
      final beside = _grids[neighbor.beside]?.grid;
      final settled = beside != null && beside.isFinal;
      if (settled) finished.add((neighbor.dx, neighbor.dy, beside));
      var other = _dem[neighbor.dem];
      if (!settled && other?.tile == null && _cover.contains(neighbor.beside)) {
        // The tile across the edge is drawn too and needs these heights
        // anyway.
        other = _request(source, neighbor.dem);
      }
      if (other == null) continue;
      if (other.tile case final heights?) {
        other.lastUsedFrame = _frame;
        around[(neighbor.dx, neighbor.dy)] = heights;
      } else if (!settled && other.loading) {
        waiting = true;
      }
    }
    return _sample(
      tile,
      demId,
      dem,
      isFinal: !waiting,
      neighbors: around.isEmpty ? null : (dx, dy) => around[(dx, dy)],
      finished: finished,
    );
  }

  TerrainGrid _sample(
    TileId tile,
    TileId demId,
    ElevationTile dem, {
    required bool isFinal,
    ElevationNeighbors? neighbors,
    List<(int, int, TerrainGrid)> finished = const [],
  }) {
    if (dem.min == dem.max &&
        dem.min == 0 &&
        neighbors == null &&
        finished.every((entry) => entry.$3.isFlat && entry.$3.minHeight == 0)) {
      return TerrainGrid.flat(tile, isFinal: isFinal);
    }
    const n = gridCells;
    final heights = Float32List((n + 1) * (n + 1));
    final tiles = (1 << tile.z).toDouble();
    final demTiles = (1 << demId.z).toDouble();
    final exaggeration = _config.exaggeration;
    for (var j = 0; j <= n; j++) {
      final my = (tile.y + j / n) / tiles;
      final v = my * demTiles - demId.y;
      // Scene units per meter grow away from the equator.
      final metersPerUnit = math.max(
        WebMercator.metersPerUnit(WebMercator.latFromY(my)),
        0.01,
      );
      final scale = exaggeration / metersPerUnit;
      for (var i = 0; i <= n; i++) {
        final mx = (tile.x + i / n) / tiles;
        heights[j * (n + 1) + i] =
            dem.sample(mx * demTiles - demId.x, v, neighbors: neighbors) *
            scale;
      }
    }
    // The edges and corners shared with final grids, as those have them.
    for (final (dx, dy, beside) in finished) {
      final columns = dx == 0
          ? [for (var i = 0; i <= n; i++) i]
          : [dx < 0 ? 0 : n];
      final rows = dy == 0
          ? [for (var j = 0; j <= n; j++) j]
          : [dy < 0 ? 0 : n];
      for (final j in rows) {
        for (final i in columns) {
          heights[j * (n + 1) + i] = beside.heightAt(
            dx == 0 ? i / n : (dx < 0 ? 1 : 0),
            dy == 0 ? j / n : (dy < 0 ? 1 : 0),
          );
        }
      }
    }
    return TerrainGrid(tile, n, heights, isFinal: isFinal);
  }

  /// The state of elevation tile [id], starting its download if needed.
  _Dem _request(ResolvedTileSource source, TileId id) {
    var dem = _dem[id];
    if (dem == null) {
      dem = _dem[id] = _Dem();
      _load(source, id, dem);
    } else if (dem.failed && !dem.loading && _clock.now >= dem.retryAt) {
      _load(source, id, dem);
    }
    dem.lastUsedFrame = _frame;
    return dem;
  }

  final _queue = <(ResolvedTileSource, TileId, _Dem)>[];

  void _load(ResolvedTileSource source, TileId id, _Dem dem) {
    dem
      ..loading = true
      ..failed = false;
    _queue.add((source, id, dem));
    _pump();
  }

  void _pump() {
    while (_activeLoads < _maxConcurrentLoads && _queue.isNotEmpty) {
      // The latest requests are the ones the camera needs now.
      final (source, id, dem) = _queue.removeLast();
      unawaited(_download(source, id, dem));
    }
  }

  Future<void> _download(ResolvedTileSource source, TileId id, _Dem dem) async {
    _activeLoads++;
    final config = _config;
    // Whether the tile is still of the source in effect. Another exaggeration
    // needs the same heights, so it changes nothing here.
    bool isWanted() => !_disposed && identical(_dem[id], dem);
    try {
      final bytes = await _fetcher.fetch(source, id);
      if (bytes != null && isWanted()) {
        try {
          dem.tile = await _decoder(
            bytes,
            config.source.encoding,
            config.minElevation,
          );
        } on Object catch (error) {
          // The same bytes would fail again: treated as missing.
          debugPrint(
            'flutter_gpu_map: could not decode elevation tile $id: '
            '${withoutSecrets('$error')}',
          );
          onError?.call(
            FormatException('could not decode elevation tile $id: $error'),
          );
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
        ..retryAt = _clock.retryAt(dem.failures);
      if (dem.failures == 1) {
        debugPrint('flutter_gpu_map: ${withoutSecrets('$error')}');
        onError?.call(error);
      }
    } finally {
      _activeLoads--;
      if (!_disposed) {
        if (isWanted()) _demVersion++;
        _pump();
        onChanged();
      }
    }
  }

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) {
    final x = mercatorX - mercatorX.floorToDouble();
    final y = mercatorY.clamp(0.0, 1.0 - 1e-12);
    // The grid the map draws there, else the most detailed one known.
    _OwnGrid? best;
    TileId? bestId;
    for (var z = maxCoverZoom; z >= 0; z--) {
      final n = 1 << z;
      final id = TileId(z, (x * n).floor().clamp(0, n - 1), (y * n).floor());
      final own = _grids[id];
      if (own == null) continue;
      if (_cover.contains(id)) {
        best = own;
        bestId = id;
        break;
      }
      if (best == null || (own.grid.isFinal && !best.grid.isFinal)) {
        best = own;
        bestId = id;
      }
    }
    if (best == null || bestId == null) return 0;
    final n = 1 << bestId.z;
    return best.grid.heightAt(x * n - bestId.x, y * n - bestId.y);
  }

  @override
  double elevationAt(LatLng position) {
    final p = WebMercator.project(position.wrapped);
    return sceneHeightAt(p.x, p.y) *
        WebMercator.metersPerUnit(position.latitude);
  }

  void _evict() {
    _trim(_dem, _maxDem, (d) => d.lastUsedFrame, keep: (d) => d.loading);
    _trim(_grids, _maxGrids, (g) => g.lastUsedFrame);
    _trim(_views, _maxViews, (v) => v.lastUsedFrame);
    _trim(_meshes, _maxMeshes, (m) => m.lastUsedFrame);
    _trim(_skirtMeshes, _maxMeshes, (m) => m.lastUsedFrame);
  }

  /// Drops the least recently used entries of [cache] beyond [max], never
  /// those used in the last frames.
  void _trim<K, V>(
    Map<K, V> cache,
    int max,
    int Function(V value) lastUsed, {
    bool Function(V value)? keep,
  }) {
    if (cache.length <= max) return;
    final candidates = [
      for (final entry in cache.entries)
        if (lastUsed(entry.value) < _frame - 2 &&
            !(keep?.call(entry.value) ?? false))
          entry,
    ]..sort((a, b) => lastUsed(a.value).compareTo(lastUsed(b.value)));
    final excess = cache.length - max * 3 ~/ 4;
    for (final entry in candidates.take(excess)) {
      cache.remove(entry.key);
    }
  }

  /// Releases the downloads and caches.
  void dispose() {
    _disposed = true;
    _resolved.stop();
    _clock.dispose();
    _queue.clear();
    _dem.clear();
    _grids.clear();
    _views.clear();
    _meshes.clear();
    _skirtMeshes.clear();
    _slots.clear();
    _freeSlots.clear();
    _fetcher.close();
  }
}
