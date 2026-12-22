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
    ProjectedFeature? whole,
  }) : _whole = whole {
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

  // The feature this one is a simplified form of: it has the colors of all
  // points.
  final ProjectedFeature? _whole;

  // For every point of every path how much the shape changes without it, as
  // the square of a distance.
  late final List<Float32List> _weights = [
    for (final path in paths)
      weighPoints(path, ring: type == GeometryType.polygon),
  ];

  /// The feature without the points that lie closer than [tolerance] to the
  /// line between those that stay (Douglas-Peucker), or this one when every
  /// point counts. Points keep their progress along the line.
  ProjectedFeature simplified(double tolerance) {
    if (type != GeometryType.lineString && type != GeometryType.polygon) {
      return this;
    }
    final least = tolerance * tolerance;
    final fewest = type == GeometryType.polygon ? 3 : 2;
    var any = false;
    final kept = <List<int>?>[];
    for (var p = 0; p < paths.length; p++) {
      final weights = _weights[p];
      final n = weights.length;
      var count = 0;
      for (var i = 0; i < n; i++) {
        if (weights[i] > least) count++;
      }
      if (count == n || n <= fewest) {
        kept.add(null);
        continue;
      }
      any = true;
      if (count >= fewest) {
        kept.add([
          for (var i = 0; i < n; i++)
            if (weights[i] > least) i,
        ]);
        continue;
      }
      // An area too small to see its shape: its three corners furthest
      // apart.
      final order = List.generate(n, (i) => i)
        ..sort((a, b) {
          final byWeight = weights[b].compareTo(weights[a]);
          return byWeight != 0 ? byWeight : a.compareTo(b);
        });
      kept.add(order.sublist(0, fewest)..sort());
    }
    if (!any) return this;
    Float64List pick(List<double> values, List<int> at, int per) {
      final out = Float64List(at.length * per);
      for (var i = 0; i < at.length; i++) {
        for (var c = 0; c < per; c++) {
          out[i * per + c] = values[at[i] * per + c];
        }
      }
      return out;
    }

    return ProjectedFeature(
      type,
      [
        for (var p = 0; p < paths.length; p++)
          if (kept[p] case final at?) pick(paths[p], at, 2) else paths[p],
      ],
      properties,
      hole: hole,
      id: id,
      progress: progress == null
          ? null
          : [
              for (var p = 0; p < paths.length; p++)
                if ((progress![p], kept[p]) case (final along?, final at?))
                  pick(along, at, 1)
                else
                  progress![p],
            ],
      whole: _whole ?? this,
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
  /// null when the path has no colors. [scale] is the length of the world
  /// in units of the tile: of points that lie closer together than a unit
  /// the first is kept.
  String? colorsOfPiece(int path, double scale, double start, double end) {
    final whole = _whole;
    if (whole != null) return whole.colorsOfPiece(path, scale, start, end);
    final stops = _stops[path];
    if (stops == null) return null;
    final along = progress![path]!;
    final pointColors = colors![path]!;
    final low = math.min(start, end), high = math.max(start, end);
    final points = paths[path];
    final at = <double>[start];
    final picked = <Color>[stops.colorAt(start)];
    var x = double.nan, y = double.nan;
    // The progress grows along the path: skip to the first point after
    // [low].
    var first = 0, after = along.length;
    while (first < after) {
      final middle = (first + after) >> 1;
      if (along[middle] <= low) {
        first = middle + 1;
      } else {
        after = middle;
      }
    }
    for (var i = first; i < along.length && along[i] < high; i++) {
      final value = along[i];
      final px = points[i * 2] * scale, py = points[i * 2 + 1] * scale;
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

  /// How many edges of a line share a box in [stretchesOf].
  static const int stretch = 64;

  late final List<Float64List?> _stretches = List.filled(paths.length, null);

  /// The boxes (left, top, right, bottom) around every [stretch] edges of
  /// the line [path], so that a tile looks only at the stretches near it: a
  /// long track runs through many tiles, and most of it is in none of them.
  Float64List stretchesOf(int path) {
    final known = _stretches[path];
    if (known != null) return known;
    final points = paths[path];
    final edges = math.max(0, points.length ~/ 2 - 1);
    final boxes = Float64List((edges + stretch - 1) ~/ stretch * 4);
    for (var b = 0; b < boxes.length; b += 4) {
      final from = b ~/ 4 * stretch;
      final to = math.min(edges, from + stretch);
      var x0 = double.infinity, y0 = double.infinity;
      var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
      for (var i = from; i <= to; i++) {
        final x = points[i * 2], y = points[i * 2 + 1];
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
      boxes
        ..[b] = x0
        ..[b + 1] = y0
        ..[b + 2] = x1
        ..[b + 3] = y1;
    }
    return _stretches[path] = boxes;
  }
}

/// For every point of [points] (interleaved `x, y`) how much the shape of
/// the line changes without it, as the square of a distance: the weights of
/// Douglas and Peucker's way to simplify a line, for all tolerances at once.
/// The ends of a line, and the first point of a [ring] (not closed), weigh
/// infinitely much.
Float32List weighPoints(Float64List points, {bool ring = false}) {
  final n = points.length ~/ 2;
  final weights = Float32List(n);
  if (n == 0) return weights;
  for (var i = 0; i < points.length; i++) {
    // A corner without a place ends the line there: nothing is left out.
    if (!points[i].isFinite) {
      return weights..fillRange(0, n, double.infinity);
    }
  }
  weights[0] = double.infinity;
  final last = ring ? n : n - 1;
  if (!ring) weights[last] = double.infinity;
  // From one fixed point to the next. A long line gets some on its way, so
  // that a tangled one takes no longer than a straight one.
  const chunk = 2048;
  final open = <int>[];
  for (var from = 0; from < last; from += chunk) {
    final to = math.min(from + chunk, last);
    if (to < n) weights[to] = double.infinity;
    open
      ..add(from)
      ..add(to);
    while (open.isNotEmpty) {
      final b = open.removeLast(), a = open.removeLast();
      if (b - a < 2) continue;
      final ax = points[a * 2], ay = points[a * 2 + 1];
      final end = b == n ? 0 : b;
      final ex = points[end * 2] - ax, ey = points[end * 2 + 1] - ay;
      final length = ex * ex + ey * ey;
      final middle = (a + b) >> 1;
      var furthest = _leastWeight, at = -1;
      for (var i = a + 1; i < b; i++) {
        var dx = points[i * 2] - ax, dy = points[i * 2 + 1] - ay;
        if (length > 0) {
          final t = (dx * ex + dy * ey) / length;
          if (t >= 1) {
            dx -= ex;
            dy -= ey;
          } else if (t > 0) {
            dx -= ex * t;
            dy -= ey * t;
          }
        }
        final distance = dx * dx + dy * dy;
        // Of points equally far the one in the middle, which splits the
        // line best.
        if (distance > furthest ||
            (distance == furthest &&
                at >= 0 &&
                (i - middle).abs() < (at - middle).abs())) {
          furthest = distance;
          at = i;
        }
      }
      if (at < 0) continue;
      // No more than the point that split the line here: left out together
      // with it, a point is as close to the line as it was then.
      weights[at] = math.min(furthest, math.min(weights[a], weights[end]));
      open
        ..add(a)
        ..add(at)
        ..add(at)
        ..add(b);
    }
  }
  return weights;
}

// Points closer than some millimeters to the line weigh nothing.
const _leastWeight = 1e-20;

/// A run of features with their bounds side by side, so that the few that
/// lie in a tile are found quickly among many.
class ProjectedFeatures {
  /// Creates the run of [features].
  ProjectedFeatures(this.features)
    : _bounds = Float64List(features.length * 4) {
    for (var i = 0; i < features.length; i++) {
      final feature = features[i];
      _bounds
        ..[i * 4] = feature.minX
        ..[i * 4 + 1] = feature.minY
        ..[i * 4 + 2] = feature.maxX
        ..[i * 4 + 3] = feature.maxY;
    }
  }

  /// The features.
  final List<ProjectedFeature> features;

  final Float64List _bounds;

  /// The features that may reach into tile [id], in their order.
  List<ProjectedFeature> near(TileId id, {double reach = 128 / 4096}) {
    final n = (1 << id.z).toDouble();
    final x0 = (id.x - reach) / n, x1 = (id.x + 1 + reach) / n;
    final y0 = (id.y - reach) / n, y1 = (id.y + 1 + reach) / n;
    final out = <ProjectedFeature>[];
    final bounds = _bounds;
    for (var i = 0; i < bounds.length; i += 4) {
      final left = bounds[i], right = bounds[i + 2];
      if (bounds[i + 3] < y0 || bounds[i + 1] > y1) continue;
      // Here, or in the copy of the world beside the antimeridian.
      if ((right >= x0 && left <= x1) ||
          (right >= 1 && right - 1 >= x0 && left - 1 <= x1) ||
          (left < 0 && right + 1 >= x0 && left + 1 <= x1)) {
        out.add(features[i ~/ 4]);
      }
    }
    return out;
  }
}

/// The parts of the line [points] (interleaved `x, y`) inside the square
/// from [low] to [high] on both axes.
List<List<double>> clipLine(List<double> points, double low, double high) => [
  for (final piece in clipLineAlong(points, null, low, high)) piece.points,
];

/// The parts of the line [points] (interleaved `x, y`) inside the square
/// from [low] to [high] on both axes, each with the value [values] (one
/// per point, or none) has at every point, where the part starts and where
/// it ends.
///
/// Every point is taken times [scale], plus [dx] and [dy]. [stretches] are
/// the boxes of [ProjectedFeature.stretchesOf], if there are any.
List<({List<double> points, double start, double end, List<double>? values})>
clipLineAlong(
  List<double> points,
  List<double>? values,
  double low,
  double high, {
  double scale = 1,
  double dx = 0,
  double dy = 0,
  Float64List? stretches,
}) {
  final pieces =
      <
        ({List<double> points, double start, double end, List<double>? values})
      >[];
  List<double>? piece, along;
  var start = 0.0, end = 0.0;
  void finish() {
    final done = piece;
    if (done != null) {
      pieces.add((points: done, start: start, end: end, values: along));
    }
    piece = null;
  }

  double valueAt(int i, double t) {
    if (values == null) return 0;
    final a = values[i];
    return a + (values[i + 1] - a) * t;
  }

  final edges = points.length ~/ 2 - 1;
  var i = 0;
  while (i < edges) {
    var to = edges;
    if (stretches != null) {
      final box = i ~/ ProjectedFeature.stretch * 4;
      to = math.min(edges, i + ProjectedFeature.stretch);
      if (stretches[box + 2] * scale + dx < low ||
          stretches[box] * scale + dx > high ||
          stretches[box + 3] * scale + dy < low ||
          stretches[box + 1] * scale + dy > high) {
        finish();
        i = to;
        continue;
      }
    }
    var x1 = points[i * 2] * scale + dx, y1 = points[i * 2 + 1] * scale + dy;
    for (; i < to; i++) {
      final x0 = x1, y0 = y1;
      x1 = points[i * 2 + 2] * scale + dx;
      y1 = points[i * 2 + 3] * scale + dy;
      // An edge that lies inside as a whole, as most do.
      if (x0 >= low &&
          x0 <= high &&
          y0 >= low &&
          y0 <= high &&
          x1 >= low &&
          x1 <= high &&
          y1 >= low &&
          y1 <= high) {
        final open = piece;
        if (open == null) {
          piece = [x0, y0, x1, y1];
          start = valueAt(i, 0);
          along = values == null ? null : [start];
        } else {
          open
            ..add(x1)
            ..add(y1);
        }
        end = valueAt(i, 1);
        along?.add(end);
        continue;
      }
      // Where along the edge it comes into the square, and where it leaves:
      // against each side in turn (Liang-Barsky).
      final ex = x1 - x0, ey = y1 - y0;
      var t0 = 0.0, t1 = 1.0;
      // A corner without a place ends the line.
      var inside = ex.isFinite && ey.isFinite;
      for (var side = 0; side < 4; side++) {
        final p = switch (side) {
          0 => -ex,
          1 => ex,
          2 => -ey,
          _ => ey,
        };
        final q = switch (side) {
          0 => x0 - low,
          1 => high - x0,
          2 => y0 - low,
          _ => high - y0,
        };
        if (p == 0) {
          if (q < 0) inside = false;
        } else if (p < 0) {
          if (q / p > t0) t0 = q / p;
        } else if (q / p < t1) {
          t1 = q / p;
        }
      }
      if (!inside || t0 > t1) {
        finish();
        continue;
      }
      if (piece == null || t0 > 0) {
        finish();
        piece = [x0 + ex * t0, y0 + ey * t0];
        start = valueAt(i, t0);
        along = values == null ? null : [start];
      }
      piece!
        ..add(x0 + ex * t1)
        ..add(y0 + ey * t1);
      end = valueAt(i, t1);
      along?.add(end);
      if (t1 < 1) finish();
    }
  }
  finish();
  return pieces;
}

/// The part of the ring [points] (interleaved `x, y`, not closed) inside
/// the square from [low] to [high] on both axes. Empty when nothing is.
List<double> clipRing(List<double> points, double low, double high) {
  var ring = points;
  // Most rings lie in the square as a whole.
  var inside = true;
  for (var i = 0; inside && i < ring.length; i++) {
    inside = ring[i] >= low && ring[i] <= high;
  }
  if (inside) return ring.length >= 6 ? ring : const [];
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
  final out = <TileFeature>[];
  for (final feature in features) {
    sliceFeature(feature, id, out.add, extent: extent, buffer: buffer);
  }
  return out;
}

/// Cuts the part of [feature] that lies in tile [id] out of it and gives it
/// to [add]; see [sliceFeatures].
void sliceFeature(
  ProjectedFeature feature,
  TileId id,
  void Function(TileFeature) add, {
  int extent = 4096,
  int buffer = 128,
}) {
  void slice(double shift) => _slice(feature, id, add, extent, buffer, shift);
  // A shape that runs on past the antimeridian (longitudes past ±180)
  // is drawn on the other side of the world too.
  slice(0);
  // So is a point right on it, which belongs to the first tile there.
  if (feature.maxX > 1 ||
      (feature.maxX == 1 && feature.type == GeometryType.point)) {
    slice(-1);
  }
  if (feature.minX < 0) slice(1);
}

void _slice(
  ProjectedFeature feature,
  TileId id,
  void Function(TileFeature) add,
  int extent,
  int buffer,
  double shift,
) {
  final n = (1 << id.z).toDouble();
  final reach = buffer / extent;
  if (feature.maxX + shift < (id.x - reach) / n ||
      feature.minX + shift > (id.x + 1 + reach) / n ||
      feature.maxY < (id.y - reach) / n ||
      feature.minY > (id.y + 1 + reach) / n) {
    return;
  }
  final low = -buffer.toDouble(), high = (extent + buffer).toDouble();
  // Into the coordinates of the tile.
  final scale = n * extent;
  final dx = (shift * n - id.x) * extent, dy = -id.y.toDouble() * extent;

  final paths = <Int32List>[];
  switch (feature.type) {
    case GeometryType.point:
      final points = <int>[];
      for (final path in feature.paths) {
        for (var i = 0; i + 1 < path.length; i += 2) {
          final x = (path[i] * scale + dx).floor();
          final y = (path[i + 1] * scale + dy).floor();
          if (x < 0 || y < 0 || x >= extent || y >= extent) continue;
          points
            ..add(x)
            ..add(y);
        }
      }
      if (points.isNotEmpty) paths.add(Int32List.fromList(points));
    case GeometryType.lineString:
      for (var p = 0; p < feature.paths.length; p++) {
        final path = feature.paths[p];
        final along = feature.progress?[p];
        final pieces = clipLineAlong(
          path,
          along,
          low,
          high,
          scale: scale,
          dx: dx,
          dy: dy,
          stretches: path.length > ProjectedFeature.stretch * 4
              ? feature.stretchesOf(p)
              : null,
        );
        for (final piece in pieces) {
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
            scale,
            piece.start,
            piece.end,
          );
          add(
            TileFeature(
              GeometryType.lineString,
              [line],
              properties: {
                ...feature.properties,
                lineStartProperty: piece.start,
                lineEndProperty: piece.end,
                lineAlongProperty: ?encodeProgress(piece.points, piece.values!),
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
        final path = feature.paths[r];
        final local = Float64List(path.length);
        for (var i = 0; i + 1 < path.length; i += 2) {
          local[i] = path[i] * scale + dx;
          local[i + 1] = path[i + 1] * scale + dy;
        }
        var ring = _snap(clipRing(local, low, high), ring: true);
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
    add(
      TileFeature(
        feature.type,
        paths,
        properties: feature.properties,
        id: feature.id,
      ),
    );
  }
}
