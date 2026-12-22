import 'dart:math' as math;
import 'dart:typed_data';

import '../style/style_layer.dart';
import 'buffers.dart';

/// Where the picture of a patterned line sits in the sprite sheet, in
/// texture coordinates: its top left corner and its size.
typedef LinePattern = ({double u, double v, double du, double dv});

/// A dash pattern as the flat material reads it: [dash] and [gap] in line
/// widths, each to a 64th, up to 63.98, in one number. 0 is a solid line.
double packDash(double dash, double gap) {
  int code(double value) => (value.clamp(0.0, 63.98) * 64).round();
  return (code(dash) * 4096 + code(gap)).toDouble();
}

/// The dash and gap that [packDash] packed.
(double, double) unpackDash(double code) =>
    ((code / 4096).floorToDouble() / 64, (code % 4096) / 64);

/// The offset of a line as the flat material reads it: [offset0] and
/// [offset1] in logical pixels at the style zoom and one closer, each to a
/// 16th, from -127 to 127, in one number. Never 0, which is no offset.
double packOffsets(double offset0, double offset1) {
  int code(double value) => (value.clamp(-127.0, 127.0) * 16).round() + 2048;
  return (code(offset0) * 4096 + code(offset1)).toDouble();
}

/// The offsets that [packOffsets] packed.
(double, double) unpackOffsets(double code) =>
    (((code / 4096).floorToDouble() - 2048) / 16, (code % 4096 - 2048) / 16);

/// How the flat material learns that a vertex belongs to a trimmed line:
/// the trim [slot] (0 to 7) and how far along the line the vertex is
/// ([progress], 0 to 1), in one number. 0 is a line that is not trimmed.
double packTrim(int slot, double progress) =>
    1 + 2 * slot + progress.clamp(0.0, 1.0);

/// The slot and progress that [packTrim] packed; slot -1 for none.
(int, double) unpackTrim(double code) {
  if (code < 0.5) return (-1, 0);
  final slot = ((code - 1) / 2).floor();
  return (slot, code - 1 - 2 * slot);
}

/// How far the corner of a line with an offset may move, in offsets: on a
/// turn sharper than about 140 degrees the corner where the two moved
/// pieces would meet lies far away, and the line takes a short cut.
const double offsetMiterLimit = 3;

/// For every point of the line [xs], [zs] the direction a positive offset
/// moves it in, to the right of the line, scaled so that both pieces of
/// line beside a corner move by one: interleaved `x, z`.
Float64List _offsetDirections(List<double> xs, List<double> zs, bool closed) {
  final n = xs.length;
  final out = Float64List(n * 2);
  if (n < 2) return out;
  final segments = closed ? n : n - 1;
  final dx = Float64List(segments), dz = Float64List(segments);
  for (var i = 0; i < segments; i++) {
    final j = (i + 1) % n;
    final vx = xs[j] - xs[i], vz = zs[j] - zs[i];
    final l = math.sqrt(vx * vx + vz * vz);
    if (l > 0) {
      dx[i] = vx / l;
      dz[i] = vz / l;
    }
  }
  for (var i = 0; i < n; i++) {
    final hasPrev = closed || i > 0;
    final hasNext = closed || i < n - 1;
    final prev = (i - 1 + segments) % segments;
    final next = i % segments;
    // The right of a piece going (dx, dz) is (dz, -dx).
    if (!hasPrev || !hasNext) {
      final s = hasNext ? next : prev;
      out[i * 2] = dz[s];
      out[i * 2 + 1] = -dx[s];
      continue;
    }
    final r0x = dz[prev], r0z = -dx[prev];
    final r1x = dz[next], r1z = -dx[next];
    var mx = r0x + r1x, mz = r0z + r1z;
    final ml = math.sqrt(mx * mx + mz * mz);
    if (ml < 1e-9) {
      // Straight back: around the end, ahead of the way in.
      out[i * 2] = dx[prev];
      out[i * 2 + 1] = dz[prev];
      continue;
    }
    mx /= ml;
    mz /= ml;
    final scale = math.min(1 / (mx * r1x + mz * r1z), offsetMiterLimit);
    out[i * 2] = mx * scale;
    out[i * 2 + 1] = mz * scale;
  }
  return out;
}

/// The line [points] (interleaved `x, z`, `+z` north) moved [offset] to its
/// right, or to its left for a negative one, the way the flat material
/// draws a line with an offset. With [closed] the last point turns back to
/// the first. Repeated points, which have no direction, are left out, as
/// [LineMesher] does.
Float64List offsetLine(
  Float64List points,
  double offset, {
  bool closed = false,
}) {
  final (:xs, :zs, source: _) = _distinct(points, closed);
  final directions = _offsetDirections(xs, zs, closed);
  return Float64List.fromList([
    for (var i = 0; i < xs.length; i++) ...[
      xs[i] + directions[i * 2] * offset,
      zs[i] + directions[i * 2 + 1] * offset,
    ],
  ]);
}

/// The points of a line (interleaved `x, z`) without repeated ones, and
/// which point of [points] each one is. With [closed] a last point that
/// repeats the first is left out too.
({List<double> xs, List<double> zs, List<int> source}) _distinct(
  Float64List points,
  bool closed,
) {
  final xs = <double>[];
  final zs = <double>[];
  final source = <int>[];
  for (var i = 0; i + 1 < points.length; i += 2) {
    final x = points[i], z = points[i + 1];
    if (xs.isNotEmpty && xs.last == x && zs.last == z) continue;
    xs.add(x);
    zs.add(z);
    source.add(i ~/ 2);
  }
  if (closed && xs.length > 1 && xs.first == xs.last && zs.first == zs.last) {
    xs.removeLast();
    zs.removeLast();
    source.removeLast();
  }
  return (xs: xs, zs: zs, source: source);
}

/// Triangulates polylines into stroke geometry whose width is applied later,
/// in the vertex shader.
///
/// Every vertex sits on the line's center and carries the direction it must
/// be pushed out by half the stroke width. That keeps the geometry valid for
/// any width, so a stroke can widen smoothly while zooming without rebuilding
/// the mesh. A line with an offset also carries the direction its center
/// moves in, which the shader scales by the offset in pixels: every vertex
/// of a corner moves the same way, so the joins are those of the moved line.
class LineMesher {
  /// Creates a mesher that appends to the given vertex streams.
  LineMesher({
    required this.positions,
    required this.extrusions,
    required this.widths,
    required this.lineInfo,
    required this.colors,
    required this.indices,
    this.beside,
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

  /// See `FlatMeshData.slopes`: when set, every vertex gets the direction
  /// its line's offset moves it in there, `0, 0` without an offset.
  FloatBuffer? beside;

  /// The `side` of the corners of a circle.
  static const double circleKind = 8;

  /// Corners sharper than this miter length (in half widths) are beveled.
  static const double miterLimit = 2.0;

  // Per-line state, set by [addLine].
  double _w0 = 0, _w1 = 0;
  // 4 for a patterned line, [circleKind] for a circle, added to the side.
  double _kind = 0;
  // The packed dash, or the opacity of a patterned line.
  double _dashCode = 0;
  double _offsetCode = 0;
  // Per-point state.
  double _r = 0, _g = 0, _b = 0, _a = 0;
  double _trimCode = 0;
  double _mx = 0, _mz = 0;

  int _vertex(double x, double z, double ex, double ez, double side, double d) {
    final index = positions.length ~/ 3;
    positions.add3(x, 0, z);
    extrusions.add3(ex, side + _kind, ez);
    widths.add2(_w0, _w1);
    lineInfo.add4(d, _dashCode, _offsetCode, _trimCode);
    colors.add4(_r, _g, _b, _a);
    beside?.add2(_mx, _mz);
    return index;
  }

  /// Half the width of the stroke in pixels, at its widest.
  double get _radius => math.max(_w0, _w1) / 2;

  /// The angle between two rim vertices of a round corner of [radius] pixels:
  /// the rim lies a tenth of a pixel off the arc at most, up to strokes of
  /// some six pixels, and has a vertex every 30 degrees beyond.
  static double _roundStep(double radius) {
    final step = 2 * math.acos((1 - 0.1 / radius).clamp(0.0, 1.0));
    return step.clamp(math.pi / 6, math.pi / 2);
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
    // Rim vertices between the two given edge vertices, as close together as
    // it takes for a stroke this wide to look round.
    final steps = math.max(1, (sweep.abs() / _roundStep(_radius)).ceil());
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
  ///
  /// A square around it, which the material cuts round: a layer may have
  /// tens of thousands of them.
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
    _kind = circleKind;
    _dashCode = 0;
    _offsetCode = 0;
    _trimCode = 0;
    _mx = _mz = 0;
    final a0 = _vertex(x, z, -1, -1, 0, 0);
    final a1 = _vertex(x, z, 1, -1, 0, 0);
    final a2 = _vertex(x, z, 1, 1, 0, 0);
    final a3 = _vertex(x, z, -1, 1, 0, 0);
    indices
      ..addTriangle(a0, a1, a2)
      ..addTriangle(a0, a2, a3);
  }

  /// Appends the stroke of one polyline.
  ///
  /// [points] holds interleaved `x, z` scene coordinates. [closed] joins the
  /// last point back to the first (a polygon outline). [width0] and [width1]
  /// are the stroke widths in logical pixels at the tile's style zoom and the
  /// next one. The color is linear RGBA.
  ///
  /// [offset0] and [offset1] move the line to its right by that many
  /// logical pixels (to its left when negative); [beside] must be set for
  /// that. [pointColors] gives every point a linear RGBA color of its own
  /// instead. [progress] says for every point how far along the whole line
  /// it is (0 to 1), for a line trimmed by the slot [trimSlot]. [pattern]
  /// draws the line with a picture of the sprite sheet; then [a] is its
  /// opacity and the dashes are left out.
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
    double offset0 = 0,
    double offset1 = 0,
    Float32List? pointColors,
    Float64List? progress,
    int trimSlot = -1,
    LinePattern? pattern,
  }) {
    // Drop repeated points; they have no direction.
    final (:xs, :zs, :source) = _distinct(points, closed);
    final n = xs.length;
    if (n < 2 || (closed && n < 3)) return;

    _w0 = width0;
    _w1 = width1;
    _trimCode = 0;
    _mx = _mz = 0;
    if (pattern == null) {
      _kind = 0;
      _dashCode = packDash(dash, gap);
      _r = r;
      _g = g;
      _b = b;
      _a = a;
    } else {
      // A patterned line carries its picture where others carry their
      // color, and its opacity where they carry their dashes.
      _kind = 4;
      _dashCode = a;
      _r = pattern.u;
      _g = pattern.v;
      _b = pattern.du;
      _a = pattern.dv;
    }
    final hasOffset = beside != null && (offset0 != 0 || offset1 != 0);
    _offsetCode = hasOffset ? packOffsets(offset0, offset1) : 0;
    final offsets = hasOffset ? _offsetDirections(xs, zs, closed) : null;
    final colorsOfPoints = pattern == null ? pointColors : null;
    final trimmed = progress != null && trimSlot >= 0;

    // The state of the vertices of the [i]th point.
    void point(int i) {
      final from = source[i];
      if (colorsOfPoints != null && colorsOfPoints.length >= from * 4 + 4) {
        _r = colorsOfPoints[from * 4];
        _g = colorsOfPoints[from * 4 + 1];
        _b = colorsOfPoints[from * 4 + 2];
        _a = colorsOfPoints[from * 4 + 3];
      }
      if (trimmed && from < progress.length) {
        _trimCode = packTrim(trimSlot, progress[from]);
      }
      if (offsets != null) {
        _mx = offsets[i * 2];
        _mz = offsets[i * 2 + 1];
      }
    }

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
      point(i);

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
      // The point of a thin stroke's corner reaches less than a quarter of a
      // pixel past a round one: nobody sees it, and it takes two vertices
      // instead of eight.
      final useMiter =
          nearlyStraight ||
          (join == LineJoin.miter && miterLength <= miterLimit) ||
          (join == LineJoin.round &&
              dot > 0 &&
              (miterLength - 1) * _radius < 0.25);

      if (closed && k == 0) {
        distance = 0;
        if (!useMiter) {
          // The first corner of a closed line: start from the outgoing
          // normal; the join itself is built when the loop comes back
          // around.
          left = firstLeft = _vertex(x, z, n1x, n1z, 1, 0);
          right = firstRight = _vertex(x, z, -n1x, -n1z, -1, 0);
          continue;
        }
      }

      // A mitered first corner is built twice, at the start and at the end
      // of the way around, which differ in their distance.
      if (useMiter) {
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
