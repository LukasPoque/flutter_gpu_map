import 'dart:typed_data';

import '../geo/lat_lng.dart';
import '../mvt/vector_tile.dart' show GeometryType;
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../mvt/vector_tile_writer.dart';
import '../tiles/tile_source.dart';
import 'clustering.dart';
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
  ///
  /// Zoomed out, lines and areas are drawn without the points that nobody
  /// would miss: they stay within [tolerance] logical pixels of the shape
  /// that was given. With 0 every point is kept, which a `CircleStyle` that
  /// marks the points of a line needs.
  ///
  /// With [cluster], points that come close together on screen are shown
  /// as one cluster; see [MapClustering].
  MapData(
    this.features, {
    this.maxZoom = 16,
    this.tolerance = 0.25,
    this.attribution,
    MapClustering? cluster,
  }) : assert(maxZoom >= 0 && maxZoom <= 22),
       assert(tolerance >= 0),
       cluster = cluster == null ? null : fitClustering(cluster, maxZoom);

  /// Creates data from [GeoJSON](https://geojson.org), as text or already
  /// decoded; see [MapFeature.fromGeoJson].
  factory MapData.geoJson(
    Object geoJson, {
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromGeoJson(geoJson),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// Creates data from [KML](https://www.ogc.org/standards/kml/), as text
  /// or as the bytes of a `.kml` file; see [MapFeature.fromKml].
  factory MapData.kml(
    Object kml, {
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromKml(kml),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// Creates data from a KMZ file, a zip archive with KML; see
  /// [MapFeature.fromKmz].
  factory MapData.kmz(
    Uint8List kmz, {
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromKmz(kmz),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// Creates data from [GPX](https://www.topografix.com/gpx.asp), as text
  /// or as the bytes of a `.gpx` file; see [MapFeature.fromGpx].
  factory MapData.gpx(
    Object gpx, {
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromGpx(gpx),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// Creates data from a TopoJSON topology, as text or already decoded:
  /// its object named [object], or all of them; see
  /// [MapFeature.fromTopoJson].
  factory MapData.topoJson(
    Object topoJson, {
    String? object,
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromTopoJson(topoJson, object: object),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// Creates data from a [FlatGeobuf](https://flatgeobuf.org) file; see
  /// [MapFeature.fromFlatGeobuf].
  factory MapData.flatGeobuf(
    Uint8List bytes, {
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromFlatGeobuf(bytes),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// Creates data from a shapefile: its `.shp` file, and optionally the
  /// `.dbf`, `.prj` and `.cpg` files beside it; see
  /// [MapFeature.fromShapefile].
  factory MapData.shapefile({
    required Uint8List shp,
    Uint8List? dbf,
    String? prj,
    String? cpg,
    int maxZoom = 16,
    double tolerance = 0.25,
    String? attribution,
    MapClustering? cluster,
  }) => MapData(
    MapFeature.fromShapefile(shp: shp, dbf: dbf, prj: prj, cpg: cpg),
    maxZoom: maxZoom,
    tolerance: tolerance,
    attribution: attribution,
    cluster: cluster,
  );

  /// The features.
  final List<MapFeature> features;

  /// The deepest zoom tiles are cut for.
  final int maxZoom;

  /// How far, in logical pixels, a line or the edge of an area may be drawn
  /// from where it is, zoomed out further than [maxZoom]; 0 keeps every
  /// point.
  final double tolerance;

  /// The credit line the data needs on the map, if any.
  final String? attribution;

  /// How points are gathered into clusters, or null when they are not.
  final MapClustering? cluster;

  /// The data as a source of vector tiles, each with one layer without a
  /// name: for a [MapStyle] of your own, or a `HeatmapLayer` of your
  /// points.
  late final VectorTileSource source = VectorTileSource.memory(
    tile,
    maxZoom: maxZoom,
    attribution: attribution,
  );

  // The features laid out on the flat map, as far as that was done yet.
  final _layout = <ProjectedFeature>[];

  // Lays out the next features, until [turn] is over.
  bool _project(Stopwatch? turn) {
    for (var i = _layout.length; i < features.length; i++) {
      if (turn != null && i % 64 == 63 && _isOver(turn)) return false;
      _layout.add(ProjectedFeature.of(features[i], i));
    }
    return true;
  }

  List<ProjectedFeature> get _projected {
    _project(null);
    return _layout;
  }

  // Everything but the points, which are clustered.
  late final List<ProjectedFeature> _shapes = [
    for (final feature in _projected)
      if (feature.type != GeometryType.point) feature,
  ];

  // For each clustered point the feature it is of.
  late final Int32List _owner;

  late final ClusterIndex? _clusters = () {
    final options = cluster;
    if (options == null) return null;
    final xs = <double>[], ys = <double>[], owner = <int>[];
    for (var i = 0; i < _projected.length; i++) {
      final feature = _projected[i];
      if (feature.type != GeometryType.point) continue;
      for (final path in feature.paths) {
        for (var k = 0; k + 1 < path.length; k += 2) {
          xs.add(path[k]);
          ys.add(path[k + 1]);
          owner.add(i);
        }
      }
    }
    _owner = Int32List.fromList(owner);
    return ClusterIndex(
      Float64List.fromList(xs),
      Float64List.fromList(ys),
      options,
      properties: options.totals.isEmpty
          ? null
          : [for (final i in owner) _projected[i].properties],
    );
  }();

  // The clusters and lone points of each of their zooms.
  final _points = <int, List<ProjectedFeature>>{};

  // What the tiles of each zoom are cut from, as far as it is made.
  final _levels = <int, _Level>{};

  // All features as they are, for every zoom that simplifies none.
  late final ProjectedFeatures _whole = ProjectedFeatures(_projected);

  /// What the tiles of zoom [zoom] are cut from.
  ProjectedFeatures featuresAt(int zoom) => _prepare(zoom, null)!;

  // Makes what the tiles of [zoom] are cut from, until [turn] is over; null
  // when it needs more turns.
  ProjectedFeatures? _prepare(int zoom, Stopwatch? turn) {
    final level = _levels[zoom] ??= _Level(_featuresFor(zoom));
    final done = level.done;
    if (done != null) return done;
    final from = level.from, features = level.features;
    // The deepest tiles are magnified: they keep every point.
    final least = zoom < maxZoom ? tolerance / (512 * (1 << zoom)) : 0.0;
    for (var i = features.length; i < from.length; i++) {
      if (turn != null && i % 16 == 15 && _isOver(turn)) return null;
      final feature = from[i];
      final simple = least > 0 ? feature.simplified(least) : feature;
      if (!identical(simple, feature)) level.simplified = true;
      features.add(simple);
    }
    return level.done = level.simplified || _clusters != null
        ? ProjectedFeatures(features)
        : _whole;
  }

  List<ProjectedFeature> _featuresFor(int zoom) {
    final clusters = _clusters;
    if (clusters == null) return _projected;
    final level = zoom.clamp(0, clusters.options.maxZoom + 1);
    return [
      ..._shapes,
      ..._points[level] ??= [
        ...clusterFeatures(clusters, level, _projected, _owner),
      ],
    ];
  }

  /// The zoom at which the cluster with the property `cluster_id` of
  /// [clusterId] falls apart: zoom there when it is tapped.
  double clusterExpansionZoom(int clusterId) =>
      (_clusters?.expansionZoom(clusterId) ?? maxZoom).toDouble();

  /// The features the cluster [clusterId] stands for.
  List<MapFeature> clusterFeaturesOf(int clusterId) {
    final clusters = _clusters;
    if (clusters == null) return const [];
    return [
      for (final point in clusters.leaves(clusterId)) features[_owner[point]],
    ];
  }

  /// The vector tile [id] of the data, or null when nothing of it is there.
  Future<Uint8List?> tile(TileId id) {
    final tile = _last.then((_) => _cut(id));
    // The next one waits for this one, however it ends.
    _last = tile.then((_) {}, onError: (_) {});
    return tile;
  }

  // The tiles are cut one after the other, in turns of two milliseconds:
  // they are asked for in bursts, and frames have to get through between the
  // turns.
  Future<void> _last = Future.value();
  static const _turn = 2000;

  static bool _isOver(Stopwatch turn) => turn.elapsedMicroseconds >= _turn;

  static Future<void> _nextTurn(Stopwatch turn) async {
    await Future<void>.delayed(Duration.zero);
    turn.reset();
  }

  Future<Uint8List?> _cut(TileId id) async {
    final turn = Stopwatch()..start();
    await _nextTurn(turn);
    while (!_project(turn)) {
      await _nextTurn(turn);
    }
    ProjectedFeatures? features;
    while ((features = _prepare(id.z, turn)) == null) {
      await _nextTurn(turn);
    }
    final near = features!.near(id);
    final writer = VectorTileWriter();
    for (var i = 0; i < near.length; i++) {
      if (i % 16 == 15 && _isOver(turn)) await _nextTurn(turn);
      sliceFeature(near[i], id, writer.add);
    }
    if (_isOver(turn)) await _nextTurn(turn);
    return writer.finish();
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

/// What the tiles of one zoom are cut from, while it is made.
class _Level {
  _Level(this.from);

  /// The features as they are.
  final List<ProjectedFeature> from;

  /// Those done so far, as simple as the zoom allows, and whether any of
  /// them lost a point.
  final features = <ProjectedFeature>[];
  bool simplified = false;

  ProjectedFeatures? done;
}
