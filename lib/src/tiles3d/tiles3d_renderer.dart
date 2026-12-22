import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart';

import '../cache/cache_control.dart';
import '../camera/map_camera.dart';
import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../layers/tiles3d_layer.dart';
import '../render/fmat_template.dart';
import '../render/globe_parameters.dart';
import '../render/model_renderer.dart' show ModelRenderer;
import '../render/retry.dart';
import '../splats/gltf_splats.dart';
import '../splats/packed_splats.dart';
import '../splats/splat_ground.dart';
import '../splats/splat_hit.dart';
import '../splats/splat_sort_wait.dart';
import '../tiles/url_privacy.dart';
import 'cesium_ion.dart';
import 'cutout.dart';
import 'ecef.dart';
import 'implicit_tiling.dart';
import 'surface.dart';
import 'tile_selection.dart';
import 'tile_content.dart';
import 'tile_features.dart';
import 'tile_uri.dart';
import 'tileset.dart';

/// A request that the server refused.
class TileRequestException extends http.ClientException {
  /// Creates the exception of an answer with [statusCode]. [uri] must not
  /// hold a key or token: it is printed.
  TileRequestException(this.statusCode, Uri uri)
    : super('HTTP $statusCode', uri);

  /// The HTTP status of the answer.
  final int statusCode;
}

/// Reads the features of a model, given the schema of its properties when
/// that is in a file of its own; a function of its own to run off the UI
/// thread.
TileFeatures? _readFeatures((TileModel, Map<String, Object?>?) job) =>
    readTileFeatures(job.$1.glb, batch: job.$1.batchTable, schema: job.$2);

/// What it takes to put the splats of a tile on the map.
typedef _SplatJob = ({
  GltfSplats splats,
  Float64List matrix,
  LocalProjection? projection,
});

/// Reads the splats of a tile and lays them out for the GPU; a function of
/// its own to run off the UI thread.
Future<(PackedSplats, SplatColorSpace)?> _readSplats(_SplatJob job) async {
  final found = await readGltfSplats(
    job.splats,
    job.matrix,
    project: job.projection?.project,
  );
  if (found == null) return null;
  final (data, colorSpace) = found;
  return (packForGpu(data), colorSpace);
}

/// The name of the nodes that draw splats.
const _splatsName = 'splats';

/// Whether [node] draws what is no surface: points, that only the shader
/// spreads, and splats. They are not trimmed, tell no height of the ground
/// and are hit in a way of their own.
bool _isCloud(Node node) => node.name == 'points' || node.name == _splatsName;

/// What is known once the root of a tileset is loaded.
typedef _Root = ({
  Tile3D tile,
  Tileset3DInfo info,
  _Access access,
  String? copyright,
});

/// The headers for the files of a tileset, and the server they are meant
/// for.
typedef _Access = ({Uri server, Map<String, String> headers});

/// The ground a [Tiles3DLayer] with `isGround` gives the map: the heights of
/// the tiles in view.
class _TilesSurface implements MapGroundSurface, ChangingGround {
  _TilesSurface(this._renderer);

  @override
  int groundChange = 0;

  // The tiles the heights were last read from.
  int _tiles = 0;

  /// Notes the tiles the ground is made of in this frame.
  void made(List<Tile3D> tiles) {
    var signature = tiles.length;
    for (final tile in tiles) {
      signature = 0x3fffffff & (signature + identityHashCode(tile));
    }
    if (signature != _tiles) {
      _tiles = signature;
      groundChange++;
    }
  }

  final Tiles3DRenderer _renderer;

  double _center = 0;
  bool _known = false;

  /// How far around the middle of the view to look for the ground, in
  /// normalized Mercator.
  double reach = 0;

  @override
  double get centerElevation => _center;

  @override
  double minHeight = 0;

  @override
  double maxHeight = 0;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) =>
      _renderer._heightAt(mercatorX, mercatorY) ?? _center;

  @override
  bool advance(double deltaSeconds, double centerX, double centerY) {
    // The lowest of the ground around the middle: the street rather than
    // the roofs beside it, so the camera does not jump over every house.
    double? target;
    for (var i = 0; i < 9; i++) {
      final angle = i * math.pi / 4;
      final r = i == 8 ? 0.0 : reach;
      final h = _renderer._heightAt(
        centerX + math.cos(angle) * r,
        centerY + math.sin(angle) * r,
      );
      if (h != null && (target == null || h < target)) target = h;
    }
    if (target == null) return false;
    if (!_known) {
      _known = true;
      _center = target;
      return true;
    }
    final difference = target - _center;
    if (difference.abs() < 0.01) {
      _center = target;
      return false;
    }
    _center += difference * (1 - math.exp(-deltaSeconds.clamp(0.0, 0.1) * 6));
    return true;
  }
}

/// Draws a [Tiles3DLayer]: walks the tile tree every frame, picks the tiles
/// whose detail matches the view, and streams their models into the scene.
class Tiles3DRenderer extends MapLayerRenderer<Tiles3DLayer> {
  /// Creates the renderer of [layer]. [now] tells the time of day.
  Tiles3DRenderer(super.layer, {DateTime Function() now = DateTime.now})
    : _now = now,
      _client = layer.httpClient ?? http.Client(),
      _ownsClient = layer.httpClient == null {
    node.name = '3d tiles';
  }

  static const int _maxConcurrentLoads = 6;

  // The most tiles whose models are read for the outline of the tileset.
  static const int _maxOutlineTiles = 48;

  // How often a tile may fail before the outline is made without it.
  static const int _maxOutlineFailures = 3;

  // How long the tiles in view may be trimmed anew in one frame.
  static const Duration _trimTime = Duration(milliseconds: 6);

  // How many nested tilesets are kept, and for how many frames at least.
  static const int _maxNestedTilesets = 256;
  static const int _nestedTilesetFrames = 300;

  // The least time between two sessions, in which a refusal is not taken
  // for a session that has run out.
  static const Duration _sessionTime = Duration(minutes: 10);

  final DateTime Function() _now;

  http.Client _client;
  bool _ownsClient;

  // The headers of the requests for tiles: the layer's, plus what Cesium
  // ion asks for.
  _Access? _access;

  // The schemas of the features of models that keep them in another file.
  final _schemas = <Uri, Future<Map<String, Object?>>>{};

  // What this layer clears in the layers below it.
  List<MapCutout> _cutouts = const [];

  // Whether the outline of the models is still to be worked out, and the
  // tiles it is made from.
  bool _outlinePending = false;
  final List<Tile3D> _outlineTiles = [];

  // The tiles the outline was made without, because they failed.
  final Set<Tile3D> _outlineMissed = {};

  // Whether a layer below would be cut at all.
  bool _cutWanted = false;

  // The ground this layer is, when it is the ground.
  late final _TilesSurface _surface = _TilesSurface(this);
  final _heights = <Tile3D, TileHeights>{};
  List<Tile3D> _ground = const [];

  // Whose data is in view, and for which set of tiles that was worked out.
  String? _credits;
  int _creditsOf = 0;

  // The cutouts of the layers above, and a number that changes with them.
  List<MapCutout> _cuts = const [];
  int _cutVersion = 0;

  bool _warnedUnreadable = false;

  // The geometry of trimmed tiles as it was loaded, to restore it.
  final _untrimmed = <Tile3D, List<(MeshPrimitive, Geometry)>>{};

  // The material that bends large tiles onto the globe, and the instances
  // of it in loaded tiles.
  Future<FmatTemplate>? _globeTemplate;
  final _bentMaterials = <Tile3D, List<PreprocessedMaterial>>{};

  // The splats in loaded tiles, each with the file they came in.
  final _splatSets = <Tile3D, List<(Uri, GaussianSplats)>>{};

  // How many splats are kept in memory when they are not in view: a million
  // of them take about 350 MB.
  static const int _maxIdleSplats = 2000000;

  // The loaded tiles that draw nothing but splats.
  final _softTiles = <Tile3D>{};

  bool _hardEdges = true;

  /// Splats fade out toward their rims, so a view of nothing else does
  /// without multisampling, which costs them more than anything.
  @override
  bool get hasHardEdges => _hardEdges;

  final _sortWait = SplatSortWait();

  // The material of point clouds, and the instances of it in loaded tiles.
  Future<FmatTemplate>? _pointTemplate;
  final _pointMaterials = <Tile3D, List<PreprocessedMaterial>>{};

  Tile3D? _root;
  String? _copyright;

  late final RetryClock _clock = RetryClock(() {
    if (isAttached) host.requestFrame();
  });

  late final RetryingLoad<_Root> _rootLoad = RetryingLoad(
    clock: _clock,
    onLoaded: _takeRoot,
    onFailed: (error) {
      debugPrint(
        'flutter_gpu_map: could not read tileset '
        '${withoutSecrets(layer.url)}: ${withoutSecrets('$error')}',
      );
      host.report(MapLoadError.of(error, layer: layer));
    },
    onSettled: () => host.requestFrame(),
  );

  // Whether the tileset was started over because its session had run out:
  // answers in the cache are of an old session then.
  bool _refreshed = false;

  // When the server gave out the session in use, by the time of day (the
  // map draws no frames while it rests); null when it may be one from the
  // cache, of whatever age.
  DateTime? _sessionSince;

  final Set<Tile3D> _loaded = {};

  // The tiles whose nested tilesets are loaded.
  final Set<Tile3D> _nested = {};
  // What to draw and what to download, chosen anew every frame.
  final TileSelection _selection = TileSelection();
  List<Tile3D> get _visible => _selection.visible;
  List<TileRequest> get _requests => _selection.requests;
  int _activeLoads = 0;
  int _frame = 0;
  int _epoch = 0;

  @override
  String? get attribution {
    final stated = layer.attribution;
    if (stated != null) return stated;
    final parts = [?_copyright, ?_credits];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  List<MapCutout> get cutouts => _cutouts;

  @override
  bool get honorsCutouts => true;

  @override
  MapGroundSurface? get surface => layer.isGround ? _surface : null;

  /// The outlines this layer cuts out of the layers below it.
  @visibleForTesting
  List<MapCutout> get debugCutouts => _cutouts;

  /// The number of tiles drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles => _visible.length;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    _useMapClient();
    _loadRoot();
  }

  /// Takes the client of the map's cache, unless the layer brings its own.
  void _useMapClient() {
    final shared = host.httpClient;
    if (layer.httpClient != null || shared == null) return;
    if (_ownsClient) _client.close();
    _client = shared;
    _ownsClient = false;
  }

  @override
  void didUpdateLayer(Tiles3DLayer oldLayer) {
    if (!identical(oldLayer.httpClient, layer.httpClient)) {
      if (_ownsClient) _client.close();
      _client = layer.httpClient ?? http.Client();
      _ownsClient = layer.httpClient == null;
      _useMapClient();
    }
    if (oldLayer.url != layer.url ||
        oldLayer.ionAssetId != layer.ionAssetId ||
        oldLayer.ionAccessToken != layer.ionAccessToken ||
        oldLayer.ionServer != layer.ionServer ||
        oldLayer.origin != layer.origin ||
        oldLayer.originHeight != layer.originHeight ||
        oldLayer.heading != layer.heading ||
        oldLayer.scale != layer.scale ||
        oldLayer.isGround != layer.isGround ||
        // The features are read while a tile loads.
        (layer.keepsFeatures && !oldLayer.keepsFeatures) ||
        !mapEquals(oldLayer.headers, layer.headers)) {
      _reset();
      _loadRoot();
    } else if (oldLayer.replaceBelow != layer.replaceBelow ||
        oldLayer.cutBelow != layer.cutBelow ||
        oldLayer.footprintInset != layer.footprintInset ||
        oldLayer.heightOffset != layer.heightOffset ||
        !listEquals(oldLayer.footprint, layer.footprint)) {
      // Raised or lowered, the layer sits differently on those below, and
      // on those above.
      _cutVersion++;
      _updateCutout();
    }
    host
      ..layerMetadataChanged()
      ..requestFrame();
  }

  void _reset() {
    _epoch++;
    for (final tile in _loaded) {
      final holder = tile.node;
      if (holder != null) node.remove(holder);
    }
    _loaded.clear();
    _visible.clear();
    _nested.clear();
    _schemas.clear();
    _untrimmed.clear();
    _pointMaterials.clear();
    _splatSets.clear();
    _softTiles.clear();
    _bentMaterials.clear();
    _heights.clear();
    _ground = const [];
    _cutouts = const [];
    _cutWanted = false;
    _outlinePending = false;
    _outlineTiles.clear();
    _outlineMissed.clear();
    _credits = null;
    _rootLoad.stop();
    _root = null;
    _access = null;
    _copyright = null;
  }

  /// Downloads [uri], with the headers of [access] (those for the tiles when
  /// left out) if it is on the server they are for. With [fresh], what the
  /// cache of the map has does not do.
  ///
  /// Whatever goes wrong on the way is an [http.ClientException]: all other
  /// errors are of files that cannot be read.
  Future<Uint8List> _get(Uri uri, {_Access? access, bool fresh = false}) async {
    access ??= _access;
    final http.Response response;
    try {
      response = await _client.get(
        uri,
        headers: {
          if (access != null && sameOrigin(uri, access.server))
            ...access.headers,
          if (fresh) ...reloadHeadersFor(_client),
        },
      );
    } on http.ClientException {
      rethrow;
    } on Object catch (error) {
      throw http.ClientException(withoutSecrets('$error'), shownUri(uri));
    }
    if (response.statusCode != 200) {
      throw TileRequestException(response.statusCode, shownUri(uri));
    }
    return response.bodyBytes;
  }

  /// Downloads a tileset. The addresses in one may hold the session, so
  /// after that has run out the cache is not asked.
  Future<Map<String, Object?>> _getTileset(Uri uri, {_Access? access}) async {
    final bytes = await _get(uri, access: access, fresh: _refreshed);
    final Object? json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?>) {
      throw FormatException('Not a tileset: ${shownUri(uri)}');
    }
    return json;
  }

  void _loadRoot({bool refresh = false}) {
    if (!isAttached) return;
    _refreshed = refresh;
    _rootLoad.start(_fetchRoot);
  }

  Future<_Root> _fetchRoot() async {
    final layer = this.layer;
    var address = layer.url;
    var headers = layer.headers;
    String? credit;
    final assetId = layer.ionAssetId;
    if (assetId != null) {
      final endpoint = await resolveIonEndpoint(
        _client,
        assetId: assetId,
        accessToken: layer.ionAccessToken ?? '',
        server: layer.ionServer,
        headers: _refreshed ? reloadHeadersFor(_client) : const {},
      );
      address = endpoint.url;
      credit = endpoint.attribution;
      headers = {...headers, ...endpoint.headers};
    }
    final uri = Uri.parse(address);
    final access = (server: uri, headers: headers);
    final json = await _getTileset(uri, access: access);
    final asset = json['asset'] as Map<String, Object?>?;
    final origin = layer.origin;
    final root = parseTileset(
      json,
      uri,
      parentTransform: origin == null
          ? null
          : Mat4d.eastNorthUp(
              origin.latitude * math.pi / 180,
              origin.longitude * math.pi / 180,
              layer.originHeight,
              heading: layer.heading * math.pi / 180,
              scale: layer.scale,
            ),
    );
    if (root == null) {
      throw FormatException('Tileset has no root: ${shownUri(uri)}');
    }
    final copyright = asset?['copyright'] as String?;
    final credits = [?credit, ?copyright].join(' · ');
    return (
      tile: root,
      info: Tileset3DInfo(
        center: LatLng(
          root.latitude * 180 / math.pi,
          root.longitude * 180 / math.pi,
        ),
        height: root.height,
        radius: root.radius,
        version: '${asset?['version'] ?? ''}',
      ),
      access: access,
      copyright: credits.isEmpty ? null : credits,
    );
  }

  void _takeRoot(_Root loaded) {
    _root = loaded.tile;
    _access = loaded.access;
    _copyright = loaded.copyright;
    final mayBeStored = !_refreshed && _client is ReloadingClient;
    _sessionSince = mayBeStored ? null : _now();
    _updateCutout();
    host
      ..layerMetadataChanged()
      ..report(MapLayerReady(layer));
    // A new session is nothing new to the app.
    if (_refreshed) return;
    final info = loaded.info;
    if (layer.moveCameraOnLoad) {
      final size = host.controller.size;
      host.controller.jumpTo(
        MapCamera(
          center: info.center,
          zoom: info.zoomToFit(size?.shortestSide ?? 600),
          pitch: 55,
          bearing: host.controller.camera.bearing,
        ),
      );
    }
    layer.onLoaded?.call(info);
  }

  /// Works out what this layer clears in the layers below it: the outline
  /// the layer states, or else the ground its own models cover, which is
  /// known once the coarsest of them are loaded (see [_gatherOutline]).
  void _updateCutout() {
    _outlinePending = false;
    for (final tile in _outlineTiles) {
      tile.pinned = false;
    }
    _outlineTiles.clear();
    // What is cut follows once the coarsest models are loaded: they tell
    // the outline, unless the layer states one, and how low the layers
    // below must lie.
    _outlinePending = _cutWanted && _root != null;
    const cutouts = <MapCutout>[];
    _cutouts = cutouts;
    if (isAttached) host.requestFrame();
  }

  /// Finds the coarsest tiles with models under [tile] and asks for those
  /// that are not loaded. Returns whether all of them are in [_outlineTiles];
  /// null when there are too many to make an outline from. A tile that keeps
  /// failing is left out, until it is there (see [_noteOutline]).
  bool? _gatherOutline(Tile3D tile) {
    bool isDue(Tile3DState state) =>
        state != Tile3DState.failed || _clock.now >= tile.retryAt;
    bool isLeftOut() {
      if (tile.failures < _maxOutlineFailures) return false;
      _outlineMissed.add(tile);
      return true;
    }

    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      if (isDue(tile.subtreeState)) {
        _requests.add(TileRequest(tile, 0, subtree: true, first: true));
      }
      return isLeftOut();
    }
    // Where a tile is missing, those below it tell the outline.
    if (tile.hasContent && !tile.hasExternalTileset && !tile.isMissing) {
      if (tile.state != Tile3DState.ready) {
        if (isDue(tile.state)) {
          _requests.add(TileRequest(tile, 0, first: true));
        }
        return isLeftOut();
      }
      if (_outlineTiles.length >= _maxOutlineTiles) return null;
      tile.pinned = true;
      _outlineTiles.add(tile);
      return true;
    }
    if (tile.hasExternalTileset && tile.state != Tile3DState.ready) {
      if (isDue(tile.state)) {
        _requests.add(TileRequest(tile, 0, first: true));
      }
      return isLeftOut();
    }
    var all = true;
    for (final child in tile.children) {
      final done = _gatherOutline(child);
      if (done == null) return null;
      if (!done) all = false;
    }
    return all;
  }

  /// Makes the outline again when [tile], which has just loaded, was left out
  /// of it.
  void _noteOutline(Tile3D tile) {
    if (_outlineMissed.remove(tile) && _cutWanted) _outlinePending = true;
  }

  /// Makes the cutouts of this layer from the models of its coarsest tiles,
  /// once they are loaded.
  void _findOutline(Tile3D root) {
    for (final tile in _outlineTiles) {
      tile.pinned = false;
    }
    _outlineTiles.clear();
    _outlineMissed.clear();
    final done = _gatherOutline(root);
    if (done == false) return;
    _outlinePending = false;
    var readable = done != null;
    final meshes = <SurfaceMesh>[];
    final splats = <PlacedSplats>[];
    // The models that the outline is read from are this far off the finer
    // ones at most; the layers below are pressed that much further down.
    // The splats of a coarse tile lie where they belong, only fewer of them.
    var error = 0.0;
    if (readable) {
      for (final tile in _outlineTiles) {
        var dx = tile.mercatorX - root.mercatorX;
        if (dx > 0.5) dx -= 1;
        if (dx < -0.5) dx += 1;
        dx *= WebMercator.worldSize;
        // Heights as on the map, not from the middle of the tile.
        final dy = tile.height * tile.unitsPerMeter;
        final dz = -(tile.mercatorY - root.mercatorY) * WebMercator.worldSize;
        final found = _surfaceMeshes(tile, dx: dx, dy: dy, dz: dz);
        if (found == null) {
          readable = false;
          break;
        }
        meshes.addAll(found);
        if (found.isNotEmpty) error = math.max(error, tile.geometricError);
        for (final (_, set)
            in _splatSets[tile] ?? const <(Uri, GaussianSplats)>[]) {
          splats.add((splats: set.data, dx: dx, dy: dy, dz: dz));
        }
      }
      if (splatGround(splats) case final ground?) meshes.add(ground);
    }
    final stated = layer.footprint;
    final hasOutline = stated != null && stated.length >= 3;
    if (!readable) {
      // Too many tiles, or models that cannot be read back: the stated
      // outline or the ground under the bounding volume is cut away.
      for (final tile in _outlineTiles) {
        tile.pinned = false;
      }
      _outlineTiles.clear();
      final volume = root.volume;
      _cutouts = [
        if (hasOutline)
          MapCutout.fromLatLng(stated)
        else if (volume != null)
          MapCutout.ofVolume(volume),
      ];
      host.requestFrame();
      return;
    }
    final cover = groundCover(
      meshes,
      minCell: 0.05 * root.unitsPerMeter,
      inset: layer.footprintInset * root.unitsPerMeter,
      floorMargin: (math.min(error, 3.0) + 0.2) * root.unitsPerMeter,
    );
    Float64List onMap(Float64List ring) => Float64List.fromList([
      for (var i = 0; i < ring.length; i += 2) ...[
        root.mercatorX + ring[i] / WebMercator.worldSize,
        root.mercatorY - ring[i + 1] / WebMercator.worldSize,
      ],
    ]);
    final grid = cover.floor;
    MapCutoutFloor? floor;
    if (grid != null && !layer.cutBelow) {
      final lift = layer.heightOffset * root.unitsPerMeter;
      floor = MapCutoutFloor(
        mercatorX: root.mercatorX,
        mercatorY: root.mercatorY,
        east: grid.originX,
        north: grid.originZ,
        cell: grid.cell,
        columns: grid.columns,
        rows: grid.rows,
        heights: Float32List.fromList([
          for (final height in grid.heights) height + lift,
        ]),
        lowest: grid.lowest + lift,
      );
    }
    _cutouts = [
      if (hasOutline)
        MapCutout.fromLatLng(stated, floor: floor)
      else
        for (final piece in cover.pieces)
          MapCutout(
            onMap(piece.outline),
            holes: [for (final hole in piece.holes) onMap(hole)],
            floor: floor,
          ),
    ];
    host.requestFrame();
  }

  /// The triangles of the models of [tile] in its local scene frame (`x`
  /// east and `z` north of its middle), moved by ([dx], [dz]). Null when a
  /// model cannot be read back.
  List<SurfaceMesh>? _surfaceMeshes(
    Tile3D tile, {
    double dx = 0,
    double dy = 0,
    double dz = 0,
  }) {
    final holder = tile.node;
    if (holder == null) return const [];
    final meshes = <SurfaceMesh>[];
    var readable = true;
    // The models as loaded, not as trimmed for a layer above.
    final original = <MeshPrimitive, Geometry>{
      for (final (primitive, geometry)
          in _untrimmed[tile] ?? const <(MeshPrimitive, Geometry)>[])
        primitive: geometry,
    };
    void visit(Node node, Matrix4 toHolder) {
      // Points and instanced models stand on the ground, they are not it.
      // The ground of splats is found in another way (see [splatGround]).
      if (_isCloud(node) || node.name == 'instance') return;
      final mesh = node.mesh;
      if (mesh != null) {
        for (final primitive in mesh.primitives) {
          final geometry = original[primitive] ?? primitive.geometry;
          if (!geometry.isReadable) {
            readable = false;
            continue;
          }
          final data = geometry.extractMeshData();
          if (data.primitiveType.name != 'triangle') continue;
          meshes.add(
            SurfaceMesh.from(
              data.positions,
              data.indices,
              toHolder.storage,
              dx: dx,
              dy: dy,
              dz: dz,
            ),
          );
        }
      }
      for (final child in node.children) {
        visit(child, toHolder.multiplied(child.localTransform));
      }
    }

    for (final child in holder.children) {
      visit(child, child.localTransform);
    }
    return readable ? meshes : null;
  }

  /// The material to draw a re-projected model with: for a model that is a
  /// photograph (unlit), one that bends with the globe and shows the same
  /// image; other models keep theirs and stay on the flat map.
  /// The new materials go into [bent].
  Material _bendable(
    Material original,
    FmatTemplate template,
    List<PreprocessedMaterial> bent,
  ) {
    if (original is! UnlitMaterial) return original;
    final material = template.create();
    final texture = original.baseColorTexture;
    final image = texture?.sampledTexture;
    if (texture != null && image != null) {
      material.parameters.setTexture(
        'image',
        image,
        sampler: texture.sampledSampler,
      );
    }
    material.parameters.setVec4('color', original.baseColorFactor);
    bent.add(material);
    return material;
  }

  /// The height of this layer's models at a place in normalized Mercator, in
  /// scene units, or null where the tiles that tell the height of the ground
  /// have none. Where several do, the finest one counts.
  double? _heightAt(double mercatorX, double mercatorY) {
    double? best;
    var error = double.infinity;
    for (final tile in _ground) {
      if (tile.geometricError >= error) continue;
      final heights = _heights[tile];
      if (heights == null) continue;
      var dx = mercatorX - tile.mercatorX;
      if (dx > 0.5) dx -= 1;
      if (dx < -0.5) dx += 1;
      final local = heights.at(
        dx * WebMercator.worldSize,
        -(mercatorY - tile.mercatorY) * WebMercator.worldSize,
      );
      if (local == null) continue;
      best = local + (tile.height + layer.heightOffset) * tile.unitsPerMeter;
      error = tile.geometricError;
    }
    return best;
  }

  /// Puts every corner of the models of a large [tile] where the map has
  /// that place, instead of the whole tile as one stiff piece. Returns the
  /// materials that bend with the globe.
  List<PreprocessedMaterial> _project(
    Tile3D tile,
    Node holder,
    FmatTemplate template,
  ) {
    final flat = <Node>[];
    final bent = <PreprocessedMaterial>[];
    var complete = true;
    void visit(Node node, Matrix4 toHolder) {
      // Points and splats are put in their places when they are made.
      if (_isCloud(node)) return;
      final mesh = node.mesh;
      if (mesh != null) {
        for (final primitive in mesh.primitives) {
          final geometry = primitive.geometry;
          if (!geometry.isReadable) {
            complete = false;
            continue;
          }
          final data = geometry.extractMeshData();
          if (data.primitiveType.name != 'triangle') {
            complete = false;
            continue;
          }
          final m = toHolder.storage;
          final from = data.positions;
          // The engine turns the front of a mirrored node around; the flat
          // copy is not mirrored, so its triangles are turned here.
          final count = data.indices?.length ?? from.length ~/ 3;
          final indices = Uint32List(count);
          final mirrored = toHolder.determinant() < 0;
          for (var i = 0; i + 2 < count; i += 3) {
            final b = data.indices?[i + 1] ?? i + 1;
            final c = data.indices?[i + 2] ?? i + 2;
            indices[i] = data.indices?[i] ?? i;
            indices[i + 1] = mirrored ? c : b;
            indices[i + 2] = mirrored ? b : c;
          }
          final positions = Float32List(from.length);
          for (var i = 0; i < from.length; i += 3) {
            final px = from[i], py = from[i + 1], pz = from[i + 2];
            final (x, y, z) = tile.projectLocal(
              m[0] * px + m[4] * py + m[8] * pz + m[12],
              m[1] * px + m[5] * py + m[9] * pz + m[13],
              m[2] * px + m[6] * py + m[10] * pz + m[14],
            );
            positions[i] = x;
            positions[i + 1] = y;
            positions[i + 2] = z;
          }
          Float32List? normals;
          final before = data.normals;
          if (before != null) {
            normals = Float32List(before.length);
            for (var i = 0; i + 2 < before.length; i += 3) {
              final nx = before[i], ny = before[i + 1], nz = before[i + 2];
              final x = m[0] * nx + m[4] * ny + m[8] * nz;
              final y = m[1] * nx + m[5] * ny + m[9] * nz;
              final z = m[2] * nx + m[6] * ny + m[10] * nz;
              final length = math.sqrt(x * x + y * y + z * z);
              final f = length == 0 ? 1.0 : 1 / length;
              normals[i] = x * f;
              normals[i + 1] = y * f;
              normals[i + 2] = z * f;
            }
          }
          flat.add(
            Node(name: node.name)
              // Bent onto the globe it is not where its box says it is; the
              // choice of tiles keeps what is out of view away.
              ..frustumCulled = false
              ..mesh = Mesh(
                MeshGeometry.fromArrays(
                  positions: positions,
                  normals: normals,
                  texCoords: data.texCoords,
                  texCoords1: data.texCoords1,
                  colors: data.colors,
                  tangents: data.tangents,
                  indices: indices,
                ),
                _bendable(primitive.material, template, bent),
              ),
          );
        }
      }
      for (final child in node.children) {
        visit(child, toHolder.multiplied(child.localTransform));
      }
    }

    final placed = holder.children.toList();
    for (final child in placed) {
      visit(child, child.localTransform);
    }
    // All or nothing: half a tile in another place helps nobody.
    if (!complete || flat.isEmpty) return const [];
    for (final node in placed) {
      if (!_isCloud(node)) holder.remove(node);
    }
    flat.forEach(holder.add);
    return bent;
  }

  /// Trims the models of [tile] to the cutouts of the layers above: inside
  /// one with a floor they are pressed down under it, inside one without
  /// every triangle is left out.
  void _trim(Tile3D tile) {
    tile.cutVersion = _cutVersion;
    final holder = tile.node;
    if (holder == null) return;
    // Back to the geometry as loaded.
    final before = _untrimmed.remove(tile);
    if (before != null) {
      for (final (primitive, geometry) in before) {
        primitive.geometry = geometry;
      }
    }
    // The cutouts that reach this tile, in its own frame: x east and z
    // north from its center, in scene units.
    final reach = tile.radius * tile.unitsPerMeter / WebMercator.worldSize;
    final reaching = [
      for (final cut in _cuts)
        if (cut.mayTouch(tile.mercatorX, tile.mercatorY, reach)) cut,
    ];
    if (reaching.isEmpty) return;
    // Cutouts with a floor press this tile down under the layer above;
    // the others cut it away.
    final cutting = [
      for (final cut in reaching)
        if (cut.floor == null) cut,
    ];
    final pressing = [
      for (final cut in reaching)
        if (cut.floor != null) cut,
    ];
    ({Float64List outline, List<Float64List> holes}) here(MapCutout cut) =>
        cut.around(tile.mercatorX, tile.mercatorY);
    final cutAreas = cutting.map(here).toList();
    final pressAreas = pressing.map(here).toList();
    final cutPolygons = [for (final area in cutAreas) area.outline];
    final cutHoles = [for (final area in cutAreas) area.holes];
    final pressPolygons = [for (final area in pressAreas) area.outline];
    final pressHoles = [for (final area in pressAreas) area.holes];
    // Floors are heights on the map; the tile's own corners are measured
    // from its middle.
    final base = (tile.height + layer.heightOffset) * tile.unitsPerMeter;
    final floors = [
      for (final cut in pressing)
        (double x, double z) =>
            cut.floor!.at(
              tile.mercatorX + x / WebMercator.worldSize,
              tile.mercatorY - z / WebMercator.worldSize,
            ) -
            base,
    ];
    var finest = double.infinity;
    for (final cut in pressing) {
      finest = math.min(finest, cut.floor!.cell);
    }
    // Down to about a quarter of a meter along a rim.
    final minEdge = 0.25 * tile.unitsPerMeter;

    final changed = <(MeshPrimitive, Geometry)>[];
    void visit(Node node, Matrix4 toHolder) {
      // Point clouds and splats are shown whole.
      if (_isCloud(node)) return;
      final mesh = node.mesh;
      if (mesh != null) {
        for (final primitive in mesh.primitives) {
          final geometry = primitive.geometry;
          if (!geometry.isReadable) {
            if (!_warnedUnreadable) {
              _warnedUnreadable = true;
              debugPrint(
                'flutter_gpu_map: a 3D tile cannot be trimmed for the layer '
                'above it, because its geometry cannot be read back.',
              );
            }
            continue;
          }
          final data = geometry.extractMeshData();
          if (data.primitiveType.name != 'triangle') continue;
          final transform = Float64List.fromList(toHolder.storage);
          CutMesh? trimmed;
          if (cutPolygons.isNotEmpty) {
            trimmed = cutMesh(
              positions: data.positions,
              indices: data.indices,
              normals: data.normals,
              texCoords: data.texCoords,
              texCoords1: data.texCoords1,
              colors: data.colors,
              tangents: data.tangents,
              transform: transform,
              polygons: cutPolygons,
              holes: cutHoles,
              minEdge: minEdge,
            );
          }
          if (pressPolygons.isNotEmpty) {
            trimmed =
                pressMesh(
                  positions: trimmed?.positions ?? data.positions,
                  indices: trimmed?.indices ?? data.indices,
                  normals: trimmed == null ? data.normals : trimmed.normals,
                  texCoords: trimmed == null
                      ? data.texCoords
                      : trimmed.texCoords,
                  texCoords1: trimmed == null
                      ? data.texCoords1
                      : trimmed.texCoords1,
                  colors: trimmed == null ? data.colors : trimmed.colors,
                  tangents: trimmed == null ? data.tangents : trimmed.tangents,
                  transform: transform,
                  polygons: pressPolygons,
                  holes: pressHoles,
                  floors: floors,
                  minEdge: minEdge,
                  // Fine enough to follow a floor that is not level.
                  maxInsideEdge: finest * 4,
                  maxDepth: 7,
                ) ??
                trimmed;
          }
          if (trimmed == null) continue;
          changed.add((primitive, geometry));
          primitive.geometry = MeshGeometry.fromArrays(
            positions: trimmed.positions,
            normals: trimmed.normals,
            texCoords: trimmed.texCoords,
            texCoords1: trimmed.texCoords1,
            colors: trimmed.colors,
            tangents: trimmed.tangents,
            indices: trimmed.indices,
          );
        }
      }
      for (final child in node.children) {
        visit(child, toHolder.multiplied(child.localTransform));
      }
    }

    for (final child in holder.children) {
      visit(child, child.localTransform);
    }
    if (changed.isNotEmpty) _untrimmed[tile] = changed;
  }

  bool _loading = true;

  @override
  bool get isLoading => _loading;

  @override
  void frame(MapFrame frame) {
    _frame++;
    _clock.advance(frame.deltaSeconds);
    _rootLoad.retry();
    final root = _root;
    // A tileset that failed is not waited for; it is tried again later.
    _loading = _rootLoad.isLoading;
    if (root == null) return;
    final viewport = frame.viewport;
    _selection.begin(
      viewport,
      maximumScreenSpaceError: layer.maximumScreenSpaceError,
      heightOffset: layer.heightOffset,
      frame: _frame,
      clock: _clock.now,
    );
    final cutWanted = layer.replaceBelow && host.hasCuttableBelow(this);
    if (cutWanted != _cutWanted) {
      _cutWanted = cutWanted;
      _updateCutout();
    }
    _selection.select(root);
    if (_outlinePending) _findOutline(root);

    for (final tile in _loaded) {
      tile.node!.visible = false;
    }
    // What the layers above have claimed for themselves.
    final cuts = host.cutoutsAbove(this);
    if (!listEquals(cuts, _cuts)) {
      _cuts = cuts;
      _cutVersion++;
    }
    final right = Vector3(viewport.rightX, 0, viewport.rightZ);
    final up = Vector3(viewport.upX, viewport.upY, viewport.upZ);
    final view = Vector3(viewport.viewX, viewport.viewY, viewport.viewZ);
    final globe = viewport.globe;
    final trimming = Stopwatch()..start();
    var trimmingLeft = false;
    for (final tile in _visible) {
      var (x, y, z) = _scenePosition(tile, viewport);
      if (tile.cutVersion != _cutVersion) {
        // A tile that is new is trimmed before it shows; those on screen
        // follow a change of the layers above a few at a time.
        if (tile.cutVersion < 0 || trimming.elapsed < _trimTime) {
          _trim(tile);
        } else {
          trimmingLeft = true;
        }
      }
      final bent = _bentMaterials[tile];
      if (bent != null) {
        // Large tiles are bent corner by corner in their material.
        for (final material in bent) {
          setGlobe(material, globe);
        }
      } else if (!globe.isFlat) {
        // Small ones go, as they are, to where their place is on the
        // globe, unless that is on its far side.
        if (globe.isHidden(x, z, viewport.eyeX, viewport.eyeY, viewport.eyeZ)) {
          continue;
        }
        (x, y, z) = globe.bend(x, y, z);
      }
      tile.node!
        ..visible = true
        ..position = Vector3(x, y, z);
      final points = _pointMaterials[tile];
      if (points != null) {
        for (final material in points) {
          material.parameters
            ..setFloat('point_size', layer.pointSize)
            ..setFloat('units_per_pixel', viewport.unitsPerPixel)
            ..setFloat('camera_distance', viewport.distance)
            ..setVec3('camera_right', right)
            ..setVec3('camera_up', up)
            ..setVec3('view_direction', view);
        }
      }
    }

    _hardEdges = !_visible.every(_softTiles.contains);

    if (layer.isGround) {
      // What the camera stands on: the tiles on screen that are fine
      // enough, and the ones found under the middle of the view.
      _selection.probe(root);
      _ground = [
        for (final tile in _visible)
          if (tile.geometricError <= _selection.groundTolerance &&
              _heights.containsKey(tile))
            tile,
        for (final tile in _selection.ground)
          if (_heights.containsKey(tile)) tile,
      ];
      _surface.made(_ground);
      var low = 0.0, high = 0.0;
      for (final tile in _ground) {
        final heights = _heights[tile]!;
        final base = (tile.height + layer.heightOffset) * tile.unitsPerMeter;
        low = math.min(low, base + heights.low);
        high = math.max(high, base + heights.high);
      }
      _surface
        ..minHeight = low
        ..maxHeight = high
        ..reach =
            viewport.unitsPerPixel *
            viewport.size.shortestSide *
            0.05 /
            WebMercator.worldSize;
    }
    // The credits follow what is on screen.
    final shown = Object.hashAll(_visible);
    if (shown != _creditsOf) {
      _creditsOf = shown;
      _updateCredits();
    }
    if (_requests.isNotEmpty) {
      _selection.sortRequests();
      for (final request in _requests) {
        if (_activeLoads >= _maxConcurrentLoads) break;
        final tile = request.tile;
        if (request.subtree) {
          if (tile.subtreeState != Tile3DState.loading) _loadSubtree(tile);
        } else if (tile.state != Tile3DState.loading) {
          _load(tile);
        }
      }
      // The map is asked for a frame when one of them is done.
    }
    if (trimmingLeft) host.requestFrame();
    final shownSplats = [
      for (final tile in _visible)
        if (_splatSets.containsKey(tile)) tile,
    ];
    _sortWait.frame(
      shownSplats.isEmpty
          ? null
          : (
              viewport.viewX,
              viewport.viewY,
              viewport.viewZ,
              Object.hashAll(shownSplats),
            ),
      frame.deltaSeconds,
    );
    if (_sortWait.isWaiting) host.requestFrame();
    _loading =
        trimmingLeft ||
        _sortWait.isWaiting ||
        _activeLoads > 0 ||
        _requests.any(
          (request) =>
              (request.subtree
                  ? request.tile.subtreeState
                  : request.tile.state) !=
              Tile3DState.failed,
        );
    if (_frame % 30 == 0) {
      _evict();
      _pruneNested();
    }
  }

  /// Where the center of [tile] is in the scene: Mercator meters relative
  /// to the camera center, with the height stretched like everything else.
  (double, double, double) _scenePosition(Tile3D tile, MapViewport viewport) {
    var dx = tile.mercatorX - viewport.centerX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    return (
      dx * WebMercator.worldSize,
      (tile.height + layer.heightOffset) * tile.unitsPerMeter,
      -(tile.mercatorY - viewport.centerY) * WebMercator.worldSize,
    );
  }

  /// The names in the `asset.copyright` of the models in view, the most
  /// frequent first.
  void _updateCredits() {
    final counts = <String, int>{};
    for (final tile in _visible) {
      for (final name in tile.copyrights) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    final names = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final credits = names.isEmpty ? null : names.join(', ');
    if (credits == _credits) return;
    _credits = credits;
    host.layerMetadataChanged();
  }

  /// Downloads the subtree file rooted at [tile] and fills in that part of
  /// the tree.
  Future<void> _loadSubtree(Tile3D tile) async {
    tile.subtreeState = Tile3DState.loading;
    _activeLoads++;
    final epoch = _epoch;
    try {
      final uri = tile.subtreeUri;
      final bytes = await _get(uri);
      final external = <String, Uint8List>{
        for (final name in Subtree.externalBuffers(bytes))
          name: await _get(resolveTileUri(uri, name)),
      };
      if (!isAttached || epoch != _epoch) return;
      tile
        ..applySubtree(
          Subtree.parse(
            bytes,
            octree: tile.implicit!.tiling.isOctree,
            external: external,
          ),
        )
        ..failures = 0;
      _noteOutline(tile);
    } catch (error) {
      if (!isAttached || epoch != _epoch) return;
      // Without its subtree the tile has nothing below it.
      tile.subtreeState = _noteFailure(tile, error, 'a 3D Tiles subtree');
      _refreshIfExpired(error);
    } finally {
      _activeLoads--;
      if (tile.subtreeState == Tile3DState.loading) {
        tile.subtreeState = Tile3DState.unloaded;
      }
      if (isAttached) host.requestFrame();
    }
  }

  Future<void> _load(Tile3D tile) async {
    tile.state = Tile3DState.loading;
    _activeLoads++;
    final epoch = _epoch;
    try {
      if (tile.hasExternalTileset) {
        final uri = tile.contentUris.first;
        final json = await _getTileset(uri);
        if (!isAttached || epoch != _epoch) return;
        final root = parseTileset(
          json,
          uri,
          parentTransform: tile.transform,
          parentAdditive: tile.additive,
          parent: tile,
        );
        if (root != null) tile.children.add(root);
        tile
          ..state = Tile3DState.ready
          ..failures = 0;
        _nested.add(tile);
        _noteOutline(tile);
        return;
      }

      final holder = Node(
        name: tile.contentUris.first.pathSegments.lastOrNull ?? '',
      );
      final toLocal = tile.ecefToLocalScene;
      final copyrights = <String>{};
      void credit(String? copyright) {
        for (final name in (copyright ?? '').split(';')) {
          if (name.trim().isNotEmpty) copyrights.add(name.trim());
        }
      }

      final splatSets = <(Uri, GaussianSplats)>[];
      Future<void> addSplats(Uri uri, SplatModel model) async {
        final _SplatJob job = (
          splats: model.splats,
          matrix: tile.modelToLocalScene(
            toLocal: toLocal,
            rtcCenter: model.rtcCenter,
            gltfOffset: model.gltfOffset,
            mirrored: false,
          ),
          projection: tile.isProjected ? tile.projection : null,
        );
        final read = await compute(_readSplats, job);
        if (read == null) return;
        final (packed, colorSpace) = read;
        final splats = drawableSplats(packed, colorSpace: colorSpace);
        splatSets.add((uri, splats));
        holder.add(
          Node(name: _splatsName)
            // Over the ground of all layers, which is see-through as well,
            // and under the labels.
            ..renderOrder = ModelRenderer.renderOrder
            ..addComponent(SplatComponent(splats)),
        );
      }

      final pointMaterials = <PreprocessedMaterial>[];
      var bentMaterials = const <PreprocessedMaterial>[];
      for (final uri in tile.contentUris) {
        var bytes = await _get(uri);
        if (!isAttached || epoch != _epoch) return;
        if (uri.path.endsWith('.gltf')) {
          final splats = await gltfFileSplats(
            bytes,
            (name) => _get(resolveTileResource(uri, name)),
          );
          if (splats != null) {
            await addSplats(uri, SplatModel(splats));
            if (!isAttached || epoch != _epoch) return;
            credit(gltfCopyright(bytes));
            if (!splats.hasMeshes) continue;
            bytes = utf8.encode(jsonEncode(splats.withoutSplats));
          }
          final model = await Node.fromGltfBytes(
            bytes,
            resolveUri: (relative) => _get(resolveTileResource(uri, relative)),
            onWarning: (_) {},
          );
          final placed = _place(model, tile, toLocal, null);
          holder.add(placed);
          _contentOf[placed] = uri;
          credit(gltfCopyright(bytes));
          continue;
        }
        final contents = decodeTile(bytes);
        for (final content in contents.models) {
          final model = await Node.fromGlbBytes(content.glb, onWarning: (_) {});
          final placed = _place(
            model,
            tile,
            toLocal,
            content.rtcCenter,
            gltfOffset: content.gltfOffset,
          );
          holder.add(placed);
          _contentOf[placed] = uri;
          if (layer.keepsFeatures) {
            try {
              final job = (content, await _schemaOf(content.glb, uri));
              final features = kIsWeb
                  ? _readFeatures(job)
                  : await compute(_readFeatures, job);
              if (!isAttached || epoch != _epoch) return;
              if (features != null) _featuresOf[placed] = features;
            } on Object catch (error) {
              // The model is shown all the same, as one feature.
              debugPrint(
                'flutter_gpu_map: could not read the features of '
                '${shownUri(uri)}: ${withoutSecrets('$error')}',
              );
            }
          }
          credit(content.copyright);
        }
        for (final instanced in contents.instances) {
          final file = prepareGlb(
            instanced.glb ?? await _get(resolveTileUri(uri, instanced.uri!)),
          );
          credit(file.copyright);
          final model = await Node.fromGlbBytes(file.glb, onWarning: (_) {});
          for (var i = 0; i < instanced.transforms.length; i++) {
            final placed = _place(
              i == 0 ? model : model.clone(),
              tile,
              toLocal,
              null,
              instance: instanced.transforms[i],
              gltfOffset: file.gltfOffset,
            )..name = 'instance';
            holder.add(placed);
            _contentOf[placed] = uri;
          }
        }
        for (final model in contents.splats) {
          await addSplats(uri, model);
          if (!isAttached || epoch != _epoch) return;
          credit(model.copyright);
        }
        for (final cloud in contents.points) {
          final template = await (_pointTemplate ??= FmatTemplate.load(
            'points',
          ));
          final material = template.create();
          pointMaterials.add(material);
          holder.add(_points(cloud, tile, toLocal, material));
        }
      }
      if (!isAttached || epoch != _epoch) return;
      if (tile.isProjected) {
        final template = await (_globeTemplate ??= FmatTemplate.load(
          'tiles3d',
        ));
        if (!isAttached || epoch != _epoch) return;
        bentMaterials = _project(tile, holder, template);
      }
      holder.visible = false;
      node.add(holder);
      _tileOf[holder] = tile;
      tile
        ..node = holder
        ..state = Tile3DState.ready
        ..failures = 0
        ..copyrights = copyrights.toList()
        ..lastUsedFrame = _frame;
      _loaded.add(tile);
      if (pointMaterials.isNotEmpty) _pointMaterials[tile] = pointMaterials;
      if (bentMaterials.isNotEmpty) _bentMaterials[tile] = bentMaterials;
      if (splatSets.isNotEmpty) _splatSets[tile] = splatSets;
      if (holder.children.every((node) => node.name == _splatsName)) {
        _softTiles.add(tile);
      }
      _noteOutline(tile);
      if (layer.isGround) {
        final heights = TileHeights.build(_surfaceMeshes(tile) ?? const []);
        if (heights != null) _heights[tile] = heights;
      }
    } catch (error) {
      if (!isAttached || epoch != _epoch) return;
      tile.state = _noteFailure(
        tile,
        error,
        '3D tile ${shownUri(tile.contentUris.first)}',
      );
      _refreshIfExpired(error);
    } finally {
      _activeLoads--;
      if (tile.state == Tile3DState.loading) tile.state = Tile3DState.unloaded;
      if (isAttached) host.requestFrame();
    }
  }

  /// Reports that [what] of [tile] failed with [error], the first time it
  /// does, and returns the state it is in now: failed, to be tried again, or
  /// ready without anything in it when another try cannot help, because the
  /// server has no such file or the file cannot be read.
  Tile3DState _noteFailure(Tile3D tile, Object error, String what) {
    if (++tile.failures == 1) {
      debugPrint(
        'flutter_gpu_map: could not load $what: ${withoutSecrets('$error')}',
      );
      host.report(MapLoadError.of(error, layer: layer));
    }
    final isFinal = error is TileRequestException
        ? const {404, 410}.contains(error.statusCode)
        : error is! http.ClientException;
    if (isFinal) {
      tile.isMissing = true;
      _noteOutline(tile);
      return Tile3DState.ready;
    }
    tile.retryAt = _clock.retryAt(tile.failures);
    return Tile3DState.failed;
  }

  /// The schema of the properties of [glb], a model in the file at [uri],
  /// when it is in a file of its own. The models of a tileset share it.
  Future<Map<String, Object?>?> _schemaOf(Uint8List glb, Uri uri) async {
    final name = schemaUriOf(glb);
    if (name == null) return null;
    final address = resolveTileUri(uri, name);
    try {
      return await (_schemas[address] ??= _get(address).then(
        (bytes) => jsonDecode(utf8.decode(bytes)) as Map<String, Object?>,
      ));
    } on Object {
      _schemas.remove(address);
      rethrow;
    }
  }

  /// Starts over with a new root when [error] says that the server no
  /// longer knows this session: the addresses in a tileset of Google's or of
  /// Cesium ion are only good for some hours.
  void _refreshIfExpired(Object error) {
    if (error is! TileRequestException || !isAttached) return;
    if (!const {400, 401, 403}.contains(error.statusCode)) return;
    if (_root == null) return;
    final since = _sessionSince;
    if (since != null && _now().difference(since) < _sessionTime) return;
    _reset();
    _loadRoot(refresh: true);
  }

  /// Wraps an imported [model] in a node that takes it from glTF space to
  /// [tile]'s local scene frame.
  Node _place(
    Node model,
    Tile3D tile,
    Float64List toLocal,
    List<double>? rtcCenter, {
    Float64List? instance,
    List<double>? gltfOffset,
  }) {
    final matrix = tile.modelToLocalScene(
      toLocal: toLocal,
      rtcCenter: rtcCenter,
      instance: instance,
      gltfOffset: gltfOffset,
    );
    return Node(
      localTransform: Matrix4.fromFloat32List(Float32List.fromList(matrix)),
    )..add(model);
  }

  static double _linear(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

  /// A node that draws [cloud]: four corners per point, spread into a
  /// square facing the camera by the point material.
  Node _points(
    PointCloud cloud,
    Tile3D tile,
    Float64List toLocal,
    PreprocessedMaterial material,
  ) {
    var matrix = Mat4d.multiply(toLocal, tile.transform);
    final rtc = cloud.rtcCenter;
    if (rtc != null) {
      matrix = Mat4d.multiply(
        matrix,
        Mat4d.translation(rtc[0], rtc[1], rtc[2]),
      );
    }
    // The points of a large tile are put where the map has their places,
    // one by one, like the corners of a large model.
    final projected = tile.isProjected;
    final count = cloud.length;
    final positions = Float32List(count * 12);
    final corners = Float32List(count * 12);
    final colors = Float32List(count * 16);
    final indices = Uint32List(count * 6);
    final rgba = cloud.colors;
    final constant = cloud.constantColor;
    for (var i = 0; i < count; i++) {
      final r = _linear(rgba == null ? constant[0] : rgba[i * 4] / 255);
      final g = _linear(rgba == null ? constant[1] : rgba[i * 4 + 1] / 255);
      final b = _linear(rgba == null ? constant[2] : rgba[i * 4 + 2] / 255);
      var x = cloud.positions[i * 3].toDouble();
      var y = cloud.positions[i * 3 + 1].toDouble();
      var z = cloud.positions[i * 3 + 2].toDouble();
      if (projected) {
        final (lx, ly, lz) = Mat4d.transformPoint(matrix, x, y, z);
        (x, y, z) = tile.projectLocal(lx, ly, lz);
      }
      for (var v = 0; v < 4; v++) {
        final p = (i * 4 + v) * 3;
        positions[p] = x;
        positions[p + 1] = y;
        positions[p + 2] = z;
        corners[p] = v.isOdd ? 1 : -1;
        corners[p + 1] = v >= 2 ? 1 : -1;
        final c = (i * 4 + v) * 4;
        colors[c] = r;
        colors[c + 1] = g;
        colors[c + 2] = b;
        colors[c + 3] = 1;
      }
      final base = i * 4, o = i * 6;
      indices[o] = base;
      indices[o + 1] = base + 1;
      indices[o + 2] = base + 2;
      indices[o + 3] = base + 1;
      indices[o + 4] = base + 3;
      indices[o + 5] = base + 2;
    }
    return Node(
        name: 'points',
        localTransform: projected
            ? Matrix4.identity()
            : Matrix4.fromFloat32List(Float32List.fromList(matrix)),
      )
      ..frustumCulled = false
      ..mesh = Mesh(
        MeshGeometry.fromArrays(
          positions: positions,
          normals: corners,
          colors: colors,
          indices: indices,
          retainCpuData: false,
        ),
        material,
      );
  }

  static int _countSplats(List<(Uri, GaussianSplats)>? sets) =>
      (sets ?? const []).fold(0, (sum, set) => sum + set.$2.count);

  void _evict() {
    final excess = _loaded.length - layer.maxLoadedTiles;
    var idleSplats = 0;
    for (final MapEntry(key: tile, value: sets) in _splatSets.entries) {
      if (tile.lastUsedFrame < _frame - 1) idleSplats += _countSplats(sets);
    }
    if (excess <= 0 && idleSplats <= _maxIdleSplats) return;
    final candidates = [
      for (final tile in _loaded)
        if (tile.lastUsedFrame < _frame - 1 && !tile.pinned) tile,
    ]..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    for (final (index, tile) in candidates.indexed) {
      final splats = _countSplats(_splatSets[tile]);
      if (index >= excess && (splats == 0 || idleSplats <= _maxIdleSplats)) {
        continue;
      }
      idleSplats -= splats;
      final holder = tile.node;
      if (holder != null) node.remove(holder);
      tile
        ..node = null
        ..cutVersion = -1
        ..state = Tile3DState.unloaded;
      _loaded.remove(tile);
      _untrimmed.remove(tile);
      _pointMaterials.remove(tile);
      _splatSets.remove(tile);
      _softTiles.remove(tile);
      _bentMaterials.remove(tile);
      _heights.remove(tile);
    }
  }

  /// Forgets nested tilesets that were not in view for long: a walk over the
  /// whole world would otherwise keep the tree of every place it passed. They
  /// are downloaded again (from the cache, if there is one) when they are
  /// needed.
  void _pruneNested() {
    if (_nested.length <= _maxNestedTilesets) return;
    bool isInUse(Tile3D tile) =>
        tile.node != null ||
        tile.pinned ||
        tile.state == Tile3DState.loading ||
        tile.subtreeState == Tile3DState.loading ||
        tile.lastUsedFrame >= _frame - _nestedTilesetFrames ||
        tile.children.any(isInUse);
    void forget(Tile3D tile) {
      _nested.remove(tile);
      tile.children.forEach(forget);
    }

    final oldest = _nested.toList()
      ..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    for (final tile in oldest) {
      if (_nested.length <= _maxNestedTilesets) break;
      if (!_nested.contains(tile) || isInUse(tile)) continue;
      forget(tile);
      tile
        ..children.clear()
        ..state = Tile3DState.unloaded;
    }
  }

  // What a hit needs to know about the nodes of the models: which tile a
  // holder is of, which file a model came in, and its features.
  static final _tileOf = Expando<Tile3D>('tile');
  static final _contentOf = Expando<Uri>('content');
  static final _featuresOf = Expando<TileFeatures>('features');

  @override
  MapHit? hitTest(MapViewport viewport, Offset point) {
    // On the globe the models are drawn bent, away from where the scene
    // has them.
    if (!isAttached || !viewport.globe.isFlat) return null;
    final ray = viewport.rayThrough(point);
    final hit = raycastNode(
      node,
      Ray.originDirection(
        Vector3(ray.x, ray.y, ray.z),
        Vector3(ray.dx, ray.dy, ray.dz),
      ),
      // Points are corners without an area until the shader spreads them.
      where: (node) => !_isCloud(node),
    );
    final splats = _hitSplats(viewport, ray);
    if (splats != null && (hit == null || splats.distance < hit.distance)) {
      return _hitAt(
        viewport,
        splats.x,
        splats.y,
        splats.z,
        distance: splats.distance,
        content: splats.content,
      );
    }
    if (hit == null) return null;

    // The model the hit is in: the child of its tile's holder.
    Node? model = hit.node;
    while (model != null && !identical(model.parent?.parent, node)) {
      model = model.parent;
    }
    final holder = model?.parent;
    final tile = holder == null ? null : _tileOf[holder];
    final content = model == null ? null : _contentOf[model];

    int? featureId;
    String? featureClass;
    var properties = const <String, Object?>{};
    final features = model == null ? null : _featuresOf[model];
    if (features != null) {
      final found = _featureAt(features, model!, hit);
      if (found != null) {
        featureId = found.id;
        final table = found.table;
        if (table != null && table < features.tables.length) {
          featureClass = features.tables[table].className;
          properties = features.tables[table].row(found.id);
        }
      }
    }

    final at = hit.worldPoint;
    return _hitAt(
      viewport,
      at.x,
      at.y,
      at.z,
      distance: hit.distance,
      content: content ?? tile?.contentUris.firstOrNull,
      featureId: featureId,
      featureClass: featureClass,
      properties: properties,
    );
  }

  Tiles3DHit _hitAt(
    MapViewport viewport,
    double x,
    double y,
    double z, {
    required double distance,
    Uri? content,
    int? featureId,
    String? featureClass,
    Map<String, Object?> properties = const {},
  }) {
    final position = viewport.sceneToLatLng(x, z);
    final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
    return Tiles3DHit(
      layer: layer,
      position: position,
      altitude: y * metersPerUnit,
      distance: distance * metersPerUnit,
      content: shownUri(content ?? Uri.tryParse(layer.url) ?? Uri()),
      featureId: featureId,
      featureClass: featureClass,
      properties: properties,
    );
  }

  /// Where [ray] meets the splats on screen first.
  ({double x, double y, double z, double distance, Uri content})? _hitSplats(
    MapViewport viewport,
    ({double x, double y, double z, double dx, double dy, double dz}) ray,
  ) {
    ({double x, double y, double z, double distance, Uri content})? nearest;
    final length = math.sqrt(
      ray.dx * ray.dx + ray.dy * ray.dy + ray.dz * ray.dz,
    );
    for (final tile in _visible) {
      final sets = _splatSets[tile];
      if (sets == null) continue;
      final (x, y, z) = _scenePosition(tile, viewport);
      for (final (uri, splats) in sets) {
        final t = hitSplats(
          splats.data,
          ray.x - x,
          ray.y - y,
          ray.z - z,
          ray.dx / length,
          ray.dy / length,
          ray.dz / length,
          bounds: splats.bounds,
        );
        if (t == null || t >= (nearest?.distance ?? double.infinity)) continue;
        nearest = (
          x: ray.x + ray.dx / length * t,
          y: ray.y + ray.dy / length * t,
          z: ray.z + ray.dz / length * t,
          distance: t,
          content: uri,
        );
      }
    }
    return nearest;
  }

  /// The feature of [model] that [hit] is on, by the [features] read from
  /// its file: null when the hit mesh tells none apart, or is no longer
  /// the mesh of the file (re-projected onto the map, or cut open).
  ({int id, int? table})? _featureAt(
    TileFeatures features,
    Node model,
    SceneRaycastHit hit,
  ) {
    // The hit mesh's number among the meshes of the model, counted the way
    // the file lists them.
    var ordinal = -1, count = 0;
    void visit(Node node) {
      final mesh = node.mesh;
      if (mesh != null) {
        if (identical(node, hit.node)) ordinal = count + hit.primitiveIndex;
        count += mesh.primitives.length;
      }
      node.children.forEach(visit);
    }

    visit(model);
    if (ordinal < 0 || count != features.primitives.length) return null;
    final ids = features.primitives[ordinal];
    final geometry = hit.node.mesh!.primitives[hit.primitiveIndex].geometry;
    if (ids == null || !geometry.isReadable) return null;
    final data = geometry.extractMeshData();
    if (data.vertexCount != features.vertexCounts[ordinal]) return null;
    // The corner of the triangle nearest to the hit.
    final weights = hit.barycentrics;
    final nearest = weights.x >= weights.y && weights.x >= weights.z
        ? 0
        : weights.y >= weights.z
        ? 1
        : 2;
    final at = hit.triangleIndex * 3 + nearest;
    final indices = data.indices;
    final corner = indices == null ? at : indices[at];
    if (corner < 0 || corner >= ids.ids.length) return null;
    final id = ids.ids[corner];
    if (id < 0 || id == ids.nullId) return null;
    return (id: id, table: ids.table);
  }

  @override
  void dispose() {
    _reset();
    _clock.dispose();
    if (_ownsClient) _client.close();
    super.dispose();
  }
}
