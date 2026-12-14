import 'dart:typed_data';

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../mvt/vector_tile_writer.dart';
import '../tiles/tile_source.dart';
import 'data_tiles.dart';
import 'map_feature.dart';

/// Data of your own for the map: a set of [MapFeature]s that the map cuts
/// into tiles in memory and draws like the tiles of a vector map, so lines
/// keep their width in pixels, everything lies on the terrain and bends
/// with the globe.
///
/// ```dart
/// final data = MapData.geoJson(text);          // or MapData([...features])
///
/// GpuMap(
///   layers: [
///     const VectorTileLayer(),
///     DataLayer(
///       data: data,
///       styles: const [
///         LineStyle(id: 'route', color: ZoomColor(Color(0xFF1565C0)), width: ZoomDouble(5)),
///       ],
///     ),
///   ],
/// )
/// ```
///
/// Keep the object: the same data is cut into tiles once. For other data
/// make a new one.
class MapData {
  /// Creates data from [features]. The list must not change afterwards.
  ///
  /// [maxZoom] is the deepest zoom tiles are cut for; closer in, those
  /// tiles are magnified, which keeps the positions exact to a hand's
  /// width at the default of 16.
  MapData(this.features, {this.maxZoom = 16, this.attribution})
    : assert(maxZoom >= 0 && maxZoom <= 22);

  /// Creates data from [GeoJSON](https://geojson.org), as text or already
  /// decoded; see [MapFeature.fromGeoJson].
  factory MapData.geoJson(
    Object geoJson, {
    int maxZoom = 16,
    String? attribution,
  }) => MapData(
    MapFeature.fromGeoJson(geoJson),
    maxZoom: maxZoom,
    attribution: attribution,
  );

  /// The features.
  final List<MapFeature> features;

  /// The deepest zoom tiles are cut for.
  final int maxZoom;

  /// The credit line the data needs on the map, if any.
  final String? attribution;

  /// The data as a source of vector tiles, each with one layer without a
  /// name: for a [MapStyle] of your own, or a `HeatmapLayer` of your
  /// points.
  late final VectorTileSource source = VectorTileSource.memory(
    tile,
    maxZoom: maxZoom,
    attribution: attribution,
  );

  late final List<ProjectedFeature> _projected = [
    for (var i = 0; i < features.length; i++)
      ProjectedFeature.of(features[i], i),
  ];

  /// What the tiles of zoom [zoom] are cut from.
  Iterable<ProjectedFeature> featuresAt(int zoom) => _projected;

  /// The vector tile [id] of the data, or null when nothing of it is there.
  Future<Uint8List?> tile(TileId id) async {
    // Tiles are asked for in bursts: let frames through between them.
    await Future<void>.delayed(Duration.zero);
    return encodeVectorTile(sliceFeatures(featuresAt(id.z), id));
  }

  /// The feature a feature of a tile of this data was cut from, by its
  /// properties there.
  MapFeature? featureOf(Map<String, Object?> tileProperties) {
    final index = tileProperties[ProjectedFeature.indexProperty];
    return index is int && index >= 0 && index < features.length
        ? features[index]
        : null;
  }

  /// The area all features lie in, or null without features: for
  /// `MapController.fitBounds`.
  late final LatLngBounds? bounds = () {
    var x0 = double.infinity, y0 = double.infinity;
    var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
    for (final feature in _projected) {
      if (feature.minX > feature.maxX) continue;
      if (feature.minX < x0) x0 = feature.minX;
      if (feature.maxX > x1) x1 = feature.maxX;
      if (feature.minY < y0) y0 = feature.minY;
      if (feature.maxY > y1) y1 = feature.maxY;
    }
    if (x0 > x1) return null;
    final southwest = WebMercator.unproject(x0, y1);
    final northeast = WebMercator.unproject(x1, y0);
    return LatLngBounds(southwest: southwest, northeast: northeast);
  }();
}
