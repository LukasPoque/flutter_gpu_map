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
/// GpuMap(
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
/// Supported: tilesets 1.0 and 1.1 with explicit and implicit tile trees
/// (quadtrees and octrees), nested tilesets, box, region and sphere bounding
/// volumes, viewer request volumes, `ADD` and `REPLACE` refinement, several
/// contents per tile, and `.b3dm`, `.i3dm`, `.pnts`, `.cmpt`, `.glb` and
/// `.gltf` content, including Draco, meshopt and KTX2 compressed glTF.
///
/// Several tilesets can share a map. Give the detailed one [replaceBelow]
/// and put it after the coarse one, and the coarse one is cut away where the
/// detailed one stands:
///
/// ```dart
/// GpuMap(
///   layers: [
///     const Tiles3DLayer(url: 'https://example.com/city/tileset.json'),
///     const Tiles3DLayer.ion(
///       assetId: 123456,
///       accessToken: '...',
///       replaceBelow: true,
///     ),
///   ],
/// )
/// ```
class Tiles3DLayer extends MapLayer {
  /// Creates a 3D Tiles layer for the tileset at [url].
  const Tiles3DLayer({
    required this.url,
    this.headers = const {},
    this.maximumScreenSpaceError = 16,
    this.heightOffset = 0,
    this.maxLoadedTiles = 96,
    this.moveCameraOnLoad = false,
    this.replaceBelow = false,
    this.footprint,
    this.pointSize = 3,
    this.origin,
    this.originHeight = 0,
    this.heading = 0,
    this.scale = 1,
    this.attribution,
    this.onLoaded,
    this.httpClient,
  }) : ionAssetId = null,
       ionAccessToken = null,
       ionServer = '';

  /// Creates a 3D Tiles layer for an asset of [Cesium ion](https://ion.cesium.com):
  /// a tileset you uploaded, or one from its asset depot. [accessToken] is
  /// a token of your ion account that may read the asset.
  const Tiles3DLayer.ion({
    required int assetId,
    required String accessToken,
    this.ionServer = 'https://api.cesium.com',
    this.headers = const {},
    this.maximumScreenSpaceError = 16,
    this.heightOffset = 0,
    this.maxLoadedTiles = 96,
    this.moveCameraOnLoad = false,
    this.replaceBelow = false,
    this.footprint,
    this.pointSize = 3,
    this.origin,
    this.originHeight = 0,
    this.heading = 0,
    this.scale = 1,
    this.attribution,
    this.onLoaded,
    this.httpClient,
  }) : url = '',
       ionAssetId = assetId,
       ionAccessToken = accessToken;

  /// The URL of the `tileset.json`. Empty for a Cesium ion asset.
  final String url;

  /// The Cesium ion asset to show, or null for a tileset at [url].
  final int? ionAssetId;

  /// The Cesium ion access token for [ionAssetId].
  final String? ionAccessToken;

  /// The Cesium ion server.
  final String ionServer;

  /// Whether this tileset replaces what the 3D Tiles layers before it in
  /// `GpuMap.layers` show where it stands: their triangles inside this
  /// tileset's [footprint] are not drawn.
  final bool replaceBelow;

  /// The outline of the area [replaceBelow] clears. Null uses the ground
  /// under the tileset's bounding volume, which is often larger than the
  /// model; give the true outline for a clean edge.
  final List<LatLng>? footprint;

  /// The size of the points of point clouds, in logical pixels.
  final double pointSize;

  /// Where to put a tileset that has no place on the globe (a model in its
  /// own coordinates, x east, y north and z up in meters): its origin goes
  /// here. Null (the default) for a tileset that says where it is.
  final LatLng? origin;

  /// The height of [origin] above the ellipsoid, in meters.
  final double originHeight;

  /// With [origin]: turns the tileset clockwise by this many degrees.
  final double heading;

  /// With [origin]: enlarges the tileset.
  final double scale;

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
