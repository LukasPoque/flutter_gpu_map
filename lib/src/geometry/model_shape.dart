import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show GaussianSplats;
import 'package:vector_math/vector_math_64.dart' as v64;

import '../splats/splat_hit.dart';

/// One mesh of a model, for finding what a line of sight hits: its
/// triangles in its own coordinates and where it sits in the model.
class ModelShapePart {
  /// Creates a part from the corners of its triangles ([positions], three
  /// numbers per corner) and [indices], three per triangle (null: every
  /// three corners are a triangle). [transform] takes the part's
  /// coordinates to the model's.
  ModelShapePart({
    required this.transform,
    required this.positions,
    this.indices,
  }) {
    var minX = double.infinity, minY = double.infinity;
    var minZ = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    var maxZ = double.negativeInfinity;
    for (var i = 0; i + 2 < positions.length; i += 3) {
      minX = math.min(minX, positions[i]);
      minY = math.min(minY, positions[i + 1]);
      minZ = math.min(minZ, positions[i + 2]);
      maxX = math.max(maxX, positions[i]);
      maxY = math.max(maxY, positions[i + 1]);
      maxZ = math.max(maxZ, positions[i + 2]);
    }
    min = v64.Vector3(minX, minY, minZ);
    max = v64.Vector3(maxX, maxY, maxZ);
  }

  /// From the part's coordinates to the model's.
  final v64.Matrix4 transform;

  /// The corners, three numbers each.
  final Float32List positions;

  /// The corners of each triangle; null when every three corners are one.
  final Uint32List? indices;

  /// The box of the part, in its own coordinates.
  late final v64.Vector3 min, max;

  /// Whether the part has no corners.
  bool get isEmpty => positions.length < 9;

  /// From the model's coordinates to the part's; null when [transform]
  /// flattens the part.
  late final v64.Matrix4? inverse = () {
    final inverse = v64.Matrix4.copy(transform);
    return inverse.invert() == 0 ? null : inverse;
  }();
}

/// The triangles and splats of a model, for finding what a line of sight
/// hits: the meshes the model is drawn with, at rest.
class ModelShape {
  /// Creates the shape of a model made of [parts] and [splats].
  ModelShape(this.parts, {this.splats}) {
    var low = v64.Vector3.all(double.infinity);
    var high = v64.Vector3.all(double.negativeInfinity);
    for (final part in parts) {
      if (part.isEmpty) continue;
      for (var i = 0; i < 8; i++) {
        final corner = part.transform.transform3(
          v64.Vector3(
            (i & 1) == 0 ? part.min.x : part.max.x,
            (i & 2) == 0 ? part.min.y : part.max.y,
            (i & 4) == 0 ? part.min.z : part.max.z,
          ),
        );
        low = v64.Vector3(
          math.min(low.x, corner.x),
          math.min(low.y, corner.y),
          math.min(low.z, corner.z),
        );
        high = v64.Vector3(
          math.max(high.x, corner.x),
          math.max(high.y, corner.y),
          math.max(high.z, corner.z),
        );
      }
    }
    if (splats?.bounds case final bounds?) {
      low = v64.Vector3(
        math.min(low.x, bounds.min.x),
        math.min(low.y, bounds.min.y),
        math.min(low.z, bounds.min.z),
      );
      high = v64.Vector3(
        math.max(high.x, bounds.max.x),
        math.max(high.y, bounds.max.y),
        math.max(high.z, bounds.max.z),
      );
    }
    min = low;
    max = high;
  }

  /// A shape without triangles: a model that cannot be hit.
  static final empty = ModelShape(const []);

  /// The meshes of the model.
  final List<ModelShapePart> parts;

  /// The Gaussian splats of the model, in its own coordinates.
  final GaussianSplats? splats;

  /// The box of the model, in its own coordinates.
  late final v64.Vector3 min, max;

  /// Whether the shape has neither triangles nor splats.
  bool get isEmpty => !(min.x <= max.x);

  /// The longest side of the model's box, in its own units (meters).
  double get size => isEmpty
      ? 0
      : math.max(max.x - min.x, math.max(max.y - min.y, max.z - min.z));

  /// Where the ray from ([ox], [oy], [oz]) along ([dx], [dy], [dz]) first
  /// meets the model placed in the scene by [placement]: the distance from
  /// the ray's start, in scene units. Null when it misses. Both faces of a
  /// triangle count.
  double? hit(
    v64.Matrix4 placement,
    double ox,
    double oy,
    double oz,
    double dx,
    double dy,
    double dz,
  ) {
    if (isEmpty) return null;
    final length = math.sqrt(dx * dx + dy * dy + dz * dz);
    if (length == 0) return null;
    final origin = v64.Vector3(ox, oy, oz);
    final tip = v64.Vector3(
      ox + dx / length,
      oy + dy / length,
      oz + dz / length,
    );
    final toModel = v64.Matrix4.copy(placement);
    if (toModel.invert() == 0) return null;
    // In the model's coordinates the ray is not of unit length; along it,
    // a parameter stays a distance in the scene.
    final modelOrigin = toModel.transform3(origin.clone());
    final modelDirection = toModel.transform3(tip.clone())..sub(modelOrigin);
    if (_boxEntry(modelOrigin, modelDirection, min, max) == null) return null;

    double? nearest;
    for (final part in parts) {
      final toPart = part.inverse;
      if (part.isEmpty || toPart == null) continue;
      final partOrigin = toPart.transform3(modelOrigin.clone());
      final partDirection = toPart.transform3(modelOrigin + modelDirection)
        ..sub(partOrigin);
      final entry = _boxEntry(partOrigin, partDirection, part.min, part.max);
      if (entry == null || (nearest != null && entry > nearest)) continue;
      final t = _triangles(part, partOrigin, partDirection, nearest);
      if (t != null) nearest = t;
    }
    if (splats case final splats?) {
      final t = hitSplats(
        splats.data,
        modelOrigin.x,
        modelOrigin.y,
        modelOrigin.z,
        modelDirection.x,
        modelDirection.y,
        modelDirection.z,
        bounds: splats.bounds,
      );
      if (t != null && (nearest == null || t < nearest)) nearest = t;
    }
    return nearest;
  }

  /// Where the ray enters the box from [low] to [high] (0 when it starts
  /// inside), or null when it misses it.
  static double? _boxEntry(
    v64.Vector3 origin,
    v64.Vector3 direction,
    v64.Vector3 low,
    v64.Vector3 high,
  ) {
    var near = 0.0, far = double.infinity;
    for (var axis = 0; axis < 3; axis++) {
      final o = origin[axis], d = direction[axis];
      // A little slack, for flat boxes and corners on the edge.
      final slack = 1e-9 * (1 + (high[axis] - low[axis]).abs());
      final lo = low[axis] - slack, hi = high[axis] + slack;
      if (d.abs() < 1e-15) {
        if (o < lo || o > hi) return null;
        continue;
      }
      var t1 = (lo - o) / d, t2 = (hi - o) / d;
      if (t1 > t2) (t1, t2) = (t2, t1);
      if (t1 > near) near = t1;
      if (t2 < far) far = t2;
      if (near > far) return null;
    }
    return near;
  }

  /// The nearest triangle of [part] the ray meets (Möller-Trumbore), if it
  /// is nearer than [nearest].
  static double? _triangles(
    ModelShapePart part,
    v64.Vector3 origin,
    v64.Vector3 direction,
    double? nearest,
  ) {
    final p = part.positions;
    final indices = part.indices;
    final count = indices?.length ?? p.length ~/ 3;
    final ox = origin.x, oy = origin.y, oz = origin.z;
    final dx = direction.x, dy = direction.y, dz = direction.z;
    var best = nearest;
    for (var t = 0; t + 2 < count; t += 3) {
      final a = (indices == null ? t : indices[t]) * 3;
      final b = (indices == null ? t + 1 : indices[t + 1]) * 3;
      final c = (indices == null ? t + 2 : indices[t + 2]) * 3;
      if (a + 2 >= p.length || b + 2 >= p.length || c + 2 >= p.length) {
        continue;
      }
      final ax = p[a], ay = p[a + 1], az = p[a + 2];
      final e1x = p[b] - ax, e1y = p[b + 1] - ay, e1z = p[b + 2] - az;
      final e2x = p[c] - ax, e2y = p[c + 1] - ay, e2z = p[c + 2] - az;
      // pvec = direction x e2
      final px = dy * e2z - dz * e2y;
      final py = dz * e2x - dx * e2z;
      final pz = dx * e2y - dy * e2x;
      final det = e1x * px + e1y * py + e1z * pz;
      if (det.abs() < 1e-18) continue;
      final inv = 1 / det;
      final tx = ox - ax, ty = oy - ay, tz = oz - az;
      final u = (tx * px + ty * py + tz * pz) * inv;
      if (u < 0 || u > 1) continue;
      // qvec = tvec x e1
      final qx = ty * e1z - tz * e1y;
      final qy = tz * e1x - tx * e1z;
      final qz = tx * e1y - ty * e1x;
      final v = (dx * qx + dy * qy + dz * qz) * inv;
      if (v < 0 || u + v > 1) continue;
      final along = (e2x * qx + e2y * qy + e2z * qz) * inv;
      if (along <= 0) continue;
      if (best == null || along < best) best = along;
    }
    return best;
  }
}
