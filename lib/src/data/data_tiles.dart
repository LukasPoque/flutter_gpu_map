import 'dart:typed_data';

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../mvt/vector_tile.dart';
import '../mvt/vector_tile_writer.dart';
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

    final geometry = feature.geometry;
    return ProjectedFeature(
      feature.type,
      [for (final path in geometry) project(path)],
      {...feature.properties, indexProperty: index},
      hole: [
        for (var i = 0; i < geometry.length; i++) feature.holes.contains(i),
      ],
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

  /// The bounds of the geometry.
  late final double minX, minY, maxX, maxY;
}

/// The parts of the line [points] (interleaved `x, y`) inside the square
/// from [low] to [high] on both axes.
List<List<double>> clipLine(List<double> points, double low, double high) {
  final pieces = <List<double>>[];
  List<double>? piece;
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
      piece = null;
      continue;
    }
    if (piece == null || t0 > 0) {
      piece = [x0 + dx * t0, y0 + dy * t0];
      pieces.add(piece);
    }
    piece
      ..add(x0 + dx * t1)
      ..add(y0 + dy * t1);
    if (t1 < 1) piece = null;
  }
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

  for (final feature in features) {
    if (feature.maxX < x0 ||
        feature.minX > x1 ||
        feature.maxY < y0 ||
        feature.minY > y1) {
      continue;
    }
    // In the coordinates of the tile.
    List<double> local(Float64List path) {
      final points = List<double>.filled(path.length, 0);
      for (var i = 0; i + 1 < path.length; i += 2) {
        points[i] = (path[i] * n - id.x) * extent;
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
        for (final path in feature.paths) {
          for (final piece in clipLine(local(path), low, high)) {
            final line = _snap(piece);
            if (line.length >= 4) paths.add(line);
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
  return out;
}
