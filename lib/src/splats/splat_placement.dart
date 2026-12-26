import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show SplatData;

import '../render/world_space.dart';

/// Puts [splats] where [matrix] (column by column) takes them, for good:
/// their middles, their shapes and the directions their colors depend on.
/// Changes the lists of [splats].
///
/// The splats are drawn with their colors looked up by the direction of the
/// view in the engine's world, so they have to be turned with the splats, and
/// mirrored from the scene of the map into that world ([toWorld]). [matrix]
/// may mirror (the scene of the map is left-handed) and stretch unevenly.
/// [project] moves each middle once more, after [matrix].
void placeSplats(
  SplatData splats,
  Float64List matrix, {
  (double, double, double) Function(double x, double y, double z)? project,
}) {
  final m = matrix;
  final positions = splats.positions;
  for (var i = 0; i < positions.length; i += 3) {
    final px = positions[i], py = positions[i + 1], pz = positions[i + 2];
    var x = m[0] * px + m[4] * py + m[8] * pz + m[12];
    var y = m[1] * px + m[5] * py + m[9] * pz + m[13];
    var z = m[2] * px + m[6] * py + m[10] * pz + m[14];
    if (project != null) (x, y, z) = project(x, y, z);
    positions[i] = x;
    positions[i + 1] = y;
    positions[i + 2] = z;
  }

  final turn = _orthonormal(m);
  final lengths = [
    for (var c = 0; c < 3; c++)
      math.sqrt(
        m[c * 4] * m[c * 4] +
            m[c * 4 + 1] * m[c * 4 + 1] +
            m[c * 4 + 2] * m[c * 4 + 2],
      ),
  ];
  final longest = lengths.reduce(math.max);
  final shortest = lengths.reduce(math.min);
  // The map stretches east and north by up to 0.7 % differently, which no
  // one sees in the shape of a splat.
  if (longest > 0 && shortest / longest > 0.98 && _isSquare(m, longest)) {
    _turnShapes(splats, turn, (lengths[0] + lengths[1] + lengths[2]) / 3);
  } else {
    _stretchShapes(splats, m);
  }
  for (var c = 0; c < 3; c++) {
    turn[c * 3 + 2] = -turn[c * 3 + 2];
  }
  _turnColors(splats, turn);
}

/// Whether the axes of [m] stand upright on each other.
bool _isSquare(Float64List m, double length) {
  for (final (a, b) in const [(0, 4), (0, 8), (4, 8)]) {
    final dot = m[a] * m[b] + m[a + 1] * m[b + 1] + m[a + 2] * m[b + 2];
    if (dot.abs() > 0.02 * length * length) return false;
  }
  return true;
}

/// The turn (with its mirroring) in [m], as three columns of three.
Float64List _orthonormal(Float64List m) {
  final out = Float64List(9);
  for (var c = 0; c < 3; c++) {
    var x = m[c * 4], y = m[c * 4 + 1], z = m[c * 4 + 2];
    for (var b = 0; b < c; b++) {
      final dot = x * out[b * 3] + y * out[b * 3 + 1] + z * out[b * 3 + 2];
      x -= dot * out[b * 3];
      y -= dot * out[b * 3 + 1];
      z -= dot * out[b * 3 + 2];
    }
    final length = math.sqrt(x * x + y * y + z * z);
    if (length < 1e-300) {
      return Float64List.fromList(const [1, 0, 0, 0, 1, 0, 0, 0, 1]);
    }
    out[c * 3] = x / length;
    out[c * 3 + 1] = y / length;
    out[c * 3 + 2] = z / length;
  }
  return out;
}

double _determinant(Float64List m) =>
    m[0] * (m[4] * m[8] - m[7] * m[5]) -
    m[3] * (m[1] * m[8] - m[7] * m[2]) +
    m[6] * (m[1] * m[5] - m[4] * m[2]);

/// The turn (x, y, z, w) of a rotation matrix of three columns.
(double, double, double, double) _quaternion(Float64List m) {
  final xx = m[0], yy = m[4], zz = m[8];
  final trace = xx + yy + zz;
  if (trace > 0) {
    final s = math.sqrt(trace + 1) * 2;
    return ((m[5] - m[7]) / s, (m[6] - m[2]) / s, (m[1] - m[3]) / s, s / 4);
  }
  if (xx > yy && xx > zz) {
    final s = math.sqrt(math.max(1 + xx - yy - zz, 1e-30)) * 2;
    return (s / 4, (m[3] + m[1]) / s, (m[6] + m[2]) / s, (m[5] - m[7]) / s);
  }
  if (yy > zz) {
    final s = math.sqrt(math.max(1 + yy - xx - zz, 1e-30)) * 2;
    return ((m[3] + m[1]) / s, s / 4, (m[7] + m[5]) / s, (m[6] - m[2]) / s);
  }
  final s = math.sqrt(math.max(1 + zz - xx - yy, 1e-30)) * 2;
  return ((m[6] + m[2]) / s, (m[7] + m[5]) / s, s / 4, (m[1] - m[3]) / s);
}

void _turnShapes(SplatData splats, Float64List turn, double scale) {
  final scales = splats.scales;
  for (var i = 0; i < scales.length; i++) {
    scales[i] *= scale;
  }
  // An ellipsoid looks the same turned through its middle, so a mirrored
  // one is a turned one.
  final proper = _determinant(turn) < 0
      ? Float64List.fromList([for (final v in turn) -v])
      : turn;
  final (ax, ay, az, aw) = _quaternion(proper);
  final q = splats.rotations;
  for (var i = 0; i < q.length; i += 4) {
    final x = q[i], y = q[i + 1], z = q[i + 2], w = q[i + 3];
    q[i] = aw * x + ax * w + ay * z - az * y;
    q[i + 1] = aw * y - ax * z + ay * w + az * x;
    q[i + 2] = aw * z + ax * y - ay * x + az * w;
    q[i + 3] = aw * w - ax * x - ay * y - az * z;
  }
}

/// The shapes under a [m] that shears or stretches: the axes of each
/// stretched ellipsoid are found anew.
void _stretchShapes(SplatData splats, Float64List m) {
  final q = splats.rotations, s = splats.scales;
  final a = Float64List(9), cov = Float64List(9), axes = Float64List(9);
  for (var i = 0; i < splats.count; i++) {
    final x = q[i * 4], y = q[i * 4 + 1], z = q[i * 4 + 2], w = q[i * 4 + 3];
    final columns = [
      (1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)),
      (2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)),
      (2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)),
    ];
    for (var c = 0; c < 3; c++) {
      final (cx, cy, cz) = columns[c];
      final size = s[i * 3 + c];
      for (var r = 0; r < 3; r++) {
        a[c * 3 + r] = (m[r] * cx + m[4 + r] * cy + m[8 + r] * cz) * size;
      }
    }
    for (var c = 0; c < 3; c++) {
      for (var r = 0; r < 3; r++) {
        cov[c * 3 + r] =
            a[r] * a[c] + a[3 + r] * a[3 + c] + a[6 + r] * a[6 + c];
      }
    }
    _eigen(cov, axes);
    for (var c = 0; c < 3; c++) {
      s[i * 3 + c] = math.sqrt(math.max(cov[c * 4], 0));
    }
    if (_determinant(axes) < 0) {
      for (var k = 0; k < 9; k++) {
        axes[k] = -axes[k];
      }
    }
    final (nx, ny, nz, nw) = _quaternion(axes);
    q[i * 4] = nx;
    q[i * 4 + 1] = ny;
    q[i * 4 + 2] = nz;
    q[i * 4 + 3] = nw;
  }
}

/// Makes the symmetric [a] diagonal (Jacobi); the columns of [v] are its
/// axes.
void _eigen(Float64List a, Float64List v) {
  v
    ..fillRange(0, 9, 0)
    ..[0] = 1
    ..[4] = 1
    ..[8] = 1;
  for (var sweep = 0; sweep < 12; sweep++) {
    final off = a[3] * a[3] + a[6] * a[6] + a[7] * a[7];
    final on = a[0] * a[0] + a[4] * a[4] + a[8] * a[8];
    if (off <= 1e-24 * on) return;
    for (final (p, r) in const [(0, 1), (0, 2), (1, 2)]) {
      final apr = a[r * 3 + p];
      if (apr == 0) continue;
      final theta = (a[r * 4] - a[p * 4]) / (2 * apr);
      final t =
          (theta < 0 ? -1 : 1) / (theta.abs() + math.sqrt(theta * theta + 1));
      final c = 1 / math.sqrt(t * t + 1), s = t * c;
      for (var k = 0; k < 3; k++) {
        final kp = a[p * 3 + k], kr = a[r * 3 + k];
        a[p * 3 + k] = c * kp - s * kr;
        a[r * 3 + k] = s * kp + c * kr;
      }
      for (var k = 0; k < 3; k++) {
        final pk = a[k * 3 + p], rk = a[k * 3 + r];
        a[k * 3 + p] = c * pk - s * rk;
        a[k * 3 + r] = s * pk + c * rk;
      }
      for (var k = 0; k < 3; k++) {
        final kp = v[p * 3 + k], kr = v[r * 3 + k];
        v[p * 3 + k] = c * kp - s * kr;
        v[r * 3 + k] = s * kp + c * kr;
      }
    }
  }
}

/// The spherical harmonics of [degree] in the direction ([x], [y], [z]), as
/// `KHR_gaussian_splatting` has them.
List<double> splatHarmonics(int degree, double x, double y, double z) =>
    switch (degree) {
      1 => [
        -0.4886025119029199 * y,
        0.4886025119029199 * z,
        -0.4886025119029199 * x,
      ],
      2 => [
        1.092548430592079 * x * y,
        -1.092548430592079 * y * z,
        0.31539156525252 * (2 * z * z - x * x - y * y),
        -1.092548430592079 * x * z,
        0.5462742152960395 * (x * x - y * y),
      ],
      _ => throw ArgumentError.value(degree, 'degree'),
    };

/// Turns the view-dependent colors of [splats] with [turn].
///
/// The harmonics of one degree turn among themselves, by a matrix whose
/// entries are the integrals over the sphere of the turned ones times the
/// others. Those are sums over the corners of an icosahedron, which are
/// exact for products of degree 5 or less.
void _turnColors(SplatData splats, Float64List turn) {
  final sh = splats.sh;
  if (sh == null) return;
  final golden = (1 + math.sqrt(5)) / 2;
  final f = 1 / math.sqrt(1 + golden * golden);
  final corners = [
    for (final a in [-f, f])
      for (final b in [-f * golden, f * golden]) ...[
        (0.0, a, b),
        (a, b, 0.0),
        (b, 0.0, a),
      ],
  ];
  final stride = SplatData.shRestCoeffCount(splats.shDegree);
  var first = 0;
  for (var degree = 1; degree <= splats.shDegree; degree++) {
    final size = degree * 2 + 1;
    final matrix = Float64List(size * size);
    for (final (x, y, z) in corners) {
      final after = splatHarmonics(degree, x, y, z);
      // The same direction before the turn.
      final before = splatHarmonics(
        degree,
        turn[0] * x + turn[1] * y + turn[2] * z,
        turn[3] * x + turn[4] * y + turn[5] * z,
        turn[6] * x + turn[7] * y + turn[8] * z,
      );
      for (var r = 0; r < size; r++) {
        for (var c = 0; c < size; c++) {
          matrix[r * size + c] += after[r] * before[c] * math.pi / 3;
        }
      }
    }
    final old = Float64List(size);
    for (var i = 0; i < splats.count; i++) {
      for (var channel = 0; channel < 3; channel++) {
        final at = (i * stride + first) * 3 + channel;
        for (var c = 0; c < size; c++) {
          old[c] = sh[at + c * 3];
        }
        for (var r = 0; r < size; r++) {
          var sum = 0.0;
          for (var c = 0; c < size; c++) {
            sum += matrix[r * size + c] * old[c];
          }
          sh[at + r * 3] = sum;
        }
      }
    }
    first += size;
  }
}
