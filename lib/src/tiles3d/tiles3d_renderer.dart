import 'dart:convert';
import 'dart:math' as math;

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
import 'ecef.dart';
import 'tile_content.dart';
import 'tileset.dart';

class _Request {
  _Request(this.tile, this.distance);

  final Tile3D tile;
  final double distance;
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
        !mapEquals(oldLayer.headers, layer.headers)) {
      _reset();
      _loadRoot();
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
    _root = null;
    _rootFailures = 0;
    _rootRetryAt = 0;
    _copyright = null;
  }

  Future<Uint8List> _get(Uri uri) async {
    final response = await _client.get(uri, headers: layer.headers);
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
      final uri = Uri.parse(layer.url);
      final json = await _getJson(uri);
      if (!isAttached || epoch != _epoch) return;
      final asset = json['asset'] as Map<String, Object?>?;
      final root = parseTileset(json, uri);
      if (root == null) throw FormatException('Tileset has no root: $uri');
      _gltfIsZUp = '${asset?['gltfUpAxis']}'.toUpperCase() == 'Z';
      _copyright = asset?['copyright'] as String?;
      _root = root;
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
    for (final tile in _visible) {
      final (x, y, z) = _scenePosition(tile, viewport);
      tile.node!
        ..visible = true
        ..position = Vector3(x, y, z);
    }

    if (_requests.isNotEmpty) {
      _requests.sort((a, b) => a.distance.compareTo(b.distance));
      for (final request in _requests) {
        if (_activeLoads >= _maxConcurrentLoads) break;
        if (request.tile.state == Tile3DState.loading) continue;
        _load(request.tile);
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

    final hasContent = tile.hasContent && !tile.isImplicit;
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
        for (final content in decodeTileContent(bytes)) {
          final model = await Node.fromGlbBytes(content.glb, onWarning: (_) {});
          holder.add(_place(model, tile, toLocal, content.rtcCenter));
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
    List<double>? rtcCenter,
  ) {
    var matrix = Mat4d.multiply(toLocal, tile.transform);
    if (rtcCenter != null) {
      matrix = Mat4d.multiply(
        matrix,
        Mat4d.translation(rtcCenter[0], rtcCenter[1], rtcCenter[2]),
      );
    }
    if (!_gltfIsZUp) matrix = Mat4d.multiply(matrix, _yUpToZUp);
    matrix = Mat4d.multiply(matrix, _unmirror);
    return Node(
      localTransform: Matrix4.fromFloat32List(Float32List.fromList(matrix)),
    )..add(model);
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
        ..state = Tile3DState.unloaded;
      _loaded.remove(tile);
    }
  }

  @override
  void dispose() {
    _reset();
    if (_ownsClient) _client.close();
    super.dispose();
  }
}
