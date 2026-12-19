import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../mvt/vector_tile.dart' show GeometryType;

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
