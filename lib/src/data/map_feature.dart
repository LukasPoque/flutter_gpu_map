import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../mvt/vector_tile.dart' show GeometryType;
import 'formats/flatgeobuf.dart';
import 'formats/gpx.dart';
import 'formats/kml.dart';
import 'formats/shapefile.dart';
import 'formats/topojson.dart';

/// One thing of your own to draw on the map: points, lines or polygons,
/// with properties that style layers can filter by and labels can show.
///
/// ```dart
/// MapFeature.point(const LatLng(52.5163, 13.3777), properties: {'name': 'Gate'})
/// MapFeature.line(route)
/// MapFeature.polygon(outline, holes: [courtyard])
/// MapFeature.fromGeoJson(geoJsonText)   // a list of features
/// ```
@immutable
class MapFeature {
  /// Creates a feature from its parts; the named constructors are easier.
  ///
  /// [paths] holds one list with every point, one list per line, or one
  /// list per ring of a polygon. [holes] names the rings (as indexes into
  /// [paths]) that are holes of the outline before them.
  const MapFeature({
    required this.type,
    required this.paths,
    this.holes = const [],
    this.properties = const {},
    this.id,
    this.pointColors,
    this.geodesic = false,
  }) : _points = null;

  /// A point.
  MapFeature.point(
    LatLng position, {
    Map<String, Object?> properties = const {},
    Object? id,
  }) : this.points([position], properties: properties, id: id);

  /// Several points that share their properties.
  const MapFeature.points(
    List<LatLng> positions, {
    this.properties = const {},
    this.id,
  }) : type = GeometryType.point,
       paths = const [],
       _points = positions,
       holes = const [],
       pointColors = null,
       geodesic = false;

  /// A line through [points]. [pointColors], one per point, color the
  /// line for a `LineStyle` with `pointColors`. With [geodesic] the line
  /// follows great circles.
  MapFeature.line(
    List<LatLng> points, {
    Map<String, Object?> properties = const {},
    Object? id,
    List<Color>? pointColors,
    bool geodesic = false,
  }) : this.lines(
         [points],
         properties: properties,
         id: id,
         pointColors: pointColors == null ? null : [pointColors],
         geodesic: geodesic,
       );

  /// Several lines that share their properties; [pointColors] has a list
  /// of colors for each line.
  const MapFeature.lines(
    List<List<LatLng>> lines, {
    this.properties = const {},
    this.id,
    this.pointColors,
    this.geodesic = false,
  }) : type = GeometryType.lineString,
       paths = lines,
       _points = null,
       holes = const [];

  /// A polygon: its [outline] and the [holes] in it. Neither needs its
  /// first point repeated at the end, and the direction of the rings does
  /// not matter.
  factory MapFeature.polygon(
    List<LatLng> outline, {
    List<List<LatLng>> holes = const [],
    Map<String, Object?> properties = const {},
    Object? id,
  }) => MapFeature.polygons(
    [
      [outline, ...holes],
    ],
    properties: properties,
    id: id,
  );

  /// Several polygons that share their properties, each a list of its
  /// outline followed by its holes.
  factory MapFeature.polygons(
    List<List<List<LatLng>>> polygons, {
    Map<String, Object?> properties = const {},
    Object? id,
  }) {
    final rings = <List<LatLng>>[];
    final holes = <int>[];
    for (final polygon in polygons) {
      for (var i = 0; i < polygon.length; i++) {
        if (i > 0) holes.add(rings.length);
        rings.add(polygon[i]);
      }
    }
    return MapFeature(
      type: GeometryType.polygon,
      paths: rings,
      holes: holes,
      properties: properties,
      id: id,
    );
  }

  /// Whether the feature is points, lines or polygons.
  final GeometryType type;

  final List<LatLng>? _points;

  /// The geometry: one list with every point, one list per line, or one
  /// list per ring of a polygon.
  final List<List<LatLng>> paths;

  /// The rings of a polygon (indexes into [paths]) that are holes of the
  /// outline before them.
  final List<int> holes;

  /// What is known about the feature: for filters of style layers
  /// (`Filter.eq('kind', 'park')`), for labels
  /// (`SymbolStyle(textProperties: ['name'])`) and for you, when the
  /// feature is tapped. Texts, numbers and booleans can be filtered by.
  /// Other values, such as lists and dates, stay with the feature for the
  /// app (`MapFeatureHit.feature`); the tiles of the map leave them out.
  final Map<String, Object?> properties;

  /// A name or number of your own for the feature.
  final Object? id;

  /// For lines: a color for every point of every line, for a `LineStyle`
  /// with `pointColors`: the speed or the height along a recorded track.
  /// A line whose list does not have one color per point has none.
  final List<List<Color>>? pointColors;

  /// For lines: whether the line follows the shortest way on the globe
  /// from each point to the next (a great circle), as a flight does,
  /// instead of a straight line on the flat map. Such a line also crosses
  /// the antimeridian the short way.
  final bool geodesic;

  /// The geometry as [paths], also for a feature of points.
  List<List<LatLng>> get geometry => _points == null ? paths : [_points];

  /// Reads [KML](https://www.ogc.org/standards/kml/), the format of Google
  /// Earth, as text or as the bytes of a `.kml` file.
  ///
  /// Every placemark becomes a feature, from documents and folders at any
  /// depth; a placemark of points, lines and polygons together becomes one
  /// feature of each kind. Its `id` is the feature's id. Its properties
  /// are its `name`, its `description`, the values of its `ExtendedData`
  /// (`Data` as text, `SchemaData` as typed by its schema) and its style:
  ///
  /// * `stroke`, `stroke-opacity`, `stroke-width`: the color (`#rrggbb`),
  ///   opacity (0 to 1) and width in pixels of lines and outlines;
  /// * `fill`, `fill-opacity`: the color and opacity of polygons;
  /// * `icon`, `icon-color`, `icon-scale`: the address of the icon of a
  ///   point, its color and its size.
  ///
  /// Lines whose points have heights, and tracks (`gx:Track`) with times,
  /// have the properties `elevations` (meters) and `times` (`DateTime`s):
  /// a list for each line, with a value or null for each point.
  ///
  /// Throws a [FormatException] when [kml] is not KML. Placemarks without
  /// a geometry that can be read are left out, and so are overlays,
  /// models and network links.
  static List<MapFeature> fromKml(Object kml) => readKml(kml);

  /// Reads a KMZ file: a zip archive with a KML document, `doc.kml` or
  /// else the first `.kml` file in it; see [fromKml]. Pictures in the
  /// archive are not read.
  ///
  /// Throws a [FormatException] when [kmz] is not a zip archive with KML.
  static List<MapFeature> fromKmz(Uint8List kmz) => readKmz(kmz);

  /// Reads [GPX](https://www.topografix.com/gpx.asp), the format of GPS
  /// devices and sports apps, as text or as the bytes of a `.gpx` file
  /// (GPX 1.0 and 1.1).
  ///
  /// Waypoints become points, routes lines, and a track one feature with a
  /// line for each of its segments. Each has the property `kind`
  /// (`waypoint`, `route` or `track`) and what the file says about it:
  /// `name`, `cmt`, `desc`, `src`, `sym` and `type` as text, `link` (an
  /// address), and the `number` of a route or a track. A waypoint has its
  /// height `ele` in meters and its `time` as a `DateTime`.
  ///
  /// Routes and tracks have the properties `elevations` and `times` when
  /// their points have heights or times: a list for each line, with a
  /// height in meters or a `DateTime` (or null) for each point.
  ///
  /// ```dart
  /// final track = MapFeature.fromGpx(text)
  ///     .firstWhere((feature) => feature.properties['kind'] == 'track');
  /// final heights = track.properties['elevations'] as List<List<double?>>?;
  /// ```
  ///
  /// Throws a [FormatException] when [gpx] is not GPX. Points without a
  /// position are left out, and lines of fewer than two points.
  /// Extensions (heart rate and the like) are not read.
  static List<MapFeature> fromGpx(Object gpx) => readGpx(gpx);

  /// Reads [TopoJSON](https://github.com/topojson/topojson-specification),
  /// as text or already decoded: the objects of a topology, whose lines and
  /// rings are made of shared arcs. Quantized topologies (with a
  /// `transform`) are read as well.
  ///
  /// [object] names the object of the topology to read (`'counties'`);
  /// without it, every object is read. Every geometry becomes a feature
  /// with its `properties` and its `id`; the members of a
  /// `GeometryCollection` are features of their own, and those without
  /// properties take the collection's.
  ///
  /// Throws a [FormatException] when [topoJson] is not a topology, or has
  /// no object named [object]. Lines and rings with an arc that is missing
  /// or broken are left out, and so is a polygon whose outline is.
  static List<MapFeature> fromTopoJson(Object topoJson, {String? object}) =>
      readTopoJson(topoJson, object: object);

  /// Reads a [FlatGeobuf](https://flatgeobuf.org) file, whole: its
  /// features, with the values of its columns as properties. Whole
  /// numbers are `int`s, other numbers `double`s, `Json` columns their
  /// decoded value, `DateTime` columns `DateTime`s and `Binary` columns
  /// bytes. The spatial index is not used.
  ///
  /// Only longitude and latitude are read: WGS 84 (EPSG:4326), or a
  /// geographic system that agrees with it to a meter or two (ETRS89,
  /// NAD83 and the like). Throws a [FormatException] when the file is in
  /// another coordinate system (convert it first, for example with
  /// `ogr2ogr -t_srs EPSG:4326`), or when [bytes] is not FlatGeobuf.
  /// Features that are broken, or curves, surfaces and triangles, are
  /// left out.
  static List<MapFeature> fromFlatGeobuf(Uint8List bytes) =>
      readFlatGeobuf(bytes);

  /// Reads a shapefile: the shapes of its `.shp` file, [shp], with the
  /// attributes of its `.dbf` file, [dbf], as properties. [cpg] is the
  /// text of its `.cpg` file and names the code page of the attributes,
  /// [prj] is the text of its `.prj` file and describes the coordinates.
  /// Only [shp] is needed: without [dbf] the features have no properties.
  ///
  /// Points, multipoints, polylines and polygons are read, and their Z and
  /// M kinds (whose Z and M values are not kept). The rings of a polygon
  /// are told apart by their direction: clockwise rings are outlines, the
  /// others holes in the outline they lie in. Every record becomes a
  /// feature; its properties are the fields of its row in the table:
  /// texts (`C`), numbers (`N`, `F`; whole numbers as `int`s), booleans
  /// (`L`) and dates (`D`, as `DateTime`s). Empty values are left out, and
  /// so are rows marked as deleted.
  ///
  /// [cpg] can be `UTF-8`, `ISO-8859-1` or `1252` (Windows-1252); without
  /// it texts are read as ISO-8859-1.
  ///
  /// Only longitude and latitude are read. Throws a [FormatException] when
  /// [prj] describes projected coordinates, or, without [prj], when the
  /// coordinates of the file are not degrees: convert such data first, for
  /// example with `ogr2ogr -t_srs EPSG:4326`. Also throws when [shp] or
  /// [dbf] is not what it should be, and when [cpg] names another code
  /// page. Records that are broken are left out.
  static List<MapFeature> fromShapefile({
    required Uint8List shp,
    Uint8List? dbf,
    String? prj,
    String? cpg,
  }) => readShapefile(shp: shp, dbf: dbf, prj: prj, cpg: cpg);

  /// Reads [GeoJSON](https://geojson.org): a `FeatureCollection`, a
  /// `Feature` or a bare geometry, as text or already decoded.
  ///
  /// Throws a [FormatException] when [geoJson] is not GeoJSON. Geometries
  /// that are empty or broken are left out.
  static List<MapFeature> fromGeoJson(Object geoJson) {
    final Object? json = geoJson is String ? jsonDecode(geoJson) : geoJson;
    if (json is! Map) throw const FormatException('Not a GeoJSON object');
    final out = <MapFeature>[];

    LatLng? position(Object? value) {
      if (value is! List || value.length < 2) return null;
      final lng = value[0], lat = value[1];
      if (lng is! num || lat is! num) return null;
      if (!lng.isFinite || !lat.isFinite) return null;
      return LatLng(lat.toDouble(), lng.toDouble());
    }

    List<LatLng> positions(Object? value) => [
      if (value is List)
        for (final entry in value) ?position(entry),
    ];

    void geometry(Object? value, Map<String, Object?> properties, Object? id) {
      if (value is! Map) return;
      final coordinates = value['coordinates'];
      switch (value['type']) {
        case 'Point':
          final point = position(coordinates);
          if (point != null) {
            out.add(MapFeature.point(point, properties: properties, id: id));
          }
        case 'MultiPoint':
          final points = positions(coordinates);
          if (points.isNotEmpty) {
            out.add(MapFeature.points(points, properties: properties, id: id));
          }
        case 'LineString':
          final line = positions(coordinates);
          if (line.length > 1) {
            out.add(MapFeature.line(line, properties: properties, id: id));
          }
        case 'MultiLineString':
          final lines = [
            if (coordinates is List)
              for (final line in coordinates)
                if (positions(line) case final points when points.length > 1)
                  points,
          ];
          if (lines.isNotEmpty) {
            out.add(MapFeature.lines(lines, properties: properties, id: id));
          }
        case 'Polygon' || 'MultiPolygon':
          final polygons = [
            for (final polygon
                in value['type'] == 'Polygon'
                    ? [coordinates]
                    : coordinates is List
                    ? coordinates
                    : const <Object?>[])
              [
                if (polygon is List)
                  for (final ring in polygon) positions(ring),
              ],
          ]..removeWhere((rings) => rings.isEmpty || rings.first.length < 3);
          if (polygons.isNotEmpty) {
            out.add(
              MapFeature.polygons(polygons, properties: properties, id: id),
            );
          }
        case 'GeometryCollection':
          final parts = value['geometries'];
          if (parts is List) {
            for (final part in parts) {
              geometry(part, properties, id);
            }
          }
      }
    }

    void feature(Object? value) {
      if (value is! Map) return;
      final properties = value['properties'];
      geometry(value['geometry'], {
        if (properties is Map)
          for (final entry in properties.entries) '${entry.key}': entry.value,
      }, value['id']);
    }

    switch (json['type']) {
      case 'FeatureCollection':
        final features = json['features'];
        if (features is! List) {
          throw const FormatException('A FeatureCollection has no features');
        }
        features.forEach(feature);
      case 'Feature':
        feature(json);
      case final String _:
        geometry(json, const {}, null);
      default:
        throw const FormatException('Not a GeoJSON object');
    }
    return out;
  }
}
