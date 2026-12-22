import 'dart:math' as math;

import 'package:flutter/services.dart' show MouseCursor, SystemMouseCursors;
import 'package:http/http.dart' as http;

import '../camera/map_controller.dart';
import '../geo/lat_lng.dart';
import '../tiles3d/tiles3d_renderer.dart';
import 'map_hit.dart';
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
/// `.gltf` content, including Draco, meshopt and KTX2 compressed glTF, and
/// Gaussian splats (`KHR_gaussian_splatting`), also compressed as SPZ.
///
/// Several tilesets can share a map, and a later one replaces the earlier
/// ones where it stands: over the ground that its models cover, the models
/// of the layers before it in `GpuMap.layers` are pressed down under them.
/// So a survey of one building stands in a model of the whole city, without
/// the city's older version of that building showing through, and without a
/// hole around it:
///
/// ```dart
/// GpuMap(
///   layers: [
///     const Tiles3DLayer.google(apiKey: '...'),
///     const Tiles3DLayer.ion(assetId: 123456, accessToken: '...'),
///   ],
/// )
/// ```
///
/// Set [replaceBelow] to false for a tileset that adds to what is under it
/// (trees, lamps, a point cloud to compare).
class Tiles3DLayer extends MapLayer {
  /// Creates a 3D Tiles layer for the tileset at [url].
  const Tiles3DLayer({
    required this.url,
    this.headers = const {},
    this.maximumScreenSpaceError = 16,
    this.heightOffset = 0,
    this.maxLoadedTiles = 96,
    this.moveCameraOnLoad = false,
    this.isGround = false,
    this.replaceBelow = true,
    this.cutBelow = false,
    this.footprint,
    this.footprintInset = 0,
    this.pointSize = 3,
    this.origin,
    this.originHeight = 0,
    this.heading = 0,
    this.scale = 1,
    this.attribution,
    this.onLoaded,
    this.onTap,
    this.onHover,
    this.cursor,
    this.features,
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
    this.isGround = false,
    this.replaceBelow = true,
    this.cutBelow = false,
    this.footprint,
    this.footprintInset = 0,
    this.pointSize = 3,
    this.origin,
    this.originHeight = 0,
    this.heading = 0,
    this.scale = 1,
    this.attribution,
    this.onLoaded,
    this.onTap,
    this.onHover,
    this.cursor,
    this.features,
    this.httpClient,
  }) : url = '',
       ionAssetId = assetId,
       ionAccessToken = accessToken;

  /// Creates a layer of Google's
  /// [Photorealistic 3D Tiles](https://developers.google.com/maps/documentation/tile/3d-tiles):
  /// a textured 3D model of the whole Earth, detailed down to single
  /// buildings in many cities. [apiKey] is a Google Maps Platform key with
  /// the Map Tiles API enabled.
  ///
  /// The layer is the ground of the map ([isGround]): put it first, on its
  /// own or under other 3D Tiles layers. Google's terms ask for its credit
  /// line, which the map shows, to stay visible.
  const Tiles3DLayer.google({
    required String apiKey,
    this.headers = const {},
    this.maximumScreenSpaceError = 16,
    this.heightOffset = 0,
    this.maxLoadedTiles = 400,
    this.moveCameraOnLoad = false,
    this.isGround = true,
    this.replaceBelow = true,
    this.cutBelow = false,
    this.footprint,
    this.footprintInset = 0,
    this.pointSize = 3,
    this.attribution,
    this.onLoaded,
    this.onTap,
    this.onHover,
    this.cursor,
    this.features,
    this.httpClient,
  }) : url = 'https://tile.googleapis.com/v1/3dtiles/root.json?key=$apiKey',
       ionAssetId = null,
       ionAccessToken = null,
       ionServer = '',
       origin = null,
       originHeight = 0,
       heading = 0,
       scale = 1;

  /// The URL of the `tileset.json`. Empty for a Cesium ion asset.
  final String url;

  /// The Cesium ion asset to show, or null for a tileset at [url].
  final int? ionAssetId;

  /// The Cesium ion access token for [ionAssetId].
  final String? ionAccessToken;

  /// The Cesium ion server.
  final String ionServer;

  /// Whether this tileset is the ground of the map, like terrain: the camera
  /// stands on it and turns around the point of it in the middle of the
  /// view, wherever that is, on a plain or on a mountain. For a model of
  /// the whole landscape; false for single objects standing on a map.
  final bool isGround;

  /// Whether this tileset replaces what the 3D Tiles layers before it in
  /// `GpuMap.layers` show where it stands: inside its [footprint], whatever
  /// of them would stick out of this tileset's models is lowered to just
  /// under them. What lies lower already stays, and shows through holes.
  final bool replaceBelow;

  /// With [replaceBelow]: cuts a hole into the layers below, instead of
  /// lowering them to just under this tileset. Nothing of them is left inside
  /// the outline then, whatever its height, and the background of the map
  /// shows through holes and thin places of this tileset. For a pit, say,
  /// whose survey has gaps: where nothing was surveyed, the ground from
  /// before the digging would lie over it.
  final bool cutBelow;

  /// The outline of the area [replaceBelow] works in. Null (the default)
  /// takes the ground that the models of the tileset cover, read from its
  /// coarsest tiles once they are loaded; point clouds and instanced models
  /// (trees) do not count, they stand on the ground. Of Gaussian splats the
  /// dense ones count, and what stands on their ground (a statue, a car) does
  /// not hold up the ground of the layers below it.
  final List<LatLng>? footprint;

  /// With the outline taken from the models: how many meters to draw it in,
  /// so that the layers below still reach under the rim of this one, where
  /// surveys fray. Negative values let it out. 0 draws it in by one cell of
  /// the grid the outline is made on, a 256th of the tileset's width.
  final double footprintInset;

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

  /// Called when the user taps a model of this layer, with the place on the
  /// model that was hit, the feature of the model there (a building of a
  /// city model, an element of a BIM model) and its properties. The nearest
  /// model under the finger gets the tap, whichever layer it is in.
  ///
  /// `GpuMap.onTap` is called as well, as for every tap.
  final void Function(Tiles3DHit hit)? onTap;

  /// Called while the mouse moves over a model of this layer (on the web
  /// and on desktops), with what it is over, and once with null when it
  /// leaves.
  final void Function(Tiles3DHit? hit)? onHover;

  /// The mouse cursor over the models of this layer. Left out, it is a hand
  /// ([SystemMouseCursors.click]) for a layer that takes taps.
  final MouseCursor? cursor;

  /// Whether to keep what tells the features of the models apart and their
  /// properties, so that a hit ([onTap], `MapController.hitTest`) can name
  /// the feature. Costs memory and, for compressed models, time while a
  /// tile loads. Left out, it is on for a layer with [onTap] or [onHover].
  final bool? features;

  /// Whether the features of the models are kept; see [features].
  bool get keepsFeatures => features ?? (onTap != null || onHover != null);

  @override
  bool get handlesTaps => onTap != null;

  @override
  void handleTap(MapHit hit, MapController controller) {
    if (hit is Tiles3DHit) onTap?.call(hit);
  }

  @override
  bool get handlesHover => onHover != null || cursor != null || handlesTaps;

  @override
  void handleHover(MapHit? hit, MapController controller) {
    if (hit == null || hit is Tiles3DHit) onHover?.call(hit as Tiles3DHit?);
  }

  @override
  MouseCursor get hoverCursor =>
      cursor ?? (handlesTaps ? SystemMouseCursors.click : MouseCursor.defer);

  /// The HTTP client for requests. The layer does not close a client it was
  /// given.
  final http.Client? httpClient;

  @override
  MapLayerRenderer createRenderer() => Tiles3DRenderer(this);
}

/// A hit on a model of a [Tiles3DLayer].
class Tiles3DHit extends MapHit {
  /// Creates a hit.
  const Tiles3DHit({
    required Tiles3DLayer super.layer,
    required super.position,
    required super.altitude,
    required super.distance,
    required this.content,
    this.featureId,
    this.featureClass,
    this.properties = const {},
  });

  @override
  Tiles3DLayer get layer => super.layer as Tiles3DLayer;

  /// The address of the tile content that was hit, without its query
  /// (which may hold keys).
  final Uri content;

  /// The number of the feature that was hit among the features of its
  /// tile: the batch id of a batched model, the feature id of a glTF with
  /// `EXT_mesh_features`. Null when the model tells no features apart, or
  /// the layer does not keep them ([Tiles3DLayer.features]).
  final int? featureId;

  /// The class of the feature in the tileset's schema, when it has one.
  final String? featureClass;

  /// The properties of the feature by name, from the batch table of a
  /// batched model or the `EXT_structural_metadata` of a glTF: numbers,
  /// strings, booleans, or lists of them. Empty when there are none.
  final Map<String, Object?> properties;

  @override
  String toString() =>
      'Tiles3DHit(${position.latitude.toStringAsFixed(6)}, '
      '${position.longitude.toStringAsFixed(6)}, '
      '${altitude.toStringAsFixed(1)} m, feature $featureId, $properties)';
}
