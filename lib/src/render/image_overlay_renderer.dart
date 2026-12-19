import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart';

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/image_quad.dart';
import '../layers/image_overlay_layer.dart';
import '../layers/map_event.dart';
import '../layers/map_layer.dart';
import '../terrain/terrain_grid.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_fetcher.dart';
import 'fmat_template.dart';
import 'globe_parameters.dart';
import 'raster_tile_renderer.dart';

/// [uri] without its query, which may hold a key: for messages.
Uri _shown(Uri uri) => uri.hasQuery ? uri.replace(query: '') : uri;

/// Downloads the picture of an image overlay from [url] with [client]:
/// the bytes of the file. Throws an [http.ClientException] for any answer
/// but a file, without the query of [url] (which may hold a key).
Future<Uint8List> downloadOverlayImage(
  http.Client client,
  String url,
  Map<String, String> headers,
) async {
  final uri = Uri.parse(url);
  final response = await client.get(
    uri,
    headers: TileFetcher.withUserAgent(headers),
  );
  if (response.statusCode != 200) {
    throw http.ClientException('HTTP ${response.statusCode}', _shown(uri));
  }
  if (response.bodyBytes.isEmpty) {
    throw http.ClientException('empty answer', _shown(uri));
  }
  return response.bodyBytes;
}

/// What to print for [error]: never an address with a key in it.
String _describe(Object error) => switch (error) {
  http.ClientException(:final message, uri: final uri?) =>
    '$message (${_shown(uri)})',
  http.ClientException(:final message) => message,
  _ => '$error',
};

/// The first picture of [provider], as Flutter's image cache has it.
Future<ImageInfo> _resolve(
  ImageProvider provider,
  ImageConfiguration configuration,
) {
  final done = Completer<ImageInfo>();
  final stream = provider.resolve(configuration);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      if (done.isCompleted) {
        info.dispose();
      } else {
        done.complete(info);
      }
    },
    onError: (error, stack) {
      stream.removeListener(listener);
      if (!done.isCompleted) done.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  return done.future;
}

/// One tile the picture lies on, with its own material instance.
class _Slot {
  _Slot(FmatTemplate template) : material = template.create() {
    material.parameters.setFloat('clip_image', 1);
  }

  final Node node = Node(name: 'image overlay tile');
  final PreprocessedMaterial material;

  /// The terrain surface the node's mesh follows; null for the flat quad.
  TerrainGrid? grid;
  bool hasMesh = false;
  Texture2D? texture;
}

/// Draws an [ImageOverlayLayer]: loads its picture once and draws it on
/// every tile of the view that it lies on, with the material of image
/// tiles, which finds the point of the picture for each pixel through the
/// tile's perspective map ([ImageQuad.tileRows]).
class ImageOverlayRenderer extends MapLayerRenderer<ImageOverlayLayer> {
  /// Creates the renderer of [layer].
  ImageOverlayRenderer(super.layer) {
    node.name = 'image overlay';
  }

  static const int _maxTiles = 192;
  static const double _fadeSeconds = 0.25;
  static const _sampling = TextureSampling(
    addressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  FmatTemplate? _template;
  MeshGeometry? _quadMesh;
  ImageQuad? _quad;
  Texture2D? _texture;
  http.Client? _ownClient;

  /// Bumped when the picture changes; a load of an older one is dropped.
  int _generation = 0;

  /// The [_generation] of [_texture]; -1 before the first picture.
  int _loadedGeneration = -1;
  bool _loading = false;
  int _failures = 0;
  double _retryAt = 0;
  double _clock = 0;
  double _pixelRatio = 1;

  /// 0..1: how far the picture has faded in.
  double _fade = 0;

  final _slots = <(int, TileId), _Slot>{};
  final _freeSlots = <_Slot>[];

  @override
  String? get attribution => attributionText(layer.attribution);

  /// The number of tiles drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles => _slots.length;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    _placeCorners();
    _loadMaterial();
  }

  @override
  void didUpdateLayer(ImageOverlayLayer oldLayer) {
    final samePicture =
        oldLayer.image == layer.image &&
        oldLayer.url == layer.url &&
        mapEquals(oldLayer.headers, layer.headers) &&
        oldLayer.maxSize == layer.maxSize &&
        (layer.url == null || identical(oldLayer.httpClient, layer.httpClient));
    if (!samePicture) {
      // The old picture stays until the new one is there.
      _generation++;
      _loading = false;
      _failures = 0;
      _retryAt = 0;
    }
    if (oldLayer.corners != layer.corners) _placeCorners();
    if (oldLayer.attribution != layer.attribution) host.layerMetadataChanged();
    host.requestFrame();
  }

  void _placeCorners() {
    _quad = ImageQuad.fromCorners(layer.corners);
    if (_quad == null) {
      debugPrint(
        'flutter_gpu_map: the corners of an image overlay do not make a '
        'convex shape, so it is not drawn: ${layer.corners}',
      );
    }
  }

  Future<void> _loadMaterial() async {
    try {
      final template = await FmatTemplate.load('raster');
      if (!isAttached) return;
      _template = template;
      host.requestFrame();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the image overlay material'),
        ),
      );
    }
  }

  http.Client get _client =>
      layer.httpClient ?? host.httpClient ?? (_ownClient ??= http.Client());

  Future<void> _load() async {
    _loading = true;
    final generation = _generation;
    final source = layer;
    bool current() => isAttached && generation == _generation;
    try {
      final Texture2D texture;
      if (source.url case final url?) {
        final bytes = await downloadOverlayImage(_client, url, source.headers);
        if (!current()) return;
        texture = await Texture2D.fromEncodedBytes(
          bytes,
          sampling: _sampling,
          maxSize: source.maxSize,
        );
      } else {
        final info = await _resolve(
          ResizeImage(
            source.image!,
            width: source.maxSize,
            height: source.maxSize,
            policy: ResizeImagePolicy.fit,
          ),
          ImageConfiguration(devicePixelRatio: _pixelRatio),
        );
        try {
          if (!current()) return;
          texture = await Texture2D.fromImage(info.image, sampling: _sampling);
        } finally {
          info.dispose();
        }
      }
      if (!current()) return;
      // Only the first picture fades in; a later one replaces it at once.
      if (_texture == null) _fade = 0;
      _texture = texture;
      _loadedGeneration = generation;
      _failures = 0;
      _loading = false;
      host.report(MapLayerReady(layer));
      host.requestFrame();
    } catch (error) {
      if (!current()) return;
      _failures++;
      _retryAt = _clock + (1 << (_failures - 1).clamp(0, 5));
      _loading = false;
      if (_failures == 1) {
        debugPrint(
          'flutter_gpu_map: could not load the picture of an image overlay: '
          '${_describe(error)}',
        );
        host.report(MapLoadError.of(error, layer: layer));
      }
      host.requestFrame();
    }
  }

  /// Waiting for the picture (unless it failed) or fading it in: the map's
  /// MapRendered waits, so that a snapshot shows the picture.
  @override
  bool get isLoading =>
      _quad != null &&
      layer.opacity > 0 &&
      ((_loadedGeneration != _generation && _failures == 0) ||
          (_texture != null && _fade < 1));

  @override
  void frame(MapFrame frame) {
    _clock += frame.deltaSeconds;
    _pixelRatio = frame.pixelRatio;
    // A picture whose corners cannot be drawn is not loaded either.
    if (!_loading && _loadedGeneration != _generation && _quad != null) {
      if (_clock >= _retryAt) {
        _load();
      } else {
        // Waiting to try again.
        host.requestFrame();
      }
    }

    final template = _template, texture = _texture, quad = _quad;
    if (template == null ||
        texture == null ||
        quad == null ||
        layer.opacity <= 0) {
      _releaseAll();
      return;
    }
    if (_fade < 1) {
      _fade = math.min(1, _fade + frame.deltaSeconds / _fadeSeconds);
      host.requestFrame();
    }

    final viewport = frame.viewport;
    final terrain = switch (host.terrain) {
      final TerrainProvider provider => provider,
      _ => null,
    };
    // On terrain, the very tiles the terrain draws (the same cover), so that
    // the picture lies on the triangles of the ground.
    final cover = terrain == null
        ? viewport.coverTiles(minZoom: 0, maxZoom: 24, maxTiles: _maxTiles)
        : viewport.coverTiles(
            minZoom: 0,
            maxZoom: TerrainProvider.maxCoverZoom,
          );
    final draws = <(int, TileId), Float64List>{};
    for (final covered in cover) {
      final rows = quad.tileRows(covered.id, covered.wrap);
      if (rows != null) draws[(covered.wrap, covered.id)] = rows;
    }
    _slots.removeWhere((key, slot) {
      if (draws.containsKey(key)) return false;
      _release(slot);
      return true;
    });

    final fadeRange = Vector2(viewport.fadeDistance, viewport.horizonDistance);
    // On terrain the picture lies on the bare ground, which fills the depth
    // buffer: stay just in front of it.
    final depthBias = terrain == null ? 0.0 : viewport.unitsPerPixel * 1.5;
    draws.forEach((key, rows) {
      final (wrap, tile) = key;
      final slot = _slots[key] ??= _acquire(template);
      if (!identical(slot.texture, texture)) {
        slot.texture = texture;
        slot.material.parameters.setTexture(
          'image',
          texture.gpuTexture,
          sampler: texture.sampledSampler,
        );
      }
      final grid = terrain?.gridFor(tile);
      if (!slot.hasMesh || !identical(slot.grid, grid)) {
        slot
          ..grid = grid
          ..hasMesh = true
          ..node.mesh = Mesh(
            grid == null
                ? _quadMesh ??= groundQuadMesh()
                : terrain!.meshFor(grid),
            slot.material,
          );
      }
      slot.material
        ..depthLayer = terrain == null ? 0 : 1
        ..depthBias = depthBias;
      final n = 1 << tile.z;
      final size = WebMercator.tileSizeUnits(tile.z);
      slot.node
        ..renderOrder = groundRenderOrder
        ..position = Vector3(
          ((tile.x + 0.5) / n + wrap - viewport.centerX) *
              WebMercator.worldSize,
          0,
          -((tile.y + 0.5) / n - viewport.centerY) * WebMercator.worldSize,
        )
        ..scale = Vector3(size, 1, size);
      setGlobe(slot.material, viewport.globe);
      slot.node.frustumCulled = viewport.globe.isFlat;
      slot.material.parameters
        ..setVec3('image_u', Vector3(rows[0], rows[1], rows[2]))
        ..setVec3('image_v', Vector3(rows[3], rows[4], rows[5]))
        ..setVec3('image_w', Vector3(rows[6], rows[7], rows[8]))
        ..setFloat('opacity', layer.opacity * _fade)
        ..setVec2('fade_range', fadeRange);
    });
  }

  _Slot _acquire(FmatTemplate template) {
    if (_freeSlots.isNotEmpty) {
      return _freeSlots.removeLast()..node.visible = true;
    }
    final slot = _Slot(template);
    node.add(slot.node);
    return slot;
  }

  void _release(_Slot slot) {
    slot.node.visible = false;
    _freeSlots.add(slot);
  }

  void _releaseAll() {
    _slots.values.forEach(_release);
    _slots.clear();
  }

  @override
  void dispose() {
    _releaseAll();
    _generation++;
    _ownClient?.close();
    _ownClient = null;
    super.dispose();
  }
}
