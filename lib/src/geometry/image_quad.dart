import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/image_corners.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';

/// A perspective transform of the plane, as a 3×3 matrix [m]: the point
/// `(x, y)` goes to `(X / W, Y / W)`, where `(X, Y, W)` is [m] times
/// `(x, y, 1)`.
class Homography {
  /// A transform from the nine entries of its matrix, row by row.
  Homography(List<double> entries)
    : assert(entries.length == 9),
      m = Float64List.fromList(entries);

  /// The transform that takes the corners of the unit square, `(0, 0)`,
  /// `(1, 0)`, `(1, 1)` and `(0, 1)`, to the four [corners] in that order.
  /// The corners must make a convex shape.
  ///
  /// This is the mapping of a picture onto a quadrilateral that keeps
  /// straight lines straight (Heckbert, "Fundamentals of Texture Mapping
  /// and Image Warping", 1989).
  factory Homography.squareToQuad(List<(double, double)> corners) {
    assert(corners.length == 4);
    final (x0, y0) = corners[0];
    final (x1, y1) = corners[1];
    final (x2, y2) = corners[2];
    final (x3, y3) = corners[3];
    // How far the shape is from a parallelogram.
    final sx = x0 - x1 + x2 - x3, sy = y0 - y1 + y2 - y3;
    final dx1 = x1 - x2, dx2 = x3 - x2, dy1 = y1 - y2, dy2 = y3 - y2;
    final det = dx1 * dy2 - dx2 * dy1;
    final g = (sx * dy2 - dx2 * sy) / det;
    final h = (dx1 * sy - sx * dy1) / det;
    return Homography([
      x1 - x0 + g * x1, x3 - x0 + h * x3, x0, //
      y1 - y0 + g * y1, y3 - y0 + h * y3, y0,
      g, h, 1,
    ]);
  }

  /// The entries of the matrix, row by row.
  final Float64List m;

  /// The transform that undoes this one.
  Homography get inverse {
    final a = m[0], b = m[1], c = m[2];
    final d = m[3], e = m[4], f = m[5];
    final g = m[6], h = m[7], i = m[8];
    final ei = e * i - f * h, fg = f * g - d * i, dh = d * h - e * g;
    final det = a * ei + b * fg + c * dh;
    return Homography([
      ei / det, (c * h - b * i) / det, (b * f - c * e) / det, //
      fg / det, (a * i - c * g) / det, (c * d - a * f) / det,
      dh / det, (b * g - a * h) / det, (a * e - b * d) / det,
    ]);
  }

  /// The transform that applies [other] first and then this one.
  Homography operator *(Homography other) {
    final o = other.m;
    return Homography([
      for (var row = 0; row < 3; row++)
        for (var column = 0; column < 3; column++)
          m[row * 3] * o[column] +
              m[row * 3 + 1] * o[3 + column] +
              m[row * 3 + 2] * o[6 + column],
    ]);
  }

  /// Where the point ([x], [y]) goes.
  (double, double) apply(double x, double y) {
    final w = m[6] * x + m[7] * y + m[8];
    return ((m[0] * x + m[1] * y + m[2]) / w, (m[3] * x + m[4] * y + m[5]) / w);
  }
}

/// A picture laid on the map by its four corners ([ImageCorners]), in
/// normalized Web Mercator: which tiles of the map it lies on, and how a
/// tile's texture coordinates find the point of the picture there.
///
/// The picture is mapped with a [Homography], so that it is the same
/// picture however the map cuts it into tiles. Two flat triangles would
/// bend it along their shared diagonal.
class ImageQuad {
  ImageQuad._(
    this.corners,
    this.minX,
    this.minY,
    this.maxX,
    this.maxY,
    this._scale,
    this._toMap,
  ) : _toImage = _toMap.inverse;

  /// The picture on [corners], or null when they do not make a convex
  /// shape (one corner inside the others, two edges crossing, three
  /// corners in a line), which no picture can be laid on.
  ///
  /// Corners on both sides of the antimeridian are joined the short way.
  static ImageQuad? fromCorners(ImageCorners corners) {
    final points = <(double, double)>[];
    for (final corner in corners.toList()) {
      final p = WebMercator.project(corner);
      var x = p.x;
      // The copy of the world nearest to the first corner.
      if (points.isNotEmpty) x -= (x - points.first.$1).roundToDouble();
      points.add((x, p.y));
    }
    var minX = double.infinity, minY = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final (x, y) in points) {
      minX = math.min(minX, x);
      minY = math.min(minY, y);
      maxX = math.max(maxX, x);
      maxY = math.max(maxY, y);
    }
    final scale = math.max(maxX - minX, maxY - minY);
    if (!(scale > 0)) return null;
    // The transform is worked out on corners of size 1, where the numbers
    // are of one size whether the picture is a room or a country.
    final local = [
      for (final (x, y) in points) ((x - minX) / scale, (y - minY) / scale),
    ];
    if (!_isConvex(local)) return null;
    return ImageQuad._(
      List.unmodifiable(points),
      minX,
      minY,
      maxX,
      maxY,
      scale,
      Homography.squareToQuad(local),
    );
  }

  /// Whether the four [points] make a convex shape: every corner turns the
  /// same way, and none of them goes straight on.
  static bool _isConvex(List<(double, double)> points) {
    var turn = 0;
    for (var i = 0; i < 4; i++) {
      final (ax, ay) = points[i];
      final (bx, by) = points[(i + 1) % 4];
      final (cx, cy) = points[(i + 2) % 4];
      final cross = (bx - ax) * (cy - by) - (by - ay) * (cx - bx);
      if (!(cross.abs() > 1e-12)) return false;
      final sign = cross > 0 ? 1 : -1;
      if (turn != 0 && sign != turn) return false;
      turn = sign;
    }
    return true;
  }

  /// The corners in normalized Mercator, from the top left one clockwise.
  /// Their `x` may lie beyond 0..1 by a little, so that the four lie in one
  /// copy of the world.
  final List<(double, double)> corners;

  /// The box around the corners in normalized Mercator.
  final double minX, minY, maxX, maxY;

  final double _scale;
  final Homography _toMap, _toImage;

  /// The point of the map (normalized Mercator) where the point ([u], [v])
  /// of the picture lies; `u` grows to the right, `v` down, both 0..1.
  (double, double) mercatorOf(double u, double v) {
    final (x, y) = _toMap.apply(u, v);
    return (minX + x * _scale, minY + y * _scale);
  }

  /// The point of the picture at ([x], [y]) on the map (normalized
  /// Mercator, in the copy of the world of [corners]). Outside the picture
  /// it lies outside 0..1.
  (double, double) imageOf(double x, double y) =>
      _toImage.apply((x - minX) / _scale, (y - minY) / _scale);

  /// Whether the picture lies on the box from ([x0], [y0]) to ([x1],
  /// [y1]) in normalized Mercator, in any copy of the world. Touching its
  /// edge does not count.
  bool touches(double x0, double y0, double x1, double y1) =>
      _copyOn(x0, y0, x1, y1) != null;

  /// The texture map of [tile] in copy [wrap] of the world: how the
  /// texture coordinates of the tile (`u` east, `v` south, both 0..1 across
  /// it) find the point of the picture there. Null when the picture does
  /// not lie on the tile.
  ///
  /// The nine numbers are a 3×3 matrix, row by row: with `(X, Y, W)` the
  /// matrix times `(u, v, 1)`, the point of the picture is `(X / W, Y / W)`.
  /// `W` is positive on the picture. The rows are scaled so that the
  /// largest number is 1, which keeps them exact enough in 32-bit floats at
  /// any zoom.
  Float64List? tileRows(TileId tile, int wrap) {
    final n = (1 << tile.z).toDouble();
    final x0 = tile.x / n + wrap, y0 = tile.y / n;
    final copy = _copyOn(x0, y0, x0 + 1 / n, y0 + 1 / n);
    if (copy == null) return null;
    final size = 1 / n / _scale;
    final tileToLocal = Homography([
      size, 0, (x0 - copy - minX) / _scale, //
      0, size, (y0 - minY) / _scale,
      0, 0, 1,
    ]);
    final rows = (_toImage * tileToLocal).m;
    var largest = 0.0;
    for (final value in rows) {
      largest = math.max(largest, value.abs());
    }
    for (var i = 0; i < 9; i++) {
      rows[i] /= largest;
    }
    return rows;
  }

  /// The copy of the world (0 for that of [corners], 1 for the one east of
  /// it, ...) in which the picture lies on the box from ([x0], [y0]) to
  /// ([x1], [y1]), or null.
  int? _copyOn(double x0, double y0, double x1, double y1) {
    if (y1 <= minY || y0 >= maxY) return null;
    final first = (x0 - maxX).floor(), last = (x1 - minX).ceil();
    for (var copy = first; copy <= last; copy++) {
      if (maxX + copy <= x0 || minX + copy >= x1) continue;
      if (!_outside(x0 - copy, y0, x1 - copy, y1)) return copy;
    }
    return null;
  }

  /// Whether the box from ([x0], [y0]) to ([x1], [y1]) lies wholly beyond
  /// one edge of the picture. Together with the test of the boxes, this
  /// tells two convex shapes apart.
  bool _outside(double x0, double y0, double x1, double y1) {
    final box = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)];
    // Which side of each edge is inside.
    final (ax0, ay0) = corners[0];
    final (bx0, by0) = corners[1];
    final (cx0, cy0) = corners[2];
    final turn = (bx0 - ax0) * (cy0 - by0) - (by0 - ay0) * (cx0 - bx0) > 0
        ? 1.0
        : -1.0;
    for (var i = 0; i < 4; i++) {
      final (ax, ay) = corners[i];
      final (bx, by) = corners[(i + 1) % 4];
      var beyond = true;
      for (final (px, py) in box) {
        final side = ((bx - ax) * (py - ay) - (by - ay) * (px - ax)) * turn;
        if (side > 0) {
          beyond = false;
          break;
        }
      }
      if (beyond) return true;
    }
    return false;
  }
}
