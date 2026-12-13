import 'package:http/http.dart' as http;

import '../render/image_tile_layer.dart';
import '../tiles/raster_sources.dart';
import '../tiles/tile_source.dart';

/// A map drawn from image tiles: the classic OpenStreetMap map, a topographic
/// or cycling map, satellite imagery, or any other XYZ tile set.
///
/// ```dart
/// GpuMap(layers: const [RasterTileLayer(source: RasterSources.openTopoMap)])
/// ```
///
/// The images lie on the ground, so the map can be rotated and tilted like a
/// vector map. Layers draw in list order: put a transparent overlay after
/// the map it belongs on.
///
/// ```dart
/// GpuMap(
///   layers: [
///     const VectorTileLayer(),
///     RasterTileLayer(source: RasterSources.waymarkedTrails(TrailKind.hiking)),
///   ],
/// )
/// ```
///
/// Text in image tiles is part of the picture: it turns with the map and is
/// only sharp at whole zoom levels. Use a `VectorTileLayer` where that
/// matters.
class RasterTileLayer extends ImageTileLayer {
  /// Creates a raster tile layer.
  const RasterTileLayer({
    this.source = RasterSources.osm,
    this.opacity = 1,
    this.maxCachedTiles = 192,
    this.httpClient,
  }) : assert(opacity >= 0 && opacity <= 1);

  /// Where the tiles come from.
  final RasterTileSource source;

  /// How opaque the layer is, from 0 (invisible) to 1.
  @override
  final double opacity;

  /// How many decoded tiles to keep in memory. A 256 pixel tile takes about
  /// a third of a megabyte.
  @override
  final int maxCachedTiles;

  /// The HTTP client for tile requests, to add caching or authentication.
  /// The layer does not close a client it was given.
  @override
  final http.Client? httpClient;

  @override
  TileSource get tileSource => source;

  @override
  int get tileSize => source.tileSize;
}
