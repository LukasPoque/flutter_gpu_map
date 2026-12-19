import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart';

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
import 'cesium_ion.dart';
import 'cutout.dart';
import 'ecef.dart';
import 'implicit_tiling.dart';
import 'surface.dart';
import 'tile_selection.dart';
import 'tile_content.dart';
import 'tile_features.dart';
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

/// Reads the features of [model]; a function of its own to run off the UI
/// thread.
TileFeatures? _readFeatures(TileModel model) =>
    readTileFeatures(model.glb, batch: model.batchTable);

/// [uri] without its query, which may hold an API key or a session.
Uri _shown(Uri uri) => uri.hasQuery ? uri.replace(query: '') : uri;

/// What to print for [error]: never an address with a key in it.
String _describe(Object error) => switch (error) {
  TileRequestException() => error.message,
  http.ClientException() => error.message,
  _ => '$error',
};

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
  /// Creates the renderer of [layer].
  Tiles3DRenderer(super.layer)
    : _client = layer.httpClient ?? http.Client(),
      _ownsClient = layer.httpClient == null {
    node.name = '3d tiles';
  }

  static const int _maxConcurrentLoads = 6;

  // The most tiles whose models are read for the outline of the tileset.
  static const int _maxOutlineTiles = 48;

  http.Client _client;
  bool _ownsClient;

  // The headers of every request: the layer's, plus what Cesium ion asks
  // for.
  Map<String, String> _headers = const {};

  // What this layer clears in the layers below it.
  List<MapCutout> _cutouts = const [];

  // Whether the outline of the models is still to be worked out, and the
  // tiles it is made from.
  bool _outlinePending = false;
  final List<Tile3D> _outlineTiles = [];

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

  // The material of point clouds, and the instances of it in loaded tiles.
  Future<FmatTemplate>? _pointTemplate;
  final _pointMaterials = <Tile3D, List<PreprocessedMaterial>>{};

  Tile3D? _root;
  bool _loadingRoot = false;
  double _rootRetryAt = 0;
  double _rootLoadedAt = 0;
  int _rootFailures = 0;
  bool _gltfIsZUp = false;
  String? _copyright;

  final Set<Tile3D> _loaded = {};
  // What to draw and what to download, chosen anew every frame.
  final TileSelection _selection = TileSelection();
  List<Tile3D> get _visible => _selection.visible;
  List<TileRequest> get _requests => _selection.requests;
  int _activeLoads = 0;
  int _frame = 0;
  int _epoch = 0;
  double _clock = 0;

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
    _untrimmed.clear();
    _pointMaterials.clear();
    _bentMaterials.clear();
    _heights.clear();
    _ground = const [];
    _cutouts = const [];
    _cutWanted = false;
    _outlinePending = false;
    _outlineTiles.clear();
    _credits = null;
    _root = null;
    _rootFailures = 0;
    _rootRetryAt = 0;
    _copyright = null;
  }

  Future<Uint8List> _get(Uri uri) async {
    final response = await _client.get(uri, headers: _headers);
    if (response.statusCode != 200) {
      throw TileRequestException(response.statusCode, _shown(uri));
    }
    return response.bodyBytes;
  }

  Future<Map<String, Object?>> _getJson(Uri uri) async {
    final Object? json = jsonDecode(utf8.decode(await _get(uri)));
    if (json is! Map<String, Object?>) {
      throw FormatException('Not a tileset: ${_shown(uri)}');
    }
    return json;
  }

  Future<void> _loadRoot() async {
    if (_loadingRoot || !isAttached) return;
    _loadingRoot = true;
    final epoch = _epoch;
    try {
      _headers = layer.headers;
      var address = layer.url;
      String? credit;
      final assetId = layer.ionAssetId;
      if (assetId != null) {
        final endpoint = await resolveIonEndpoint(
          _client,
          assetId: assetId,
          accessToken: layer.ionAccessToken ?? '',
          server: layer.ionServer,
        );
        if (!isAttached || epoch != _epoch) return;
        address = endpoint.url;
        credit = endpoint.attribution;
        _headers = {...layer.headers, ...endpoint.headers};
      }
      final uri = Uri.parse(address);
      final json = await _getJson(uri);
      if (!isAttached || epoch != _epoch) return;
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
        throw FormatException('Tileset has no root: ${_shown(uri)}');
      }
      _gltfIsZUp = '${asset?['gltfUpAxis']}'.toUpperCase() == 'Z';
      final copyright = asset?['copyright'] as String?;
      _copyright = [?credit, ?copyright].join(' · ');
      if (_copyright!.isEmpty) _copyright = null;
      _root = root;
      _rootLoadedAt = _clock;
      _rootFailures = 0;
      _updateCutout();
      final info = Tileset3DInfo(
        center: LatLng(
          root.latitude * 180 / math.pi,
          root.longitude * 180 / math.pi,
        ),
        height: root.height,
        radius: root.radius,
        version: '${asset?['version'] ?? ''}',
      );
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
      host
        ..layerMetadataChanged()
        ..report(MapLayerReady(layer))
        ..requestFrame();
    } catch (error) {
      if (!isAttached || epoch != _epoch) return;
      _rootFailures++;
      _rootRetryAt = _clock + (1 << (_rootFailures - 1).clamp(0, 5));
      debugPrint(
        'flutter_gpu_map: could not read tileset '
        '${_shown(Uri.parse(layer.url))}: ${_describe(error)}',
      );
      if (_rootFailures == 1) host.report(MapLoadError.of(error, layer: layer));
      host.requestFrame();
    } finally {
      _loadingRoot = false;
    }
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
  /// null when there are too many to make an outline from.
  bool? _gatherOutline(Tile3D tile) {
    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      if (tile.subtreeState != Tile3DState.failed || _clock >= tile.retryAt) {
        _requests.add(TileRequest(tile, 0, subtree: true, first: true));
      }
      return false;
    }
    if (tile.hasContent && !tile.hasExternalTileset) {
      if (tile.state != Tile3DState.ready) {
        if (tile.state != Tile3DState.failed || _clock >= tile.retryAt) {
          _requests.add(TileRequest(tile, 0, first: true));
        }
        return false;
      }
      if (_outlineTiles.length >= _maxOutlineTiles) return null;
      tile.pinned = true;
      _outlineTiles.add(tile);
      return true;
    }
    if (tile.hasExternalTileset && tile.state != Tile3DState.ready) {
      if (tile.state != Tile3DState.failed || _clock >= tile.retryAt) {
        _requests.add(TileRequest(tile, 0, first: true));
      }
      return false;
    }
    var all = true;
    for (final child in tile.children) {
      final done = _gatherOutline(child);
      if (done == null) return null;
      if (!done) all = false;
    }
    return all;
  }

  /// Makes the cutouts of this layer from the models of its coarsest tiles,
  /// once they are loaded.
  void _findOutline(Tile3D root) {
    for (final tile in _outlineTiles) {
      tile.pinned = false;
    }
    _outlineTiles.clear();
    final done = _gatherOutline(root);
    if (done == false) return;
    _outlinePending = false;
    var readable = done != null;
    final meshes = <SurfaceMesh>[];
    if (readable) {
      for (final tile in _outlineTiles) {
        var dx = tile.mercatorX - root.mercatorX;
        if (dx > 0.5) dx -= 1;
        if (dx < -0.5) dx += 1;
        final found = _surfaceMeshes(
          tile,
          dx: dx * WebMercator.worldSize,
          // Heights as on the map, not from the middle of the tile.
          dy: tile.height * tile.unitsPerMeter,
          dz: -(tile.mercatorY - root.mercatorY) * WebMercator.worldSize,
        );
        if (found == null) {
          readable = false;
          break;
        }
        meshes.addAll(found);
      }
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
    // The models that the outline is read from are this far off the finer
    // ones at most; the layers below are pressed that much further down.
    var error = 0.0;
    for (final tile in _outlineTiles) {
      error = math.max(error, tile.geometricError);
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
    if (grid != null) {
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
      if (node.name == 'points' || node.name == 'instance') return;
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
  Material _bendable(Tile3D tile, Material original, FmatTemplate template) {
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
    (_bentMaterials[tile] ??= []).add(material);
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
  /// that place, instead of the whole tile as one stiff piece.
  void _project(Tile3D tile, Node holder, FmatTemplate template) {
    final flat = <Node>[];
    var complete = true;
    void visit(Node node, Matrix4 toHolder) {
      // Points are put in their places when they are made.
      if (node.name == 'points') return;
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
                _bendable(tile, primitive.material, template),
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
    if (!complete || flat.isEmpty) return;
    for (final node in placed) {
      if (node.name != 'points') holder.remove(node);
    }
    flat.forEach(holder.add);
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
    Float64List local(Float64List ring) => Float64List.fromList([
      for (var i = 0; i < ring.length; i += 2) ...[
        (ring[i] - tile.mercatorX) * WebMercator.worldSize,
        -(ring[i + 1] - tile.mercatorY) * WebMercator.worldSize,
      ],
    ]);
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
    List<Float64List> outlines(List<MapCutout> cuts) => [
      for (final cut in cuts) local(cut.outline),
    ];
    List<List<Float64List>> holesOf(List<MapCutout> cuts) => [
      for (final cut in cuts) [for (final hole in cut.holes) local(hole)],
    ];
    final cutPolygons = outlines(cutting), cutHoles = holesOf(cutting);
    final pressPolygons = outlines(pressing), pressHoles = holesOf(pressing);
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
            retainCpuData: false,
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
    _clock += frame.deltaSeconds;
    final root = _root;
    // A tileset that failed is not waited for; it is tried again later.
    _loading = root == null && (_loadingRoot || _rootFailures == 0);
    if (root == null) {
      if (!_loadingRoot) {
        if (_clock >= _rootRetryAt) {
          _loadRoot();
        } else {
          host.requestFrame();
        }
      }
      return;
    }
    final viewport = frame.viewport;
    _selection.begin(
      viewport,
      maximumScreenSpaceError: layer.maximumScreenSpaceError,
      heightOffset: layer.heightOffset,
      frame: _frame,
      clock: _clock,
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
    for (final tile in _visible) {
      var (x, y, z) = _scenePosition(tile, viewport);
      if (tile.cutVersion != _cutVersion) _trim(tile);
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
      host.requestFrame();
    }
    _loading =
        _activeLoads > 0 ||
        _requests.any(
          (request) =>
              (request.subtree
                  ? request.tile.subtreeState
                  : request.tile.state) !=
              Tile3DState.failed,
        );
    if (_frame % 30 == 0) _evict();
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
          name: await _get(uri.resolve(name)),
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
    } catch (error) {
      tile
        ..subtreeState = Tile3DState.failed
        ..failures += 1
        ..retryAt = _clock + (1 << (tile.failures - 1).clamp(0, 5));
      if (tile.failures == 1) {
        debugPrint(
          'flutter_gpu_map: could not load a 3D Tiles subtree: '
          '${_describe(error)}',
        );
        if (isAttached) host.report(MapLoadError.of(error, layer: layer));
      }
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
        final json = await _getJson(uri);
        if (!isAttached || epoch != _epoch) return;
        final root = parseTileset(
          json,
          uri,
          parentTransform: tile.transform,
          parentAdditive: tile.additive,
          parent: tile,
        );
        if (root != null) tile.children.add(root);
        tile.state = Tile3DState.ready;
        return;
      }

      final holder = Node(name: tile.contentUris.first.pathSegments.last);
      final toLocal = tile.ecefToLocalScene;
      final copyrights = <String>{};
      for (final uri in tile.contentUris) {
        final bytes = await _get(uri);
        if (!isAttached || epoch != _epoch) return;
        if (uri.path.endsWith('.gltf')) {
          final model = await Node.fromGltfBytes(
            bytes,
            resolveUri: (relative) => _get(uri.resolve(relative)),
            onWarning: (_) {},
          );
          holder.add(_place(model, tile, toLocal, null));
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
              final features = kIsWeb
                  ? _readFeatures(content)
                  : await compute(_readFeatures, content);
              if (!isAttached || epoch != _epoch) return;
              if (features != null) _featuresOf[placed] = features;
            } on Object catch (error) {
              // The model is shown all the same, as one feature.
              debugPrint(
                'flutter_gpu_map: could not read the features of '
                '${_shown(uri)}: ${_describe(error)}',
              );
            }
          }
          for (final name in (content.copyright ?? '').split(';')) {
            if (name.trim().isNotEmpty) copyrights.add(name.trim());
          }
        }
        for (final instanced in contents.instances) {
          final glb = instanced.glb ?? await _get(uri.resolve(instanced.uri!));
          final model = await Node.fromGlbBytes(glb, onWarning: (_) {});
          for (var i = 0; i < instanced.transforms.length; i++) {
            holder.add(
              _place(
                i == 0 ? model : model.clone(),
                tile,
                toLocal,
                null,
                instance: instanced.transforms[i],
              )..name = 'instance',
            );
          }
        }
        for (final cloud in contents.points) {
          final template = await (_pointTemplate ??= FmatTemplate.load(
            'points',
          ));
          final material = template.create();
          (_pointMaterials[tile] ??= []).add(material);
          holder.add(_points(cloud, tile, toLocal, material));
        }
      }
      if (!isAttached || epoch != _epoch) return;
      if (tile.isProjected) {
        final template = await (_globeTemplate ??= FmatTemplate.load(
          'tiles3d',
        ));
        if (!isAttached || epoch != _epoch) return;
        _project(tile, holder, template);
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
      if (layer.isGround) {
        final heights = TileHeights.build(_surfaceMeshes(tile) ?? const []);
        if (heights != null) _heights[tile] = heights;
      }
    } catch (error) {
      tile
        ..state = Tile3DState.failed
        ..failures += 1
        ..retryAt = _clock + (1 << (tile.failures - 1).clamp(0, 5));
      if (tile.failures == 1) {
        debugPrint(
          'flutter_gpu_map: could not load 3D tile '
          '${_shown(tile.contentUris.first)}: ${_describe(error)}',
        );
        if (isAttached) host.report(MapLoadError.of(error, layer: layer));
      }
      _refreshIfExpired(error);
    } finally {
      _activeLoads--;
      if (tile.state == Tile3DState.loading) tile.state = Tile3DState.unloaded;
      if (isAttached) host.requestFrame();
    }
  }

  /// Starts over with a new root when [error] says that the server no
  /// longer knows this session: the addresses in a tileset of Google's or of
  /// Cesium ion are only good for some hours.
  void _refreshIfExpired(Object error) {
    if (error is! TileRequestException || !isAttached) return;
    if (!const {400, 401, 403}.contains(error.statusCode)) return;
    if (_root == null || _clock - _rootLoadedAt < 600) return;
    _reset();
    _loadRoot();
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
      gltfIsZUp: _gltfIsZUp,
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

  void _evict() {
    final excess = _loaded.length - layer.maxLoadedTiles;
    if (excess <= 0) return;
    final candidates = [
      for (final tile in _loaded)
        if (tile.lastUsedFrame < _frame - 1 && !tile.pinned) tile,
    ]..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    for (final tile in candidates.take(excess)) {
      final holder = tile.node;
      if (holder != null) node.remove(holder);
      tile
        ..node = null
        ..cutVersion = -1
        ..state = Tile3DState.unloaded;
      _loaded.remove(tile);
      _untrimmed.remove(tile);
      _pointMaterials.remove(tile);
      _bentMaterials.remove(tile);
      _heights.remove(tile);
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
      where: (node) => node.name != 'points',
    );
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
    final position = viewport.sceneToLatLng(at.x, at.z);
    final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
    return Tiles3DHit(
      layer: layer,
      position: position,
      altitude: at.y * metersPerUnit,
      distance: hit.distance * metersPerUnit,
      content: _shown(
        content ?? tile?.contentUris.firstOrNull ?? Uri.parse(layer.url),
      ),
      featureId: featureId,
      featureClass: featureClass,
      properties: properties,
    );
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
    if (_ownsClient) _client.close();
    super.dispose();
  }
}
