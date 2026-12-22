import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../camera/map_viewport.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/feature_query.dart';
import '../geometry/tile_builder.dart';
import '../geometry/tile_mesh.dart';
import '../labels/label_atlas.dart';
import '../labels/label_placer.dart';
import '../labels/label_set.dart';
import '../layers/map_floor_controller.dart';
import '../layers/map_hit.dart';
import '../layers/map_event.dart';
import '../layers/map_layer.dart';
import '../layers/marker_layer.dart';
import '../layers/vector_tile_layer.dart';
import '../mvt/vector_tile.dart';
import '../style/hard_edges.dart';
import '../style/line_trims.dart';
import '../style/map_style.dart';
import '../style/sprite_sheet.dart';
import '../style/style_layer.dart';
import '../terrain/terrain_grid.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_fetcher.dart';
import 'color_space.dart';
import 'fmat_template.dart';
import 'globe_parameters.dart';
import 'mesh_worker.dart';
import 'retry.dart';

/// The state of one tile's download.
class _RawTile {
  /// The tile bytes; null while loading, after a failure, or when the server
  /// has no data for the tile.
  Uint8List? bytes;
  bool loading = true;
  bool failed = false;
  int failures = 0;

  /// When a failed download may be tried again, by the [RetryClock].
  double retryAt = 0;

  bool get isReady => !loading && !failed;
}

/// The meshes of one tile for one style zoom, on the GPU.
class _TileMesh {
  _TileMesh(this.id, this.styleZoom, this.generation);

  final TileId id;
  final int styleZoom;

  /// The style generation the mesh was built for.
  final int generation;

  bool ready = false;
  bool failed = false;
  MeshGeometry? flat;
  MeshGeometry? extrusion;
  double tileSize = 1;
  int lastUsedFrame = 0;

  /// The size of the meshes on the GPU in bytes.
  int bytes = 0;

  /// 0..1: how far the buildings have risen out of the ground.
  double rise = 0;
  int lastRiseFrame = -1;

  /// Label candidates waiting to be turned into [labels].
  List<LabelCandidate>? pendingLabels;
  LabelSet? labels;

  /// The features whose feature state the style reads, in this tile.
  Set<int>? stateIds;

  /// The version of the feature states of the source the mesh was built
  /// with.
  int stateVersion = 0;
}

/// One draw of a [_TileMesh]: a node per mesh part with its own materials.
class _Slot {
  _Slot(_Templates templates)
    : flatMaterial = templates.flat.create(),
      extrusionMaterial = templates.extrusion.create(),
      labelMaterial = templates.label.create();

  final Node flatNode = Node(name: 'tile');
  final Node extrusionNode = Node(name: 'tile buildings');
  final Node labelNode = Node(name: 'tile labels');
  final PreprocessedMaterial flatMaterial;
  final PreprocessedMaterial extrusionMaterial;
  final PreprocessedMaterial labelMaterial;
  final Vector4 clip = Vector4(0, 0, 1, 1);

  /// The labels [labelNode] currently draws.
  LabelSet? labels;

  /// The sprite sheet bound to [flatMaterial].
  Texture2D? sprites;
}

class _Templates {
  _Templates(this.flat, this.extrusion, this.label);

  final FmatTemplate flat;
  final FmatTemplate extrusion;
  final FmatTemplate label;
}

typedef _SlotKey = (int wrap, _TileMesh mesh, TileId target);
typedef _MeshKey = (TileId id, int styleZoom, int generation);

/// Draws a [VectorTileLayer]: decides which tiles the camera needs, loads
/// and meshes them, and keeps one scene node per visible tile.
class VectorTileRenderer extends MapLayerRenderer<VectorTileLayer> {
  /// Creates the renderer of [layer].
  VectorTileRenderer(super.layer) : _style = layer.effectiveStyle {
    _fetcher = TileFetcher(client: layer.httpClient);
    node.name = 'vector tiles';
  }

  static const int _maxConcurrentFetches = 8;
  static final int _maxConcurrentBuilds = kIsWeb ? 1 : 3;
  static const int _maxMeshes = 160;

  /// How much memory the meshes of tiles that are not drawn may take, in
  /// bytes: dense data of the app has a few tiles of many megabytes each.
  static const int _maxIdleBytes = 128 << 20;
  static const int _maxOverzoom = 22;

  late TileFetcher _fetcher;
  MapStyle _style;
  int _generation = 0;

  // The tile source of the style: its addresses and zoom levels.
  late final RetryingLoad<ResolvedTileSource> _resolved = RetryingLoad(
    clock: _clock,
    onLoaded: (_) => host.layerMetadataChanged(),
    onFailed: (error) {
      debugPrint(
        'flutter_gpu_map: could not read tile source: '
        '${withoutSecrets('$error')}',
      );
      host.report(MapLoadError.of(error, layer: layer));
    },
    onSettled: _wake,
  );
  ResolvedTileSource? get _source => _resolved.value;

  _Templates? _templates;
  bool _loadingMaterials = false;

  // The labels of this frame, which the map places with those of the other
  // layers.
  final LayerLabels _labels = LayerLabels();
  bool _buildingLabels = false;

  // Downloaded tiles, least recently used first.
  final _raw = <TileId, _RawTile>{};
  final _meshes = <_MeshKey, _TileMesh>{};
  // Ready meshes by tile, for finding stand-ins.
  final _readyByTile = <TileId, List<_TileMesh>>{};
  final _slots = <_SlotKey, _Slot>{};
  final _freeSlots = <_Slot>[];

  // The style's sprite sheet: null while it is loading, when the style has
  // none, and when it could not be loaded.
  SpriteSheet? _sprites;
  Texture2D? _spriteTexture;
  Object? _spriteUrl;
  bool _spritesSettled = true;

  // The terrain the current meshes were laid on.
  TerrainProvider? _terrain;
  int _surfaceVersion = 0;

  int _activeFetches = 0;
  int _activeBuilds = 0;
  int _frame = 0;
  late final RetryClock _clock = RetryClock(_wake);
  bool _hasExtrusions = false;
  bool _hasLabels = false;

  // The floors the layer reports its levels to, the level it was styled
  // for, and the levels of the features of each tile that was built.
  MapFloorController? _floors;
  String? _floorLevel;
  final _levelsByTile = <TileId, Set<String>>{};

  @override
  String? get attribution => _source?.attribution ?? _style.source.attribution;

  @override
  Color? get background =>
      layer.labelsOnly || _isOverlay ? null : _style.background;

  /// Whether the style has no background of its own: data on another map.
  bool get _isOverlay => _style.background.a == 0;

  /// The number of tiles drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles => _slots.length;

  @override
  LayerLabels get layerLabels => _labels;

  /// A marker layer without clusters is drawn by a renderer of its own.
  @override
  bool canUpdate(MapLayer newLayer) =>
      super.canUpdate(newLayer) &&
      !(newLayer is MarkerLayer && newLayer.cluster == null);

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    // The map's cache, unless the layer brings a client of its own.
    if (layer.httpClient == null && host.httpClient != null) {
      _fetcher.close();
      _fetcher = TileFetcher(client: host.httpClient);
    }
    _inspectStyle();
    _watchFloors();
    _loadMaterials();
    _resolveSource();
  }

  /// Follows the floors of the layer: listens for another level, and
  /// leaves a controller the layer no longer has.
  void _watchFloors() {
    final floors = layer.floors;
    final old = _floors;
    if (identical(floors, old)) return;
    if (old != null) {
      old.removeListener(_floorChanged);
      forgetFloorLevels(old, this);
    }
    _floors = floors;
    _floorLevel = floors?.level;
    floors?.addListener(_floorChanged);
    if (old?.key != floors?.key) {
      // Tiles list the levels of a property only when they are built for a
      // controller that reads it.
      _levelsByTile.clear();
      if (floors != null) _generation++;
    }
  }

  void _floorChanged() {
    final level = _floors?.level;
    if (level == _floorLevel || !isAttached) return;
    _floorLevel = level;
    // A layer whose style shows one level makes the style for the new one.
    _restyle();
  }

  /// Tells the floors the levels of the tiles of [cover].
  void _reportLevels(Iterable<TileId> cover) {
    final floors = _floors;
    if (floors == null) return;
    final levels = <String>{};
    for (final id in cover) {
      final known = _levelsByTile[id];
      if (known != null) levels.addAll(known);
    }
    reportFloorLevels(floors, this, levels);
  }

  /// Loads the sprite sheet of the current style, if it names one. Tiles and
  /// labels wait for it, so that patterns and icons are there from the start.
  /// Called every frame; does nothing unless the style's sheet changed.
  Future<void> _loadSprites() async {
    // A sheet the app made, or the address of one to download.
    final Object? url = _style.images ?? _style.sprite;
    if (url == _spriteUrl) return;
    _spriteUrl = url;
    _sprites = null;
    _spriteTexture = null;
    _spritesSettled = url == null;
    if (url == null) return;
    try {
      final sheet = url is SpriteSheet
          ? url
          : await SpriteSheet.load(
              url as String,
              httpClient: layer.httpClient ?? host.httpClient,
              headers: _style.source.headers,
              highDpi: _highDpi,
            ).timeout(const Duration(seconds: 10));
      if (!isAttached || _spriteUrl != url) return;
      _sprites = sheet;
      final texture = await Texture2D.fromImage(
        sheet.image,
        sampling: const TextureSampling(
          mipmaps: false,
          addressMode: gpu.SamplerAddressMode.clampToEdge,
        ),
      );
      // The style may name another sheet by now.
      if (_spriteUrl == url) _spriteTexture = texture;
    } on Exception catch (error) {
      if (!isAttached || _spriteUrl != url) return;
      debugPrint(
        'flutter_gpu_map: could not load the sprite sheet: '
        '${withoutSecrets('$error')}',
      );
      host.report(MapLoadError.of(error, layer: layer));
    } finally {
      if (isAttached && _spriteUrl == url) {
        _spritesSettled = true;
        // Tiles styled before the sheet was known are built again.
        _generation++;
        host.requestFrame();
      }
    }
  }

  bool _highDpi = false;

  // The trims of the style, as the flat material takes them.
  final Matrix4 _trims = Matrix4.zero();
  MapStyle? _trimsOf;

  Matrix4 get _currentTrims {
    if (!identical(_trimsOf, _style)) {
      _trimsOf = _style;
      _trims.copyFromArray(trimRangesOf(_style.layers));
    }
    return _trims;
  }

  @override
  void didUpdateLayer(VectorTileLayer oldLayer) {
    if (!identical(oldLayer.httpClient, layer.httpClient)) {
      _fetcher.close();
      _fetcher = TileFetcher(client: layer.httpClient ?? host.httpClient);
    }
    if (oldLayer.showLabels != layer.showLabels ||
        oldLayer.labelsOnly != layer.labelsOnly) {
      // Tiles are meshed with or without label candidates; build them again.
      _inspectStyle();
      _generation++;
      host.requestFrame();
    }
    _watchFloors();
    _restyle();
  }

  /// Takes the style of the layer, when it is another one than before.
  void _restyle() {
    final style = layer.effectiveStyle;
    if (identical(style, _style)) return;
    if (onlyTrimsDiffer(_style, style)) {
      // Trims are parameters of the material: the tiles stay as they are.
      _style = style;
      host.requestFrame();
      return;
    }
    final sourceChanged = style.source != _style.source;
    // Data of the app's own that changed (a track that grew): what is on
    // screen stays until the new tiles are built.
    final keepsTiles =
        style.source.provider != null && _style.source.provider != null;
    _style = style;
    _inspectStyle();
    // Meshes of the previous style stay as stand-ins until the new ones are
    // built; they are told apart by generation.
    _generation++;
    if (sourceChanged) {
      _raw.clear();
      _levelsByTile.clear();
      // Old tiles show different data; do not keep them on screen.
      if (!keepsTiles) _dropAllMeshes();
      _resolveSource();
    }
    host
      ..layerMetadataChanged()
      ..requestFrame();
  }

  void _inspectStyle() {
    // In their filters or in expressions of their values.
    _readsState = _style.layers.any((l) => l.readsState);
    _labelsReadState = _style.layers.any(
      (l) => l is SymbolStyle && l.readsState,
    );
    _hasExtrusions = _style.layers.any((l) => l is ExtrusionStyle);
    _hasLabels = layer.showLabels && _style.layers.any((l) => l is SymbolStyle);
  }

  Future<void> _loadMaterials() async {
    if (_loadingMaterials) return;
    _loadingMaterials = true;
    try {
      final templates = await Future.wait([
        FmatTemplate.load('flat'),
        FmatTemplate.load('extrusion'),
        FmatTemplate.load('label'),
      ]);
      if (!isAttached) return;
      _templates = _Templates(templates[0], templates[1], templates[2]);
      host.requestFrame();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the map materials'),
        ),
      );
    }
  }

  void _resolveSource() {
    if (!isAttached) return;
    final source = _style.source;
    _resolved.start(() => _fetcher.resolve(source));
  }

  void _wake() {
    if (isAttached) host.requestFrame();
  }

  bool _loading = true;

  // For the style [_edgesOf]; there may be a style layer for every shape.
  MapStyle? _edgesOf;
  bool _hardEdges = true;

  @override
  bool get hasHardEdges {
    if (layer.labelsOnly) return false;
    if (!identical(_edgesOf, _style)) {
      _edgesOf = _style;
      _hardEdges = showHardEdges(_style.layers);
    }
    return _hardEdges;
  }

  @override
  bool get isLoading => _loading;

  // The style that was last reported ready.
  MapStyle? _readyStyle;

  @override
  void frame(MapFrame frame) {
    _frame++;
    _clock.advance(frame.deltaSeconds);
    _highDpi = frame.pixelRatio >= 1.5;
    _loadSprites();
    final templates = _templates;
    final source = _source;
    _resolved.retry();
    // A source that failed is not waited for; it is tried again later.
    _loading =
        _resolved.isLoading ||
        (templates == null && _loadingMaterials) ||
        !_spritesSettled;
    // Until the source and the sprite sheet are there, or have failed. The
    // tiles of the style before stay on screen meanwhile, and so do their
    // labels in the placement.
    if (templates == null || source == null || !_spritesSettled) {
      _keepLabels();
      return;
    }
    // A style that differs only in its trims (a line that is travelled
    // along, every frame) needs nothing new.
    final readyStyle = _readyStyle;
    if (readyStyle == null ||
        !identical(readyStyle, _style) &&
            !onlyTrimsDiffer(readyStyle, _style)) {
      host.report(MapLayerReady(layer));
    }
    _readyStyle = _style;

    // Meshes are laid on the terrain when they are built: when the terrain
    // appears, goes or changes, build them again. The old ones stay as
    // stand-ins meanwhile.
    final terrain = switch (host.terrain) {
      final TerrainProvider provider => provider,
      _ => null,
    };
    final surfaceVersion = terrain?.surfaceVersion ?? 0;
    if (!identical(terrain, _terrain) || surfaceVersion != _surfaceVersion) {
      _terrain = terrain;
      _surfaceVersion = surfaceVersion;
      _generation++;
    }

    final viewport = frame.viewport;
    final zoom = viewport.camera.zoom;
    final styleZoom = zoom.floor().clamp(0, _maxOverzoom);
    if (!_style.layers.any((l) => l.isVisibleAt(styleZoom))) {
      // Nothing of the style shows at this zoom (an indoor map zoomed out):
      // no tile is worth downloading or drawing.
      _slots.removeWhere((_, slot) {
        _release(slot);
        return true;
      });
      _reportLevels(const []);
      if (_frame % 30 == 0) _evict();
      return;
    }
    final cover = viewport.coverTiles(
      minZoom: source.minZoom,
      maxZoom: source.maxZoom,
      featureHeight: _hasExtrusions ? 400 : 0,
    );

    // Decide what to draw for every tile of the cover.
    final draws = <_SlotKey>{};
    final wanted = <TileId>[];
    for (final covered in cover) {
      final id = covered.id;
      final exact = _meshes[(id, styleZoom, _generation)];
      if (exact != null && exact.ready) {
        draws.add((covered.wrap, exact, id));
        continue;
      }
      wanted.add(id);
      // The same tile styled for another zoom or by the previous style.
      final other = _standIn(id, styleZoom);
      if (other != null) {
        draws.add((covered.wrap, other, id));
        continue;
      }
      // The part of a loaded ancestor that this tile covers.
      var found = false;
      for (var z = id.z - 1; z >= source.minZoom && z >= id.z - 8; z--) {
        final ancestor = _standIn(id.ancestorAt(z), styleZoom);
        if (ancestor != null) {
          draws.add((covered.wrap, ancestor, id));
          found = true;
          break;
        }
      }
      if (found) continue;
      // Loaded children, each covering a quarter.
      for (final child in id.children) {
        final mesh = _standIn(child, styleZoom);
        if (mesh != null) draws.add((covered.wrap, mesh, child));
      }
    }

    _schedule(source, wanted, styleZoom);
    _followStates();

    // On terrain the flat layers lie on the bare ground, which fills the
    // depth buffer: stay just in front of it.
    final depthLayer = terrain == null ? 0 : 1;
    final depthBias = terrain == null ? 0.0 : viewport.unitsPerPixel * 1.5;

    // Release slots that are no longer drawn, then update the rest.
    _slots.removeWhere((key, slot) {
      if (draws.contains(key)) return false;
      _release(slot);
      return true;
    });
    final fog = _fogParameters(viewport, frame.haze);
    // Whether the ground is the surface of another layer (a 3D model of
    // the world) rather than the map's own terrain.
    final onModel =
        layer.labelsOnly && terrain == null && viewport.terrain != null;
    final groundChange = switch (viewport.terrain) {
      final ChangingGround ground => ground.groundChange,
      _ => null,
    };
    final right = Vector3(viewport.rightX, 0, viewport.rightZ);
    final up = Vector3(viewport.upX, viewport.upY, viewport.upZ);
    final view = Vector3(viewport.viewX, viewport.viewY, viewport.viewZ);
    var animating = false;
    var labelsPending = false;
    for (final key in draws) {
      final (wrap, mesh, target) = key;
      mesh.lastUsedFrame = _frame;
      var slot = _slots[key];
      if (slot == null) {
        slot = _acquire(templates);
        _slots[key] = slot;
        _assign(slot, mesh, target);
      }
      final origin = _position(slot, mesh, wrap, viewport);

      slot.flatMaterial
        ..depthLayer = depthLayer
        ..depthBias = depthBias;
      final spriteTexture = _spriteTexture;
      if (spriteTexture != null && !identical(slot.sprites, spriteTexture)) {
        slot.sprites = spriteTexture;
        slot.flatMaterial.parameters
          ..setTexture(
            'sprites',
            spriteTexture.gpuTexture,
            sampler: spriteTexture.sampledSampler,
          )
          // Patterned lines take their proportions from it.
          ..setVec2(
            'sprite_size',
            Vector2(
              (_sprites?.width ?? 1).toDouble(),
              (_sprites?.height ?? 1).toDouble(),
            ),
          );
      }
      setGlobe(slot.flatMaterial, viewport.globe);
      // Bent onto the globe a tile is not where its box says it is.
      slot.flatNode.frustumCulled = viewport.globe.isFlat;
      final flat = slot.flatMaterial.parameters;
      flat.setFloat('zoom_t', zoom - mesh.styleZoom);
      flat.setFloat('units_per_pixel', viewport.unitsPerPixel);
      flat.setVec4('fog_color', fog.color);
      flat.setVec2('fog_range', fog.range);
      flat.setFloat('fade_out', fog.color.w == 0 ? 1 : 0);
      flat.setMat4('trims', _currentTrims);

      if (mesh.extrusion != null) {
        if (mesh.rise < 1 && mesh.lastRiseFrame != _frame) {
          mesh
            ..rise = (mesh.rise + frame.deltaSeconds / 0.4).clamp(0.0, 1.0)
            ..lastRiseFrame = _frame;
        }
        if (mesh.rise < 1) animating = true;
        final t = 1 - mesh.rise;
        final extrusion = slot.extrusionMaterial.parameters;
        extrusion.setFloat('height_scale', 1 - t * t * t);
        extrusion.setVec4('fog_color', fog.color);
        extrusion.setVec2('fog_range', fog.range);
      }

      // Labels are shown by the tile that owns them, not by stand-ins for
      // parts of it, so that no label appears twice.
      final labels = _hasLabels && target == mesh.id ? mesh.labels : null;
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
      }
      if (labels != null) {
        // On a ground that is another layer's 3D model, the labels of a
        // layer of labels stand on its surface. That surface changes while
        // the model streams in, so ask again now and then.
        if (!onModel ||
            (groundChange != null && labels.heightsOf == groundChange)) {
          // Nothing to ask.
        } else if (_clock.now - labels.heightsSetAt <= 0.4) {
          // Asked a moment ago; the ground has changed since: come back.
          if (groundChange != null) animating = true;
        } else {
          labels
            ..heightsSetAt = _clock.now
            ..heightsOf = groundChange;
          final moved = labels.setHeights(
            (sprite) =>
                viewport.sceneHeightAt(
                  origin.x + sprite.x,
                  origin.z + sprite.z,
                ) -
                origin.y,
            // A label keeps its place over small changes of the model.
            tolerance: viewport.unitsPerPixel,
          );
          if (moved) _labels.changed();
        }
        _labels.add(labels, origin.x, origin.z);
        // Text along bending roads is laid along them again for this zoom.
        labels.layout(viewport.unitsPerPixel, viewport.rightX, viewport.rightZ);
        setGlobe(slot.labelMaterial, viewport.globe);
        slot.labelMaterial.parameters
          ..setFloat('units_per_pixel', viewport.unitsPerPixel)
          ..setFloat('camera_distance', viewport.distance)
          ..setVec3('camera_right', right)
          ..setVec3('camera_up', up)
          ..setVec3('view_direction', view);
      } else if (_hasLabels &&
          target == mesh.id &&
          mesh.pendingLabels != null) {
        labelsPending = true;
        if (!_buildingLabels) _buildLabels(mesh, frame.pixelRatio);
      }
    }

    // Which labels show, and their fading, the map works out after the
    // frames of all layers: the labels of the layers above come first.
    final busy =
        animating ||
        wanted.any((id) {
          final raw = _raw[id];
          // Not asked for yet, on its way, or downloaded and being built;
          // a failed download is not waited for: its time to be tried again
          // wakes the map.
          return raw == null || raw.loading || !raw.failed;
        });
    if (busy) host.requestFrame();
    _loading = busy || labelsPending;
    if (_frame % 30 == 0) _evict();
    // Last: a floor switcher may pick another level, which styles the
    // tiles again.
    _reportLevels(cover.map((covered) => covered.id));
  }

  /// Hands in the labels that are on screen as they were drawn last, for a
  /// frame that updates nothing.
  void _keepLabels() {
    for (final slot in _slots.values) {
      final labels = slot.labels;
      if (labels == null) continue;
      final at = slot.labelNode.position;
      _labels.add(labels, at.x, at.z);
    }
  }

  /// A ready mesh of [id] to show while the wanted one is missing: the
  /// current style at the nearest zoom if there is one, else the previous
  /// style.
  _TileMesh? _standIn(TileId id, int styleZoom) {
    final list = _readyByTile[id];
    if (list == null) return null;
    _TileMesh? best;
    var bestScore = 1 << 30;
    for (final mesh in list) {
      final score =
          (_generation - mesh.generation) * 100 +
          (mesh.styleZoom - styleZoom).abs();
      if (score < bestScore) {
        bestScore = score;
        best = mesh;
      }
    }
    return best;
  }

  /// Starts downloads and mesh builds for [wanted], nearest first.
  void _schedule(
    ResolvedTileSource source,
    List<TileId> wanted,
    int styleZoom,
  ) {
    for (final id in wanted) {
      final raw = _raw.remove(id);
      if (raw != null) _raw[id] = raw; // Mark as recently used.
      if (raw == null || (raw.failed && _clock.now >= raw.retryAt)) {
        if (_activeFetches < _maxConcurrentFetches) {
          _fetch(source, id, raw);
        }
        continue;
      }
      if (!raw.isReady) continue;
      final key = (id, styleZoom, _generation);
      if (_meshes.containsKey(key)) continue;
      // Wait for the heights of the ground rather than build twice.
      final terrain = _terrain?.gridFor(id);
      if (terrain != null && !terrain.isFinal) continue;
      final bytes = raw.bytes;
      if (bytes == null) {
        // Nothing there: an empty mesh that is ready at once.
        final mesh = _TileMesh(id, styleZoom, _generation)
          ..tileSize = WebMercator.tileSizeUnits(id.z);
        _meshes[key] = mesh;
        if (_restated.remove(key) case final old?) _forget(old);
        _markReady(mesh);
        if (_floors != null) _levelsByTile[id] = const {};
        continue;
      }
      if (_activeBuilds < _maxConcurrentBuilds) _build(key, bytes, terrain);
    }
  }

  Future<void> _fetch(
    ResolvedTileSource source,
    TileId id,
    _RawTile? old,
  ) async {
    final raw = old ?? _RawTile();
    raw
      ..loading = true
      ..failed = false;
    _raw[id] = raw;
    _activeFetches++;
    final fetcher = _fetcher;
    try {
      final bytes = await fetcher.fetch(source, id);
      raw
        ..bytes = bytes
        ..loading = false
        ..failures = 0;
    } catch (error) {
      raw
        ..loading = false
        ..failed = true
        ..failures += 1
        ..retryAt = _clock.retryAt(raw.failures);
      if (raw.failures == 1) {
        debugPrint('flutter_gpu_map: ${withoutSecrets('$error')}');
        if (isAttached) host.report(MapLoadError.of(error, layer: layer));
      }
    } finally {
      _activeFetches--;
      if (isAttached) {
        _trimRaw();
        host.requestFrame();
      }
    }
  }

  void _trimRaw() {
    final max = layer.maxCachedTiles;
    if (_raw.length <= max) return;
    final remove = <TileId>[];
    for (final entry in _raw.entries) {
      if (_raw.length - remove.length <= max) break;
      if (!entry.value.loading) remove.add(entry.key);
    }
    for (final id in remove) {
      _raw.remove(id);
      // A tile drawn from its mesh keeps telling its levels.
      if (!_readyByTile.containsKey(id)) _levelsByTile.remove(id);
    }
  }

  Future<void> _build(
    _MeshKey key,
    Uint8List bytes,
    TerrainGrid? terrain,
  ) async {
    final (id, styleZoom, generation) = key;
    final mesh = _TileMesh(id, styleZoom, generation)
      ..stateVersion = host.controller.featureStateVersion(_style.source);
    _meshes[key] = mesh;
    _activeBuilds++;
    try {
      final data = await buildTileMeshInBackground(
        TileBuildJob(
          bytes: bytes,
          tile: id,
          styleZoom: styleZoom,
          style: _style,
          buildFlat: !layer.labelsOnly,
          buildExtrusions: !layer.labelsOnly,
          buildLabels: _hasLabels,
          terrain: terrain,
          sprites: _sprites?.images,
          spriteWidth: _sprites?.width ?? 0,
          spriteHeight: _sprites?.height ?? 0,
          levelKey: _floors?.key,
          states: _readsState
              ? host.controller.statesOf(_style.source)
              : const {},
        ),
      );
      if (!isAttached || _meshes[key] != mesh) return;
      mesh.stateIds = data.stateIds;
      // A tile built again for a feature state takes the place of the one
      // that stood in meanwhile.
      final old = _restated.remove(key);
      if (old != null) _forget(old);
      if (data.levels case final levels? when _floors != null) {
        _levelsByTile[id] = levels;
      }
      _upload(mesh, data, terrain);
      // Labels that no state changes keep their faded-in pictures; they
      // would otherwise appear again.
      final oldLabels = old?.labels;
      if (oldLabels != null && !_labelsReadState) {
        mesh.labels = oldLabels;
      } else if (data.labels.isNotEmpty) {
        mesh.pendingLabels = data.labels;
      }
      _markReady(mesh);
      // Its buildings already stand.
      if (old != null) mesh.rise = old.rise;
    } catch (error, stack) {
      // Shown as an empty tile rather than retried: the same bytes would
      // fail the same way.
      mesh.failed = true;
      if (isAttached && _meshes[key] == mesh) {
        if (_restated.remove(key) case final old?) _forget(old);
        _markReady(mesh);
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while building tile $id'),
        ),
      );
    } finally {
      _activeBuilds--;
      if (isAttached) host.requestFrame();
    }
  }

  void _upload(_TileMesh mesh, TileMeshData data, TerrainGrid? terrain) {
    mesh.tileSize = data.tileSize;
    final half = data.tileSize / 2;
    final flat = data.flat;
    if (!flat.isEmpty) {
      mesh.flat = MeshGeometry.fromArrays(
        positions: flat.positions,
        normals: flat.extrusions,
        texCoords: flat.widths,
        texCoords1: flat.slopes,
        tangents: flat.lineInfo,
        colors: flat.colors,
        indices: flat.indices,
        // Vector tiles carry geometry a little beyond their edge.
        bounds: Aabb3.minMax(
          Vector3(-half * 1.2, (terrain?.minHeight ?? 0) - 1, -half * 1.2),
          Vector3(half * 1.2, (terrain?.maxHeight ?? 0) + 1, half * 1.2),
        ),
        retainCpuData: false,
      );
      mesh.bytes += flat.vertexCount * 72 + flat.indices.lengthInBytes;
    }
    final extrusion = data.extrusion;
    if (!extrusion.isEmpty) {
      mesh.bytes +=
          extrusion.vertexCount * 72 + extrusion.indices.lengthInBytes;
      mesh.extrusion = MeshGeometry.fromArrays(
        positions: extrusion.positions,
        normals: extrusion.normals,
        texCoords: extrusion.heights,
        colors: extrusion.colors,
        indices: extrusion.indices,
        bounds: Aabb3.minMax(
          Vector3(-half * 1.2, extrusion.minHeight - 1, -half * 1.2),
          Vector3(half * 1.2, extrusion.maxHeight + 1, half * 1.2),
        ),
        retainCpuData: false,
      );
    }
  }

  Future<void> _buildLabels(_TileMesh mesh, double pixelRatio) async {
    final candidates = mesh.pendingLabels;
    if (candidates == null) return;
    mesh.pendingLabels = null;
    _buildingLabels = true;
    final style = _style;
    try {
      // A tile shown past its own zoom covers many screens: it needs
      // more labels to fill each of them.
      final maxLabels = (72 << (2 * (mesh.styleZoom - mesh.id.z).clamp(0, 2)))
          .clamp(72, 640);
      // Every one of the markers shows, and a tile may hold thousands.
      const maxOverlapping = 8192;
      final atlas = await buildLabelAtlas(
        candidates,
        style,
        mesh.styleZoom,
        pixelRatio: pixelRatio,
        sprites: _sprites,
        maxLabels: maxLabels,
        maxOverlapping: maxOverlapping,
      );
      if (atlas == null || !isAttached) return;
      mesh.labels = LabelSet(atlas);
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while drawing labels of tile ${mesh.id}'),
        ),
      );
    } finally {
      _buildingLabels = false;
      if (isAttached) host.requestFrame();
    }
  }

  void _markReady(_TileMesh mesh) {
    final others = _readyByTile[mesh.id] ??= [];
    mesh
      ..ready = true
      ..lastUsedFrame = _frame
      // Buildings rise out of the ground the first time a tile shows them,
      // not again when the tile is re-styled for another zoom.
      ..rise = others.any((m) => m.extrusion != null) ? 1 : 0;
    others.add(mesh);
  }

  _Slot _acquire(_Templates templates) {
    if (_freeSlots.isNotEmpty) return _freeSlots.removeLast();
    final slot = _Slot(templates);
    // Ground layers of every tile share one plane and are painted in order;
    // buildings are ordinary depth-tested geometry; labels go on top of
    // everything.
    slot.flatNode.renderOrder = groundRenderOrder;
    slot.labelNode
      ..renderOrder = overlayRenderOrder
      ..frustumCulled = false
      ..visible = false;
    node
      ..add(slot.flatNode)
      ..add(slot.extrusionNode)
      ..add(slot.labelNode);
    return slot;
  }

  void _release(_Slot slot) {
    slot.flatNode
      ..visible = false
      ..mesh = null;
    slot.extrusionNode
      ..visible = false
      ..mesh = null;
    slot.labelNode
      ..visible = false
      ..mesh = null;
    slot.labels = null;
    _freeSlots.add(slot);
  }

  /// Points [slot] at [mesh], showing only the part inside tile [target]
  /// ([mesh]'s own tile or a descendant of it).
  void _assign(_Slot slot, _TileMesh mesh, TileId target) {
    final d = target.z - mesh.id.z;
    final n = (1 << d).toDouble();
    final lx = target.x - (mesh.id.x << d);
    final ly = target.y - (mesh.id.y << d);
    // Tile space has z growing north, tile rows grow south.
    slot.clip.setValues(lx / n, 1 - (ly + 1) / n, (lx + 1) / n, 1 - ly / n);
    final inverseSize = 1 / mesh.tileSize;

    final flat = mesh.flat;
    slot.flatNode
      ..mesh = flat == null ? null : Mesh(flat, slot.flatMaterial)
      ..visible = flat != null;
    slot.flatMaterial.parameters
      ..setFloat('inv_tile_size', inverseSize)
      ..setVec4('clip', slot.clip);

    final extrusion = mesh.extrusion;
    slot.extrusionNode
      ..mesh = extrusion == null
          ? null
          : Mesh(extrusion, slot.extrusionMaterial)
      ..visible = extrusion != null;
    slot.extrusionMaterial.parameters
      ..setFloat('inv_tile_size', inverseSize)
      ..setVec4('clip', slot.clip);
  }

  /// Moves [slot] to where [mesh]'s tile is relative to the camera, and
  /// returns that position.
  Vector3 _position(
    _Slot slot,
    _TileMesh mesh,
    int wrap,
    MapViewport viewport,
  ) {
    final n = 1 << mesh.id.z;
    final x =
        ((mesh.id.x + 0.5) / n + wrap - viewport.centerX) *
        WebMercator.worldSize;
    final z =
        -((mesh.id.y + 0.5) / n - viewport.centerY) * WebMercator.worldSize;
    final position = Vector3(x, 0, z);
    slot.flatNode.position = position;
    slot.extrusionNode.position = position;
    slot.labelNode.position = position;
    return position;
  }

  ({Vector4 color, Vector2 range}) _fogParameters(
    MapViewport viewport,
    Color? haze,
  ) {
    // Toward the horizon the map fades into the haze of the sky, or
    // without a sky into its own background.
    final background = linearFromColor(haze ?? _style.background);
    // What lies on another map and has no haze to fade into fades out.
    final fades = haze == null && _isOverlay;
    return (
      color: Vector4(background.x, background.y, background.z, fades ? 0 : 1),
      range: Vector2(viewport.fadeDistance, viewport.horizonDistance),
    );
  }

  void _evict() {
    // Stand-ins for tiles of a feature state that left the view before
    // they were built again, or whose style was replaced.
    _restated.removeWhere((key, old) {
      final unused = old.generation == _generation
          ? old.lastUsedFrame < _frame - 60
          : old.lastUsedFrame < _frame - 30;
      if (unused) _forget(old);
      return unused;
    });
    var idleBytes = 0;
    for (final mesh in _meshes.values) {
      if (mesh.lastUsedFrame < _frame - 2) idleBytes += mesh.bytes;
    }
    if (_meshes.length <= _maxMeshes && idleBytes <= _maxIdleBytes) {
      // Still drop meshes of styles that are no longer current once their
      // replacements are on screen.
      _meshes.removeWhere((key, mesh) {
        final stale =
            mesh.ready &&
            mesh.generation != _generation &&
            mesh.lastUsedFrame < _frame - 30;
        if (stale) _forget(mesh);
        return stale;
      });
      return;
    }
    final candidates = [
      for (final mesh in _meshes.values)
        if (mesh.ready && mesh.lastUsedFrame < _frame - 2) mesh,
    ]..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    var excess = _meshes.length <= _maxMeshes
        ? 0
        : _meshes.length - _maxMeshes * 3 ~/ 4;
    for (final mesh in candidates) {
      if (excess <= 0 && idleBytes <= _maxIdleBytes) break;
      excess--;
      idleBytes -= mesh.bytes;
      _meshes.remove((mesh.id, mesh.styleZoom, mesh.generation));
      _forget(mesh);
    }
  }

  // Whether the style reads feature states, and whether labels do.
  bool _readsState = false;
  bool _labelsReadState = false;

  // Tiles being built again for a feature state, and the meshes that stand
  // in for them until then.
  final _restated = <_MeshKey, _TileMesh>{};

  /// Builds again the tiles that hold a feature whose state changed. Their
  /// meshes stay on screen until the new ones are ready.
  void _followStates() {
    if (!_readsState) return;
    final controller = host.controller;
    final source = _style.source;
    final version = controller.featureStateVersion(source);
    final stale = <_MeshKey>[];
    for (final MapEntry(:key, value: mesh) in _meshes.entries) {
      // Meshes still being built are looked at when they are ready: they
      // may have been started before the change.
      if (!mesh.ready ||
          mesh.generation != _generation ||
          mesh.stateVersion >= version) {
        continue;
      }
      final changed = controller.featureStatesChangedSince(
        source,
        mesh.stateVersion,
      );
      if (changed == null || (mesh.stateIds?.any(changed.contains) ?? false)) {
        stale.add(key);
      } else {
        mesh.stateVersion = version;
      }
    }
    for (final key in stale) {
      _restated[key] = _meshes.remove(key)!;
    }
    if (stale.isNotEmpty) host.requestFrame();
  }

  void _forget(_TileMesh mesh) {
    final list = _readyByTile[mesh.id];
    if (list == null) return;
    list.remove(mesh);
    if (list.isEmpty) {
      _readyByTile.remove(mesh.id);
      if (!_raw.containsKey(mesh.id)) _levelsByTile.remove(mesh.id);
    }
  }

  void _dropAllMeshes() {
    _slots.values.forEach(_release);
    _slots.clear();
    _meshes.clear();
    _restated.clear();
    _readyByTile.clear();
  }

  // The tiles that were read to answer hit tests: the last few, each with
  // the bytes it was read from and the version of the feature states its
  // features have.
  final _read = <TileId, (Uint8List, MvtTile, int)>{};

  MvtTile? _tileOf(TileId id) {
    final bytes = _raw[id]?.bytes;
    if (bytes == null) return null;
    final known = _read.remove(id);
    final reused = known != null && identical(known.$1, bytes);
    final tile = reused ? known.$2 : MvtTile.decode(bytes);
    // Taps and hover find what is drawn: features shown or hidden by their
    // state as the tiles show them.
    var version = reused ? known.$3 : -1;
    if (_readsState) {
      final now = host.controller.featureStateVersion(_style.source);
      if (now != version) {
        applyFeatureStates(tile, host.controller.statesOf(_style.source));
        version = now;
      }
    }
    _read[id] = (bytes, tile, version);
    if (_read.length > 8) _read.remove(_read.keys.first);
    return tile;
  }

  MapFeatureHit _hit(
    MapViewport viewport,
    StyleLayer styleLayer,
    MvtFeature feature, {
    required double x,
    required double y,
    required double z,
    bool overlay = false,
  }) {
    final position = viewport.sceneToLatLng(x, z);
    final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
    final properties = feature.properties;
    return MapFeatureHit(
      layer: layer,
      position: position,
      altitude: y * metersPerUnit,
      distance: viewport.distanceTo(x, y, z) * metersPerUnit,
      overlay: overlay,
      styleLayer: styleLayer,
      geometryType: feature.type,
      properties: properties,
      id: feature.id,
      feature: layer.mapData?.featureOf(properties),
    );
  }

  /// The label or marker under [point], if one shows there: in its
  /// rectangle, or in the shape of a turned icon.
  MapFeatureHit? _labelHit(MapViewport viewport, Offset point) => _labelHits(
    viewport,
    (measured) => LabelPlacer.covers(measured, point, 2),
    first: true,
  ).firstOrNull;

  /// The labels and markers that show where [inside] says of what
  /// `LabelPlacer.measure` gives for them, the last one drawn (the one on
  /// top) first; with [first] only that one.
  List<MapFeatureHit> _labelHits(
    MapViewport viewport,
    bool Function(
      ({List<double> boxes, Offset center, List<Offset>? icon}) measured,
    )
    inside, {
    bool first = false,
  }) {
    final hits = <MapFeatureHit>[];
    for (final entry in _slots.entries) {
      final labels = entry.value.labels;
      if (labels == null) continue;
      final (wrap, mesh, _) = entry.key;
      final n = 1 << mesh.id.z;
      final originX =
          ((mesh.id.x + 0.5) / n + wrap - viewport.centerX) *
          WebMercator.worldSize;
      final originZ =
          -((mesh.id.y + 0.5) / n - viewport.centerY) * WebMercator.worldSize;
      // The last one drawn is on top.
      for (var i = labels.sprites.length - 1; i >= 0; i--) {
        if (labels.shown[i] == 0) continue;
        final sprite = labels.sprites[i];
        final measured = LabelPlacer.measure(
          sprite,
          originX,
          originZ,
          viewport,
        );
        if (measured == null || !inside(measured)) continue;
        final index = sprite.styleIndex;
        if (index < 0 || index >= _style.layers.length) continue;
        final styleLayer = _style.layers[index];
        final tile = _tileOf(mesh.id);
        if (styleLayer is! SymbolStyle || tile == null) continue;
        final feature = findLabelFeature(
          tile,
          styleLayer,
          text: sprite.text,
          x: sprite.x / mesh.tileSize + 0.5,
          y: 0.5 - sprite.z / mesh.tileSize,
          zoom: mesh.styleZoom.toDouble(),
        );
        if (feature == null) continue;
        hits.add(
          _hit(
            viewport,
            styleLayer,
            feature,
            x: originX + sprite.x,
            y: sprite.y,
            z: originZ + sprite.z,
            overlay: true,
          ),
        );
        if (first) return hits;
      }
    }
    return hits;
  }

  @override
  List<MapHit> featuresIn(MapViewport viewport, Rect area) {
    if (!isAttached) return const [];
    final hits = <MapHit>[];
    final seen = <String>{};
    void add(MapFeatureHit hit) {
      // A feature is cut into the tiles it crosses: once is enough. Only a
      // feature with an id (or of the app's data) can be told apart from
      // another one that looks the same.
      final id = hit.stateId;
      if (id == null || seen.add('${hit.styleLayer.id}|$id')) hits.add(hit);
    }

    if (_hasLabels) {
      _labelHits(
        viewport,
        (measured) => LabelPlacer.overlaps(measured.boxes, area),
      ).forEach(add);
    }
    if (layer.labelsOnly) return hits;
    final ground = viewport.groundUnder(area);
    if (ground.isEmpty) return hits;
    final zoom = viewport.camera.zoom;
    final done = <(int, _TileMesh)>{};
    for (final (wrap, mesh, _) in _slots.keys) {
      if (!done.add((wrap, mesh))) continue;
      final tile = _tileOf(mesh.id);
      if (tile == null) continue;
      final m = 1 << mesh.id.z;
      final fractions = [
        for (final p in ground) ...[
          (viewport.centerX + p.x / WebMercator.worldSize - wrap) * m -
              mesh.id.x,
          (viewport.centerY - p.z / WebMercator.worldSize) * m - mesh.id.y,
        ],
      ];
      var minX = double.infinity, minY = double.infinity;
      var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
      for (var i = 0; i + 1 < fractions.length; i += 2) {
        minX = math.min(minX, fractions[i]);
        maxX = math.max(maxX, fractions[i]);
        minY = math.min(minY, fractions[i + 1]);
        maxY = math.max(maxY, fractions[i + 1]);
      }
      // Vector tiles carry a little beyond their edges.
      if (maxX < -0.1 || minX > 1.1 || maxY < -0.1 || minY > 1.1) continue;
      for (final found in findFeaturesIn(
        tile,
        _style,
        area: fractions,
        zoom: zoom,
        pixel: viewport.unitsPerPixel * m / WebMercator.worldSize,
      )) {
        final extent = tile.layers[found.layer.sourceLayer]?.extent ?? 4096;
        final place = placeIn(found.feature, fractions, extent);
        final x =
            ((mesh.id.x + place.x) / m + wrap - viewport.centerX) *
            WebMercator.worldSize;
        final z =
            -((mesh.id.y + place.y) / m - viewport.centerY) *
            WebMercator.worldSize;
        add(
          _hit(
            viewport,
            found.layer,
            found.feature,
            x: x,
            y: viewport.sceneHeightAt(x, z),
            z: z,
          ),
        );
      }
    }
    return hits;
  }

  @override
  MapHit? hitTest(MapViewport viewport, Offset point) {
    if (!isAttached) return null;
    if (_hasLabels) {
      final label = _labelHit(viewport, point);
      if (label != null) return label;
    }
    if (layer.labelsOnly) return null;
    final ground = viewport.screenToScene(point);
    if (ground == null) return null;
    // On the flat map of the world, in the copy of it that is on screen.
    final mx = viewport.centerX + ground.x / WebMercator.worldSize;
    final my = viewport.centerY - ground.z / WebMercator.worldSize;
    final zoom = viewport.camera.zoom;
    for (final (wrap, mesh, target) in _slots.keys) {
      final n = 1 << target.z;
      final tx = (mx - wrap) * n - target.x, ty = my * n - target.y;
      if (tx < 0 || tx >= 1 || ty < 0 || ty >= 1) continue;
      final tile = _tileOf(mesh.id);
      if (tile == null) return null;
      // In the tile the mesh was built from, which may stand in for the
      // tile that is wanted here.
      final m = 1 << mesh.id.z;
      double fx(double sceneX) =>
          (viewport.centerX + sceneX / WebMercator.worldSize - wrap) * m -
          mesh.id.x;
      double fy(double sceneZ) =>
          (viewport.centerY - sceneZ / WebMercator.worldSize) * m - mesh.id.y;
      final pixel = viewport.unitsPerPixel / mesh.tileSize;
      // A finger is some pixels wide where it touches; further away a
      // pixel covers more ground.
      final depth = viewport.depthOf(ground.x, ground.y, ground.z);
      final reach = 5 * pixel * (depth / viewport.distance).clamp(0.2, 20.0);
      final unitsPerMeter =
          1 /
          WebMercator.metersPerUnit(
            viewport.sceneToLatLng(ground.x, ground.z).latitude,
          );
      final ray = viewport.rayThrough(point);
      // Buildings only stand on the flat map, and are only seen from the
      // side by a camera that looks down at a slant.
      final sightAt = !viewport.globe.isFlat || ray.dy > -1e-6
          ? null
          : (double meters) {
              final t = (ground.y + meters * unitsPerMeter - ray.y) / ray.dy;
              return t <= 0
                  ? null
                  : (
                      x: fx(ray.x + ray.dx * t),
                      y: fy(ray.z + ray.dz * t),
                      t: t,
                    );
            };
      final found = findFeatureAt(
        tile,
        _style,
        x: fx(ground.x),
        y: fy(ground.z),
        zoom: zoom,
        pixel: pixel,
        reach: reach,
        sightAt: sightAt,
      );
      if (found == null) return null;
      final along = found.along;
      if (along != null && along != double.maxFinite) {
        // Where the line of sight meets the building.
        return _hit(
          viewport,
          found.layer,
          found.feature,
          x: ray.x + ray.dx * along,
          y: ray.y + ray.dy * along,
          z: ray.z + ray.dz * along,
        );
      }
      return _hit(
        viewport,
        found.layer,
        found.feature,
        x: ground.x,
        y: ground.y + found.height * unitsPerMeter,
        z: ground.z,
      );
    }
    return null;
  }

  @override
  void dispose() {
    final floors = _floors;
    if (floors != null) {
      floors.removeListener(_floorChanged);
      forgetFloorLevels(floors, this);
      _floors = null;
    }
    _dropAllMeshes();
    _raw.clear();
    _read.clear();
    _levelsByTile.clear();
    _resolved.stop();
    _clock.dispose();
    _fetcher.close();
    super.dispose();
  }
}
