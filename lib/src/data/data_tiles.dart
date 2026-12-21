import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/line_progress.dart';
import '../mvt/vector_tile.dart';
import '../mvt/vector_tile_writer.dart';
import 'geodesy.dart';
import 'map_feature.dart';

/// A feature laid out on the flat map of the world, ready to be cut into
/// tiles: `x` from 0 at the antimeridian in the west to 1 in the east, `y`
/// from 0 in the north to 1 in the south.
class ProjectedFeature {
  /// Creates a projected feature. [paths] hold interleaved `x, y`; [hole]
  /// says for each ring of a polygon whether it is a hole.
  ProjectedFeature(
    this.type,
    this.paths,
    this.properties, {
    this.hole = const [],
    this.id,
    this.progress,
    this.colors,
  }) {
    var x0 = double.infinity, y0 = double.infinity;
    var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
    for (final path in paths) {
      for (var i = 0; i + 1 < path.length; i += 2) {
        final x = path[i], y = path[i + 1];
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
    }
    minX = x0;
    minY = y0;
    maxX = x1;
    maxY = y1;
  }

  /// Projects [feature], whose place among the features of its data is
  /// [index]: tiles carry it as the property [indexProperty].
  factory ProjectedFeature.of(MapFeature feature, int index) {
    Float64List project(List<LatLng> points) {
      final out = Float64List(points.length * 2);
      for (var i = 0; i < points.length; i++) {
        final point = points[i];
        out[i * 2] = WebMercator.xFromLng(point.longitude);
        out[i * 2 + 1] = WebMercator.yFromLat(
          point.latitude.clamp(
            -WebMercator.maxLatitude,
            WebMercator.maxLatitude,
          ),
        );
      }
      return out;
    }

    final isLine = feature.type == GeometryType.lineString;
    var geometry = feature.geometry;
    // Where the points of each line are among the points it is drawn with.
    List<List<int>>? original;
    if (isLine && feature.geodesic) {
      final lines = [for (final path in geometry) greatCircleLine(path)];
      geometry = [for (final line in lines) line.points];
      original = [for (final line in lines) line.original];
    }
    // A line of the app is known as a whole: how far along it every point
    // is goes into the tiles, for gradients and trims.
    final progress = isLine
        ? [for (final path in geometry) lineProgressOf(path)]
        : null;
    final pointColors = feature.pointColors;
    List<Color>? colorsOf(int i) {
      if (pointColors == null || i >= pointColors.length) return null;
      final given = pointColors[i];
      final along = progress![i];
      final at = original?[i];
      if (along == null || given.length != (at?.length ?? along.length)) {
        return null;
      }
      if (at == null) return given;
      // The points between those given take the colors between theirs.
      final stops = ColorStops.of([
        for (var k = 0; k < given.length; k++) (along[at[k]], given[k]),
      ]);
      return [for (final value in along) stops.colorAt(value)];
    }

    return ProjectedFeature(
      feature.type,
      [
        for (final path in geometry)
          project(
            // A point without a place cannot be put into a tile. The corners
            // of lines go with their progress and colors, and stay.
            feature.type == GeometryType.point
                ? [
                    for (final point in path)
                      if (point.latitude.isFinite && point.longitude.isFinite)
                        point,
                  ]
                : path,
          ),
      ],
      {
        // Style layers read texts, numbers and booleans. The rest (lists
        // of a value per point, dates) is for the app, which gets the
        // feature itself; in every tile it would only cost.
        for (final entry in feature.properties.entries)
          if (entry.value case String() || num() || bool())
            entry.key: entry.value,
        indexProperty: index,
      },
      hole: [
        for (var i = 0; i < geometry.length; i++) feature.holes.contains(i),
      ],
      progress: progress,
      colors: isLine && pointColors != null
          ? [for (var i = 0; i < geometry.length; i++) colorsOf(i)]
          : null,
    );
  }

  /// The property of a feature in a tile that holds its place among the
  /// features of the data it was cut from.
  static const String indexProperty = r'$index';

  /// The kind of geometry.
  final GeometryType type;

  /// The geometry; see the class.
  final List<Float64List> paths;

  /// For a polygon: whether each ring is a hole of the outline before it.
  final List<bool> hole;

  /// The properties to write into tiles.
  final Map<String, Object?> properties;

  /// The feature id to write into tiles.
  final int? id;

  /// For a line: for every point of every path how far along its path the
  /// point is, from 0 to 1, measured on the ground; null for a path
  /// without length.
  final List<Float64List?>? progress;

  /// For a line whose points were given colors: the color of every point
  /// of every path; null for a path without them.
  final List<List<Color>?>? colors;

  late final List<ColorStops?> _stops = [
    for (var i = 0; i < paths.length; i++)
      if (progress?[i] case final along? when colors?[i] != null)
        ColorStops.of([
          for (var k = 0; k < along.length; k++) (along[k], colors![i]![k]),
        ])
      else
        null,
  ];

  /// The colors of the points of path [path] that a piece of it from
  /// progress [start] to [end] needs, as [lineColorsProperty] holds them;
  /// null when the path has no colors. [local] is the path in the
  /// coordinates of the tile: of points that lie closer together than a
  /// unit of the tile the first is kept.
  String? colorsOfPiece(
    int path,
    List<double> local,
    double start,
    double end,
  ) {
    final stops = _stops[path];
    if (stops == null) return null;
    final along = progress![path]!;
    final pointColors = colors![path]!;
    final low = math.min(start, end), high = math.max(start, end);
    final at = <double>[start];
    final picked = <Color>[stops.colorAt(start)];
    var x = double.nan, y = double.nan;
    for (var i = 0; i < along.length; i++) {
      final value = along[i];
      if (value <= low || value >= high) continue;
      final px = local[i * 2], py = local[i * 2 + 1];
      if (x.isFinite && (px - x) * (px - x) + (py - y) * (py - y) < 1) {
        continue;
      }
      x = px;
      y = py;
      at.add(value);
      picked.add(pointColors[i]);
    }
    at.add(end);
    picked.add(stops.colorAt(end));
    if (start > end) {
      return encodeColorStops(at.reversed.toList(), picked.reversed.toList());
    }
    return encodeColorStops(at, picked);
  }

  /// The bounds of the geometry.
  late final double minX, minY, maxX, maxY;
}

/// The parts of the line [points] (interleaved `x, y`) inside the square
/// from [low] to [high] on both axes.
List<List<double>> clipLine(List<double> points, double low, double high) => [
  for (final piece in clipLineAlong(points, null, low, high)) piece.points,
];

/// The parts of the line [points] (interleaved `x, y`) inside the square
/// from [low] to [high] on both axes, each with the value [values] (one
/// per point, or none) has where the part starts and where it ends.
List<({List<double> points, double start, double end})> clipLineAlong(
  List<double> points,
  List<double>? values,
  double low,
  double high,
) {
  final pieces = <({List<double> points, double start, double end})>[];
  List<double>? piece;
  var start = 0.0, end = 0.0;
  void finish() {
    final done = piece;
    if (done != null) pieces.add((points: done, start: start, end: end));
  }

  double valueAt(int i, double t) {
    if (values == null) return 0;
    final a = values[i ~/ 2];
    return a + (values[i ~/ 2 + 1] - a) * t;
  }

  for (var i = 0; i + 3 < points.length; i += 2) {
    final x0 = points[i], y0 = points[i + 1];
    final dx = points[i + 2] - x0, dy = points[i + 3] - y0;
    var t0 = 0.0, t1 = 1.0;
    var inside = true;
    // Against each side of the square: how far along the piece comes in,
    // and how far along it goes out.
    void side(double p, double q) {
      if (!inside) return;
      if (p == 0) {
        if (q < 0) inside = false;
        return;
      }
      final r = q / p;
      if (p < 0) {
        if (r > t1) {
          inside = false;
        } else if (r > t0) {
          t0 = r;
        }
      } else {
        if (r < t0) {
          inside = false;
        } else if (r < t1) {
          t1 = r;
        }
      }
    }

    side(-dx, x0 - low);
    side(dx, high - x0);
    side(-dy, y0 - low);
    side(dy, high - y0);
    if (!inside) {
      finish();
      piece = null;
      continue;
    }
    if (piece == null || t0 > 0) {
      finish();
      piece = [x0 + dx * t0, y0 + dy * t0];
      start = valueAt(i, t0);
    }
    piece
      ..add(x0 + dx * t1)
      ..add(y0 + dy * t1);
    end = valueAt(i, t1);
    if (t1 < 1) {
      finish();
      piece = null;
    }
  }
  finish();
  return pieces;
}

/// The part of the ring [points] (interleaved `x, y`, not closed) inside
/// the square from [low] to [high] on both axes. Empty when nothing is.
List<double> clipRing(List<double> points, double low, double high) {
  var ring = points;
  // One side of the square after the other.
  for (var side = 0; side < 4 && ring.length >= 6; side++) {
    final axis = side < 2 ? 0 : 1;
    final limit = side.isEven ? low : high;
    bool within(double v) => side.isEven ? v >= limit : v <= limit;
    final out = <double>[];
    var px = ring[ring.length - 2], py = ring[ring.length - 1];
    var previous = within(axis == 0 ? px : py);
    for (var i = 0; i < ring.length; i += 2) {
      final x = ring[i], y = ring[i + 1];
      final current = within(axis == 0 ? x : y);
      if (current != previous) {
        // Where the edge crosses the side.
        final t = axis == 0 ? (limit - px) / (x - px) : (limit - py) / (y - py);
        out
          ..add(axis == 0 ? limit : px + (x - px) * t)
          ..add(axis == 0 ? py + (y - py) * t : limit);
      }
      if (current) {
        out
          ..add(x)
          ..add(y);
      }
      px = x;
      py = y;
      previous = current;
    }
    ring = out;
  }
  return ring.length >= 6 ? ring : const [];
}

/// [points] on the grid of whole numbers, without points that fall on the
/// one before them.
Int32List _snap(List<double> points, {bool ring = false}) {
  final out = <int>[];
  for (var i = 0; i + 1 < points.length; i += 2) {
    final x = points[i].round(), y = points[i + 1].round();
    if (out.isNotEmpty && out[out.length - 2] == x && out.last == y) continue;
    out
      ..add(x)
      ..add(y);
  }
  if (ring &&
      out.length >= 4 &&
      out[0] == out[out.length - 2] &&
      out[1] == out.last) {
    out.length -= 2;
  }
  return Int32List.fromList(out);
}

Int32List _reversed(Int32List ring) {
  final out = Int32List(ring.length);
  for (var i = 0; i < ring.length; i += 2) {
    out[ring.length - 2 - i] = ring[i];
    out[ring.length - 1 - i] = ring[i + 1];
  }
  return out;
}

/// Cuts the part of [features] that lies in tile [id] out of them, in the
/// tile's own coordinates of 0 to [extent]. Lines and polygons reach
/// [buffer] units over the edge, so that strokes are not cut off there;
/// a point belongs to one tile only.
List<TileFeature> sliceFeatures(
  Iterable<ProjectedFeature> features,
  TileId id, {
  int extent = 4096,
  int buffer = 128,
}) {
  final n = (1 << id.z).toDouble();
  final reach = buffer / extent;
  final x0 = (id.x - reach) / n, x1 = (id.x + 1 + reach) / n;
  final y0 = (id.y - reach) / n, y1 = (id.y + 1 + reach) / n;
  final low = -buffer.toDouble(), high = (extent + buffer).toDouble();
  final out = <TileFeature>[];

  void slice(ProjectedFeature feature, double shift) {
    if (feature.maxX + shift < x0 ||
        feature.minX + shift > x1 ||
        feature.maxY < y0 ||
        feature.minY > y1) {
      return;
    }
    // In the coordinates of the tile.
    List<double> local(Float64List path) {
      final points = List<double>.filled(path.length, 0);
      for (var i = 0; i + 1 < path.length; i += 2) {
        points[i] = ((path[i] + shift) * n - id.x) * extent;
        points[i + 1] = (path[i + 1] * n - id.y) * extent;
      }
      return points;
    }

    final paths = <Int32List>[];
    switch (feature.type) {
      case GeometryType.point:
        final points = <int>[];
        for (final path in feature.paths) {
          final at = local(path);
          for (var i = 0; i + 1 < at.length; i += 2) {
            final x = at[i].floor(), y = at[i + 1].floor();
            if (x < 0 || y < 0 || x >= extent || y >= extent) continue;
            points
              ..add(x)
              ..add(y);
          }
        }
        if (points.isNotEmpty) paths.add(Int32List.fromList(points));
      case GeometryType.lineString:
        for (var p = 0; p < feature.paths.length; p++) {
          final path = local(feature.paths[p]);
          final along = feature.progress?[p];
          for (final piece in clipLineAlong(path, along, low, high)) {
            final line = _snap(piece.points);
            if (line.length < 4) continue;
            if (along == null) {
              paths.add(line);
              continue;
            }
            // Each piece of a line of known length is a feature of its
            // own, which says where along the line it starts and ends.
            final colors = feature.colorsOfPiece(
              p,
              path,
              piece.start,
              piece.end,
            );
            out.add(
              TileFeature(
                GeometryType.lineString,
                [line],
                properties: {
                  ...feature.properties,
                  lineStartProperty: piece.start,
                  lineEndProperty: piece.end,
                  lineColorsProperty: ?colors,
                },
                id: feature.id,
              ),
            );
          }
        }
      case GeometryType.polygon:
        // A hole goes with its outline.
        var outlineGone = true;
        for (var r = 0; r < feature.paths.length; r++) {
          final isHole = r < feature.hole.length && feature.hole[r];
          if (isHole && outlineGone) continue;
          var ring = _snap(
            clipRing(local(feature.paths[r]), low, high),
            ring: true,
          );
          final area = ring.length < 6 ? 0.0 : signedRingArea(ring);
          if (area == 0) {
            if (!isHole) outlineGone = true;
            continue;
          }
          // Outlines run clockwise on screen, holes the other way around.
          if ((area > 0) == isHole) ring = _reversed(ring);
          if (!isHole) outlineGone = false;
          paths.add(ring);
        }
      case GeometryType.unknown:
        break;
    }
    if (paths.isNotEmpty) {
      out.add(
        TileFeature(
          feature.type,
          paths,
          properties: feature.properties,
          id: feature.id,
        ),
      );
    }
  }

  for (final feature in features) {
    // A shape that runs on past the antimeridian (longitudes past ±180)
    // is drawn on the other side of the world too.
    slice(feature, 0);
    // So is a point right on it, which belongs to the first tile there.
    if (feature.maxX > 1 ||
        (feature.maxX == 1 && feature.type == GeometryType.point)) {
      slice(feature, -1);
    }
    if (feature.minX < 0) slice(feature, 1);
  }
  return out;
}
