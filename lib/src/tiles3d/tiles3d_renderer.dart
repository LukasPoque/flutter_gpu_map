import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart';

import '../camera/map_camera.dart';
import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../layers/map_layer.dart';
import '../layers/tiles3d_layer.dart';
import '../render/fmat_template.dart';
import 'cesium_ion.dart';
import 'cutout.dart';
import 'ecef.dart';
import 'implicit_tiling.dart';
import 'tile_content.dart';
import 'tileset.dart';

class _Request {
  _Request(this.tile, this.distance, {this.subtree = false});

  final Tile3D tile;
  final double distance;

  /// Whether the tile's subtree file is wanted rather than its content.
  final bool subtree;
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

  static const int _maxConcurrentLoads = 4;

  // glTF is y-up, 3D Tiles is z-up: (x, y, z) -> (x, -z, y).
  static final Float64List _yUpToZUp = Float64List(16)
    ..[0] = 1
    ..[6] = 1
    ..[9] = -1
    ..[15] = 1;

  // The glTF importer mirrors z to enter the engine's left-handed space;
  // this undoes it, because the tile matrix does the whole conversion.
  static final Float64List _unmirror = Mat4d.identity()..[10] = -1;

  http.Client _client;
  bool _ownsClient;

  // The headers of every request: the layer's, plus what Cesium ion asks
  // for.
  Map<String, String> _headers = const {};

  // What this layer clears in the layers below it.
  MapCutout? _cutout;

  // The cutouts of the layers above, and a number that changes with them.
  List<MapCutout> _cuts = const [];
  int _cutVersion = 0;

  bool _warnedUnreadable = false;

  // The geometry of trimmed tiles as it was loaded, to restore it.
  final _untrimmed = <Tile3D, List<(MeshPrimitive, Geometry)>>{};

  // The material of point clouds, and the instances of it in loaded tiles.
  Future<FmatTemplate>? _pointTemplate;
  final _pointMaterials = <Tile3D, List<PreprocessedMaterial>>{};

  Tile3D? _root;
  bool _loadingRoot = false;
  double _rootRetryAt = 0;
  int _rootFailures = 0;
  bool _gltfIsZUp = false;
  String? _copyright;

  final Set<Tile3D> _loaded = {};
  final List<Tile3D> _visible = [];
  final List<_Request> _requests = [];
  int _activeLoads = 0;
  int _frame = 0;
  int _epoch = 0;
  double _clock = 0;

  @override
  String? get attribution => layer.attribution ?? _copyright;

  @override
  List<MapCutout> get cutouts {
    final cutout = _cutout;
    return cutout == null ? const [] : [cutout];
  }

  /// The number of tiles drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles => _visible.length;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    _loadRoot();
  }

  @override
  void didUpdateLayer(Tiles3DLayer oldLayer) {
    if (!identical(oldLayer.httpClient, layer.httpClient)) {
      if (_ownsClient) _client.close();
      _client = layer.httpClient ?? http.Client();
      _ownsClient = layer.httpClient == null;
    }
    if (oldLayer.url != layer.url ||
        oldLayer.ionAssetId != layer.ionAssetId ||
        oldLayer.ionAccessToken != layer.ionAccessToken ||
        oldLayer.ionServer != layer.ionServer ||
        oldLayer.origin != layer.origin ||
        oldLayer.originHeight != layer.originHeight ||
        oldLayer.heading != layer.heading ||
        oldLayer.scale != layer.scale ||
        !mapEquals(oldLayer.headers, layer.headers)) {
      _reset();
      _loadRoot();
    } else if (oldLayer.replaceBelow != layer.replaceBelow ||
        !listEquals(oldLayer.footprint, layer.footprint)) {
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
    _cutout = null;
    _root = null;
    _rootFailures = 0;
    _rootRetryAt = 0;
    _copyright = null;
  }

  Future<Uint8List> _get(Uri uri) async {
    final response = await _client.get(uri, headers: _headers);
    if (response.statusCode != 200) {
      throw http.ClientException('HTTP ${response.statusCode}', uri);
    }
    return response.bodyBytes;
  }

  Future<Map<String, Object?>> _getJson(Uri uri) async {
    final Object? json = jsonDecode(utf8.decode(await _get(uri)));
    if (json is! Map<String, Object?>) {
      throw FormatException('Not a tileset: $uri');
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
      if (root == null) throw FormatException('Tileset has no root: $uri');
      _gltfIsZUp = '${asset?['gltfUpAxis']}'.toUpperCase() == 'Z';
      final copyright = asset?['copyright'] as String?;
      _copyright = [?credit, ?copyright].join(' · ');
      if (_copyright!.isEmpty) _copyright = null;
      _root = root;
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
        ..requestFrame();
    } catch (error) {
      if (!isAttached || epoch != _epoch) return;
      _rootFailures++;
      _rootRetryAt = _clock + (1 << (_rootFailures - 1).clamp(0, 5));
      debugPrint(
        'flutter_gpu_map: could not read tileset ${layer.url}: $error',
      );
      host.requestFrame();
    } finally {
      _loadingRoot = false;
    }
  }

  /// Works out what this layer clears in the layers below it.
  void _updateCutout() {
    final root = _root;
    final volume = root?.volume;
    MapCutout? cutout;
    if (layer.replaceBelow) {
      final footprint = layer.footprint;
      if (footprint != null && footprint.length >= 3) {
        cutout = MapCutout.fromLatLng(footprint);
      } else if (volume != null) {
        cutout = MapCutout.ofVolume(volume);
      }
    }
    _cutout = cutout;
    if (isAttached) host.requestFrame();
  }

  /// Trims the models of [tile] to the cutouts of the layers above: every
  /// triangle whose middle lies in one is left out.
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
    final polygons = <Float64List>[
      for (final cut in _cuts)
        if (cut.mayTouch(tile.mercatorX, tile.mercatorY, reach))
          Float64List.fromList([
            for (var i = 0; i < cut.outline.length; i += 2) ...[
              (cut.outline[i] - tile.mercatorX) * WebMercator.worldSize,
              -(cut.outline[i + 1] - tile.mercatorY) * WebMercator.worldSize,
            ],
          ]),
    ];
    if (polygons.isEmpty) return;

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
          final cut = cutMesh(
            positions: data.positions,
            indices: data.indices,
            normals: data.normals,
            texCoords: data.texCoords,
            texCoords1: data.texCoords1,
            colors: data.colors,
            tangents: data.tangents,
            transform: Float64List.fromList(toHolder.storage),
            polygons: polygons,
            // Down to about a quarter of a meter.
            minEdge: 0.25 * tile.unitsPerMeter,
          );
          if (cut == null) continue;
          changed.add((primitive, geometry));
          primitive.geometry = MeshGeometry.fromArrays(
            positions: cut.positions,
            normals: cut.normals,
            texCoords: cut.texCoords,
            texCoords1: cut.texCoords1,
            colors: cut.colors,
            tangents: cut.tangents,
            indices: cut.indices,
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

  @override
  void frame(MapFrame frame) {
    _frame++;
    _clock += frame.deltaSeconds;
    final root = _root;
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
    _visible.clear();
    _requests.clear();
    _select(root, viewport);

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
    for (final tile in _visible) {
      final (x, y, z) = _scenePosition(tile, viewport);
      if (tile.cutVersion != _cutVersion) _trim(tile);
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

    if (_requests.isNotEmpty) {
      _requests.sort((a, b) => a.distance.compareTo(b.distance));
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

  void _request(Tile3D tile, double distance) {
    if (tile.state == Tile3DState.loading) {
      _requests.add(_Request(tile, distance));
      return;
    }
    if (tile.state == Tile3DState.failed && _clock < tile.retryAt) return;
    _requests.add(_Request(tile, distance));
  }

  /// Chooses what to draw in the subtree of [tile]. Returns whether the
  /// subtree has everything it wants to show; a parent that replaces its
  /// children stays on screen until they do.
  bool _select(Tile3D tile, MapViewport viewport) {
    final (x, y, z) = _scenePosition(tile, viewport);
    final radius = tile.radius * tile.unitsPerMeter;
    if (!viewport.isSphereVisible(x, y, z, radius)) return true;
    tile.lastUsedFrame = _frame;

    final meters =
        math.max(viewport.distanceTo(x, y, z) - radius, 1e-3) /
        tile.unitsPerMeter;
    // The size on screen, in logical pixels, of this tile's error.
    final error =
        tile.geometricError *
        viewport.size.height /
        (2 * meters * math.tan(MapViewport.fieldOfView / 2));

    // A tile that asks for the camera to be near (`viewerRequestVolume`).
    final request = tile.requestVolume;
    if (request != null) {
      var dx = request.mercatorX - viewport.centerX;
      if (dx > 0.5) dx -= 1;
      if (dx < -0.5) dx += 1;
      final away = viewport.distanceTo(
        dx * WebMercator.worldSize,
        (request.height + layer.heightOffset) * request.unitsPerMeter,
        -(request.mercatorY - viewport.centerY) * WebMercator.worldSize,
      );
      if (away > request.radius * request.unitsPerMeter) return true;
    }

    // An implicit tile whose part of the tree is not known yet.
    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      if (tile.subtreeState != Tile3DState.failed || _clock >= tile.retryAt) {
        _requests.add(_Request(tile, meters, subtree: true));
      }
      return false;
    }

    if (tile.hasExternalTileset) {
      if (tile.state != Tile3DState.ready) {
        _request(tile, meters);
        return false;
      }
      var ready = true;
      for (final child in tile.children) {
        if (!_select(child, viewport)) ready = false;
      }
      return ready;
    }

    final hasContent = tile.hasContent;
    final selfReady = !hasContent || tile.state == Tile3DState.ready;
    void showSelf() {
      if (!hasContent) return;
      if (tile.state == Tile3DState.ready) {
        if (tile.node != null) _visible.add(tile);
      } else {
        _request(tile, meters);
      }
    }

    final refine =
        tile.children.isNotEmpty && error > layer.maximumScreenSpaceError;
    if (!refine) {
      showSelf();
      return selfReady;
    }
    if (tile.additive) {
      showSelf();
      for (final child in tile.children) {
        _select(child, viewport);
      }
      return selfReady;
    }

    // Replacement: the children stand in for this tile once all of them
    // are ready; until then this tile stays.
    final mark = _visible.length;
    var childrenReady = true;
    for (final child in tile.children) {
      if (!_select(child, viewport)) childrenReady = false;
    }
    if (childrenReady) return true;
    if (hasContent) {
      if (tile.state == Tile3DState.ready) {
        _visible.length = mark;
        if (tile.node != null) _visible.add(tile);
        return true;
      }
      _request(tile, meters);
    }
    return false;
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
          'flutter_gpu_map: could not load a 3D Tiles subtree: $error',
        );
      }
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
          holder.add(_place(model, tile, toLocal, content.rtcCenter));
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
              ),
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
      holder.visible = false;
      node.add(holder);
      tile
        ..node = holder
        ..state = Tile3DState.ready
        ..failures = 0
        ..lastUsedFrame = _frame;
      _loaded.add(tile);
    } catch (error) {
      tile
        ..state = Tile3DState.failed
        ..failures += 1
        ..retryAt = _clock + (1 << (tile.failures - 1).clamp(0, 5));
      if (tile.failures == 1) {
        debugPrint(
          'flutter_gpu_map: could not load 3D tile ${tile.contentUris.first}: '
          '$error',
        );
      }
    } finally {
      _activeLoads--;
      if (tile.state == Tile3DState.loading) tile.state = Tile3DState.unloaded;
      if (isAttached) host.requestFrame();
    }
  }

  /// Wraps an imported [model] in a node that takes it from glTF space to
  /// [tile]'s local scene frame.
  Node _place(
    Node model,
    Tile3D tile,
    Float64List toLocal,
    List<double>? rtcCenter, {
    Float64List? instance,
  }) {
    var matrix = Mat4d.multiply(toLocal, tile.transform);
    if (rtcCenter != null) {
      matrix = Mat4d.multiply(
        matrix,
        Mat4d.translation(rtcCenter[0], rtcCenter[1], rtcCenter[2]),
      );
    }
    if (instance != null) matrix = Mat4d.multiply(matrix, instance);
    if (!_gltfIsZUp) matrix = Mat4d.multiply(matrix, _yUpToZUp);
    matrix = Mat4d.multiply(matrix, _unmirror);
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
      for (var v = 0; v < 4; v++) {
        final p = (i * 4 + v) * 3;
        positions[p] = cloud.positions[i * 3];
        positions[p + 1] = cloud.positions[i * 3 + 1];
        positions[p + 2] = cloud.positions[i * 3 + 2];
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
    var matrix = Mat4d.multiply(toLocal, tile.transform);
    final rtc = cloud.rtcCenter;
    if (rtc != null) {
      matrix = Mat4d.multiply(
        matrix,
        Mat4d.translation(rtc[0], rtc[1], rtc[2]),
      );
    }
    return Node(
        name: 'points',
        localTransform: Matrix4.fromFloat32List(Float32List.fromList(matrix)),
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
        if (tile.lastUsedFrame < _frame - 1) tile,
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
    }
  }

  @override
  void dispose() {
    _reset();
    if (_ownsClient) _client.close();
    super.dispose();
  }
}
