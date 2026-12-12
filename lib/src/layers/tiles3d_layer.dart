import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../geo/lat_lng.dart';
import '../tiles3d/tiles3d_renderer.dart';
import 'map_layer.dart';

/// What a [Tiles3DLayer] knows about its tileset once the root is read.
class Tileset3DInfo {
  /// Creates tileset information.
  const Tileset3DInfo({
    required this.center,
    required this.height,
    required this.radius,
    required this.version,
  });

  /// The center of the tileset's bounding volume.
  final LatLng center;

  /// The height of that center above the WGS 84 ellipsoid, in meters.
  final double height;

  /// The radius of the tileset's bounding sphere, in meters.
  final double radius;

  /// The 3D Tiles version the tileset declares (`"1.0"`, `"1.1"`).
  final String version;

  /// A zoom level at which a map [viewportExtent] logical pixels across
  /// shows the whole tileset.
  double zoomToFit(double viewportExtent) {
    // 512-pixel world at zoom 0, 40075 km around.
    const metersPerPixelAtZoom0 = 40075016.685578488 / 512;
    final cosLat = _cos(center.latitude);
    final metersPerPixel = radius * 2.4 / viewportExtent;
    final zoom = _log2(metersPerPixelAtZoom0 * cosLat / metersPerPixel);
    return zoom.clamp(0.0, 22.0);
  }
}

double _cos(double degrees) => math.cos(degrees * math.pi / 180);
double _log2(double x) => math.log(x) / math.ln2;

/// A map layer of [OGC 3D Tiles](https://www.ogc.org/standards/3dtiles/):
/// streamed 3D content such as photogrammetry meshes and city models.
///
/// ```dart
/// SceneMap(
///   layers: [
///     const VectorTileLayer(),
///     Tiles3DLayer(url: 'https://example.com/city/tileset.json'),
///   ],
/// )
/// ```
///
/// Tiles are placed on the map by their geographic position, so a tileset
/// lines up with the vector map beneath it. Use it on its own for a map made
/// only of 3D Tiles.
///
/// Supported: tilesets 1.0 and 1.1 with explicit tile trees, nested
/// tilesets, box, region and sphere bounding volumes, `ADD` and `REPLACE`
/// refinement, and `.b3dm`, `.glb`, `.gltf` and `.cmpt` content. Not yet
/// supported: implicit tiling, instanced models (`.i3dm`) and point clouds
/// (`.pnts`).
class Tiles3DLayer extends MapLayer {
  /// Creates a 3D Tiles layer for the tileset at [url].
  const Tiles3DLayer({
    required this.url,
    this.headers = const {},
    this.maximumScreenSpaceError = 16,
    this.heightOffset = 0,
    this.maxLoadedTiles = 96,
    this.moveCameraOnLoad = false,
    this.attribution,
    this.onLoaded,
    this.httpClient,
  });

  /// The URL of the `tileset.json`.
  final String url;

  /// Extra HTTP headers for every request (an API key, for example).
  final Map<String, String> headers;

  /// How coarse a tile may look before its children are loaded, in logical
  /// pixels. Lower values show more detail and download more.
  final double maximumScreenSpaceError;

  /// Meters to raise (or, if negative, lower) the whole tileset. Tile
  /// heights are relative to the WGS 84 ellipsoid, which can sit tens of
  /// meters from sea level; use this to put a tileset on the ground of a
  /// vector map.
  final double heightOffset;

  /// How many tiles to keep loaded.
  final int maxLoadedTiles;

  /// Whether the camera jumps to the tileset once it is known where it is.
  final bool moveCameraOnLoad;

  /// The credit line to show for this data.
  final String? attribution;

  /// Called when the tileset's root has been read.
  final void Function(Tileset3DInfo info)? onLoaded;

  /// The HTTP client for requests. The layer does not close a client it was
  /// given.
  final http.Client? httpClient;

  @override
  MapLayerRenderer createRenderer() => Tiles3DRenderer(this);
}
