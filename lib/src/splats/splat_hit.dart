import 'dart:math' as math;

import 'package:flutter_scene/scene.dart' show SplatData;
import 'package:vector_math/vector_math.dart' show Aabb3;

/// How far along the ray from ([ox], [oy], [oz]) along ([dx], [dy], [dz])
/// the surface of [splats] is, in lengths of the direction; null when the
/// ray misses them.
///
/// Splats have no surface: it is taken to be where half of the light from
/// behind is kept back, as the eye sees it. The ray is in the coordinates
/// of the splats. [bounds] is the box around them, to tell a miss quickly.
double? hitSplats(
  SplatData splats,
  double ox,
  double oy,
  double oz,
  double dx,
  double dy,
  double dz, {
  Aabb3? bounds,
}) {
  final square = dx * dx + dy * dy + dz * dz;
  if (square == 0) return null;
  if (bounds != null) {
    // The box as a ball: a splat reaches as far as its box.
    final c = bounds.center;
    final x = ox - c.x, y = oy - c.y, z = oz - c.z;
    final near = -(x * dx + y * dy + z * dz) / square;
    final mx = x + dx * near, my = y + dy * near, mz = z + dz * near;
    final radius = bounds.max.distanceTo(bounds.min) / 2;
    if (mx * mx + my * my + mz * mz > radius * radius) return null;
  }
  final p = splats.positions, s = splats.scales, q = splats.rotations;
  final met = <(double, double)>[];
  for (var i = 0; i < splats.count; i++) {
    final i3 = i * 3;
    final rx = ox - p[i3], ry = oy - p[i3 + 1], rz = oz - p[i3 + 2];
    final near = -(rx * dx + ry * dy + rz * dz) / square;
    final cx = rx + dx * near, cy = ry + dy * near, cz = rz + dz * near;
    final reach = 3 * math.max(s[i3], math.max(s[i3 + 1], s[i3 + 2]));
    if (cx * cx + cy * cy + cz * cz > reach * reach) continue;
    // In the splat's own axes, where it is a ball of size 1.
    final i4 = i * 4;
    final x = q[i4], y = q[i4 + 1], z = q[i4 + 2], w = q[i4 + 3];
    (double, double, double) own(double a, double b, double c) => (
      ((1 - 2 * (y * y + z * z)) * a +
              2 * (x * y + w * z) * b +
              2 * (x * z - w * y) * c) /
          math.max(s[i3], 1e-9),
      (2 * (x * y - w * z) * a +
              (1 - 2 * (x * x + z * z)) * b +
              2 * (y * z + w * x) * c) /
          math.max(s[i3 + 1], 1e-9),
      (2 * (x * z + w * y) * a +
              2 * (y * z - w * x) * b +
              (1 - 2 * (x * x + y * y)) * c) /
          math.max(s[i3 + 2], 1e-9),
    );
    final (ux, uy, uz) = own(rx, ry, rz);
    final (vx, vy, vz) = own(dx, dy, dz);
    final t = -(ux * vx + uy * vy + uz * vz) / (vx * vx + vy * vy + vz * vz);
    if (!(t > 0)) continue;
    final gx = ux + vx * t, gy = uy + vy * t, gz = uz + vz * t;
    final distance = gx * gx + gy * gy + gz * gz;
    if (distance > 9) continue;
    final alpha = splats.opacities[i] * math.exp(-0.5 * distance);
    if (alpha > 0.004) met.add((t, alpha));
  }
  met.sort((a, b) => a.$1.compareTo(b.$1));
  var light = 1.0;
  for (final (t, alpha) in met) {
    light *= 1 - alpha;
    if (light <= 0.5) return t;
  }
  return null;
}
