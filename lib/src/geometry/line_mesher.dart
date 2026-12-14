import 'dart:math' as math;
import 'dart:typed_data';

import '../style/style_layer.dart';
import 'buffers.dart';

/// Triangulates polylines into stroke geometry whose width is applied later,
/// in the vertex shader.
///
/// Every vertex sits on the line's center and carries the direction it must
/// be pushed out by half the stroke width. That keeps the geometry valid for
/// any width, so a stroke can widen smoothly while zooming without rebuilding
/// the mesh.
class LineMesher {
  /// Creates a mesher that appends to the given vertex streams.
  LineMesher({
    required this.positions,
    required this.extrusions,
    required this.widths,
    required this.lineInfo,
    required this.colors,
    required this.indices,
  });

  /// See `FlatMeshData.positions`.
  final FloatBuffer positions;

  /// See `FlatMeshData.extrusions`.
  final FloatBuffer extrusions;

  /// See `FlatMeshData.widths`.
  final FloatBuffer widths;

  /// See `FlatMeshData.lineInfo`.
  final FloatBuffer lineInfo;

  /// See `FlatMeshData.colors`.
  final FloatBuffer colors;

  /// See `FlatMeshData.indices`.
  final IndexBuffer indices;

  /// Corners sharper than this miter length (in half widths) are beveled.
  static const double miterLimit = 2.0;

  // Per-line state, set by [addLine].
  double _w0 = 0, _w1 = 0;
  double _r = 0, _g = 0, _b = 0, _a = 0;
  double _dash = 0, _gap = 0;

  int _vertex(double x, double z, double ex, double ez, double side, double d) {
    final index = positions.length ~/ 3;
    positions.add3(x, 0, z);
    extrusions.add3(ex, side, ez);
    widths.add2(_w0, _w1);
    lineInfo.add4(d, _dash, _gap, 0);
    colors.add4(_r, _g, _b, _a);
    return index;
  }

  void _fan(
    double x,
    double z,
    double d,
    int center,
    double fromAngle,
    double sweep,
    int first,
    int last,
  ) {
    // Rim vertices every ~30 degrees between the two given edge vertices.
    final steps = math.max(1, (sweep.abs() / (math.pi / 6)).ceil());
    var prev = first;
    for (var s = 1; s < steps; s++) {
      final angle = fromAngle + sweep * s / steps;
      final v = _vertex(x, z, math.cos(angle), math.sin(angle), 1, d);
      indices.addTriangle(center, prev, v);
      prev = v;
    }
    indices.addTriangle(center, prev, last);
  }

  /// Appends a filled circle around the point `x, z`: a dot whose
  /// diameter is a stroke width, [width0] logical pixels at the tile's style
  /// zoom and [width1] at the next one. The color is linear RGBA.
  void addCircle(
    double x,
    double z, {
    required double width0,
    required double width1,
    required double r,
    required double g,
    required double b,
    required double a,
  }) {
    _w0 = width0;
    _w1 = width1;
    _r = r;
    _g = g;
    _b = b;
    _a = a;
    _dash = 0;
    _gap = 0;
    // Round enough for its size: a corner every 30 degrees for a dot, every
    // 15 for a larger circle.
    final steps = math.max(width0, width1) > 16 ? 24 : 12;
    final center = _vertex(x, z, 0, 0, 0, 0);
    final first = _vertex(x, z, 1, 0, 1, 0);
    var previous = first;
    for (var s = 1; s < steps; s++) {
      final angle = 2 * math.pi * s / steps;
      final v = _vertex(x, z, math.cos(angle), math.sin(angle), 1, 0);
      indices.addTriangle(center, previous, v);
      previous = v;
    }
    indices.addTriangle(center, previous, first);
  }

  /// Appends the stroke of one polyline.
  ///
  /// [points] holds interleaved `x, z` scene coordinates. [closed] joins the
  /// last point back to the first (a polygon outline). [width0] and [width1]
  /// are the stroke widths in logical pixels at the tile's style zoom and the
  /// next one. The color is linear RGBA.
  void addLine(
    Float64List points, {
    required bool closed,
    required double width0,
    required double width1,
    required double r,
    required double g,
    required double b,
    required double a,
    LineCap cap = LineCap.butt,
    LineJoin join = LineJoin.miter,
    double dash = 0,
    double gap = 0,
  }) {
    // Drop repeated points; they have no direction.
    final xs = <double>[];
    final zs = <double>[];
    for (var i = 0; i + 1 < points.length; i += 2) {
      final x = points[i], z = points[i + 1];
      if (xs.isNotEmpty && xs.last == x && zs.last == z) continue;
      xs.add(x);
      zs.add(z);
    }
    if (closed && xs.length > 1 && xs.first == xs.last && zs.first == zs.last) {
      xs.removeLast();
      zs.removeLast();
    }
    final n = xs.length;
    if (n < 2 || (closed && n < 3)) return;

    _w0 = width0;
    _w1 = width1;
    _r = r;
    _g = g;
    _b = b;
    _a = a;
    _dash = dash;
    _gap = gap;

    final segments = closed ? n : n - 1;
    // Unit direction of each segment.
    final dx = Float64List(segments);
    final dz = Float64List(segments);
    final len = Float64List(segments);
    for (var i = 0; i < segments; i++) {
      final j = (i + 1) % n;
      final vx = xs[j] - xs[i], vz = zs[j] - zs[i];
      final l = math.sqrt(vx * vx + vz * vz);
      len[i] = l;
      dx[i] = vx / l;
      dz[i] = vz / l;
    }

    // The pair of edge vertices the current segment starts from.
    var left = -1, right = -1;
    // The pair a closed line must finally connect back to.
    var firstLeft = -1, firstRight = -1;
    var distance = 0.0;

    void quadTo(int l, int r) {
      if (left >= 0) {
        indices
          ..addTriangle(left, right, l)
          ..addTriangle(right, r, l);
      }
    }

    final count = closed ? n + 1 : n;
    for (var k = 0; k < count; k++) {
      final i = k % n;
      final x = xs[i], z = zs[i];
      final isStart = !closed && k == 0;
      final isEnd = !closed && k == n - 1;

      if (isStart) {
        final nx = -dz[0], nz = dx[0];
        if (cap == LineCap.square) {
          left = _vertex(x, z, nx - dx[0], nz - dz[0], 1, distance);
          right = _vertex(x, z, -nx - dx[0], -nz - dz[0], -1, distance);
        } else {
          left = _vertex(x, z, nx, nz, 1, distance);
          right = _vertex(x, z, -nx, -nz, -1, distance);
          if (cap == LineCap.round) {
            final center = _vertex(x, z, 0, 0, 0, distance);
            final from = math.atan2(nz, nx);
            _fan(x, z, distance, center, from, math.pi, left, right);
          }
        }
        continue;
      }

      final prev = (k - 1) % segments;
      distance += len[prev];

      if (isEnd) {
        final nx = -dz[prev], nz = dx[prev];
        if (cap == LineCap.square) {
          final l = _vertex(x, z, nx + dx[prev], nz + dz[prev], 1, distance);
          final r = _vertex(x, z, -nx + dx[prev], -nz + dz[prev], -1, distance);
          quadTo(l, r);
        } else {
          final l = _vertex(x, z, nx, nz, 1, distance);
          final r = _vertex(x, z, -nx, -nz, -1, distance);
          quadTo(l, r);
          if (cap == LineCap.round) {
            final center = _vertex(x, z, 0, 0, 0, distance);
            final from = math.atan2(-nz, -nx);
            _fan(x, z, distance, center, from, math.pi, r, l);
          }
        }
        continue;
      }

      // A join between segment [prev] and segment [next].
      final next = closed ? k % segments : k;
      if (closed && k == 0) {
        // The first vertex of a closed line: start from the outgoing normal;
        // the join itself is built when the loop comes back around.
        final nx = -dz[next], nz = dx[next];
        left = firstLeft = _vertex(x, z, nx, nz, 1, 0);
        right = firstRight = _vertex(x, z, -nx, -nz, -1, 0);
        distance = 0;
        continue;
      }
      final n0x = -dz[prev], n0z = dx[prev];
      final n1x = -dz[next], n1z = dx[next];
      final dot = n0x * n1x + n0z * n1z;
      final cross = dx[prev] * dz[next] - dz[prev] * dx[next];

      var mx = n0x + n1x, mz = n0z + n1z;
      final ml = math.sqrt(mx * mx + mz * mz);
      var miterLength = double.infinity;
      if (ml > 1e-9) {
        mx /= ml;
        mz /= ml;
        miterLength = 1 / (mx * n1x + mz * n1z);
      }

      final nearlyStraight = dot > 0.96;
      final useMiter =
          nearlyStraight ||
          (join == LineJoin.miter && miterLength <= miterLimit);

      if (useMiter && !(closed && k == n)) {
        final l = _vertex(
          x,
          z,
          mx * miterLength,
          mz * miterLength,
          1,
          distance,
        );
        final r = _vertex(
          x,
          z,
          -mx * miterLength,
          -mz * miterLength,
          -1,
          distance,
        );
        quadTo(l, r);
        left = l;
        right = r;
        continue;
      }

      // Bevel or round: end the incoming segment square, start the outgoing
      // one square, and fill the wedge on the outside of the turn.
      final l0 = _vertex(x, z, n0x, n0z, 1, distance);
      final r0 = _vertex(x, z, -n0x, -n0z, -1, distance);
      quadTo(l0, r0);

      int l1, r1;
      if (closed && k == n) {
        l1 = firstLeft;
        r1 = firstRight;
      } else {
        l1 = _vertex(x, z, n1x, n1z, 1, distance);
        r1 = _vertex(x, z, -n1x, -n1z, -1, distance);
      }

      if (dot < 0.9999) {
        final center = _vertex(x, z, 0, 0, 0, distance);
        // cross > 0 turns left (counter-clockwise), so the outside is the
        // right-hand edge.
        final outerFrom = cross > 0 ? r0 : l0;
        final outerTo = cross > 0 ? r1 : l1;
        if (join == LineJoin.round) {
          final fromAngle = cross > 0
              ? math.atan2(-n0z, -n0x)
              : math.atan2(n0z, n0x);
          final toAngle = cross > 0
              ? math.atan2(-n1z, -n1x)
              : math.atan2(n1z, n1x);
          var sweep = toAngle - fromAngle;
          while (sweep > math.pi) {
            sweep -= 2 * math.pi;
          }
          while (sweep < -math.pi) {
            sweep += 2 * math.pi;
          }
          _fan(x, z, distance, center, fromAngle, sweep, outerFrom, outerTo);
        } else {
          indices.addTriangle(center, outerFrom, outerTo);
        }
      }
      left = l1;
      right = r1;
    }
  }
}
