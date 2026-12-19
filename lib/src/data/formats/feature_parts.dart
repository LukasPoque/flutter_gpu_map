import '../../geo/lat_lng.dart';
import '../map_feature.dart';

/// The geometry of one feature of a file, gathered by kind: a feature of
/// the map has one kind of geometry, so a file's feature of several kinds
/// becomes a [MapFeature] for each.
class FeatureParts {
  /// The points.
  final points = <LatLng>[];

  /// The lines, each of two points or more.
  final lines = <List<LatLng>>[];

  /// The polygons, each its outline and then its holes.
  final polygons = <List<List<LatLng>>>[];

  final _heights = <List<double?>?>[];
  final _times = <List<DateTime?>?>[];

  /// Whether nothing was added.
  bool get isEmpty => points.isEmpty && lines.isEmpty && polygons.isEmpty;

  /// Adds [line] when it has two points or more, with a height and a time
  /// for each point, where the file has them.
  void addLine(
    List<LatLng> line, {
    List<double?>? heights,
    List<DateTime?>? times,
  }) {
    if (line.length < 2) return;
    lines.add(line);
    _heights.add(
      heights != null && heights.any((h) => h != null) ? heights : null,
    );
    _times.add(times != null && times.any((t) => t != null) ? times : null);
  }

  /// Adds the polygon of [rings], the outline first, when the outline has
  /// three points or more. Holes of fewer points are left out.
  void addPolygon(List<List<LatLng>> rings) {
    if (rings.isEmpty || rings.first.length < 3) return;
    polygons.add([
      rings.first,
      for (final hole in rings.skip(1))
        if (hole.length >= 3) hole,
    ]);
  }

  /// Adds the features of the parts to [out]: points, lines and polygons,
  /// in this order, each with [properties] and [id]. Lines get the
  /// properties `elevations` and `times` when points of them have heights
  /// or times: a list for each line, with a value (or null) for each point.
  void addTo(
    List<MapFeature> out,
    Map<String, Object?> properties, {
    Object? id,
  }) {
    if (points.isNotEmpty) {
      out.add(MapFeature.points(points, properties: properties, id: id));
    }
    if (lines.isNotEmpty) {
      List<List<T?>>? perPoint<T>(List<List<T?>?> values) =>
          values.every((v) => v == null)
          ? null
          : [
              for (var i = 0; i < lines.length; i++)
                values[i] ?? List<T?>.filled(lines[i].length, null),
            ];
      final heights = perPoint(_heights), times = perPoint(_times);
      out.add(
        MapFeature.lines(
          lines,
          properties: {...properties, 'elevations': ?heights, 'times': ?times},
          id: id,
        ),
      );
    }
    if (polygons.isNotEmpty) {
      out.add(MapFeature.polygons(polygons, properties: properties, id: id));
    }
  }
}
