import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show SplatData;

import '../tiles3d/surface.dart' show SurfaceMesh;

/// Splats, and how far to move them (east, up, north) to the frame that
/// several sets of them share.
typedef PlacedSplats = ({SplatData splats, double dx, double dy, double dz});

/// The ground of a scan made of splats, as a mesh of level squares: where the
/// scan covers the ground, and how low the layers below it have to lie not to
/// show through it. `y` is up in the frame of [sets]. Null when nothing in
/// them is dense enough.
///
/// Splats have no surface, and scans have stray splats all around and below
/// them. So the ground is divided into [resolution] by [resolution] squares,
/// and the height of one is that at which its splats, taken from the lowest
/// one up, keep half the light back.
///
/// What stands on the ground (a statue, a car, a wall) would hold the ground
/// only at its own height, and what the layers below have there would show
/// through its sides. So things narrower than two fifths of the scan count as
/// the ground around them. A slope stays a slope, and a pit a pit.
SurfaceMesh? splatGround(
  List<PlacedSplats> sets, {
  int resolution = 128,
  int maxSplats = 200000,
}) {
  final total = sets.fold(0, (sum, set) => sum + set.splats.count);
  if (total == 0) return null;
  // Of a large scan some splats tell enough, each counting for several.
  final step = (total / maxSplats).ceil();
  final count = (total + step - 1) ~/ step;
  final xs = Float32List(count), ys = Float32List(count);
  final zs = Float32List(count), opacities = Float32List(count);
  final reachX = Float32List(count), reachZ = Float32List(count);
  var n = 0;
  var skip = 0;
  for (final (:splats, :dx, :dy, :dz) in sets) {
    final p = splats.positions, s = splats.scales, q = splats.rotations;
    var i = skip;
    for (; i < splats.count; i += step) {
      final opacity = splats.opacities[i];
      final px = p[i * 3] + dx, py = p[i * 3 + 1] + dy, pz = p[i * 3 + 2] + dz;
      if (!(opacity > 0.05) || !(px + py + pz).isFinite) continue;
      final x = q[i * 4], y = q[i * 4 + 1], z = q[i * 4 + 2], w = q[i * 4 + 3];
      final a = s[i * 3], b = s[i * 3 + 1], c = s[i * 3 + 2];
      // How far the ellipsoid spreads to the east and to the north.
      final ex = _length(
        a * (1 - 2 * (y * y + z * z)),
        b * 2 * (x * y - w * z),
        c * 2 * (x * z + w * y),
      );
      final ez = _length(
        a * 2 * (x * z - w * y),
        b * 2 * (y * z + w * x),
        c * (1 - 2 * (x * x + y * y)),
      );
      if (!(ex + ez).isFinite) continue;
      xs[n] = px;
      ys[n] = py;
      zs[n] = pz;
      opacities[n] = opacity;
      reachX[n] = ex;
      reachZ[n] = ez;
      n++;
    }
    skip = i - splats.count;
  }
  if (n == 0) return null;

  final (minX, maxX) = _middlePart(xs, n);
  final (minZ, maxZ) = _middlePart(zs, n);
  final (minY, maxY) = _middlePart(ys, n);
  final extent = math.max(maxX - minX, maxZ - minZ);
  if (!(extent > 0)) return null;
  final cell = extent / resolution;
  final columns = ((maxX - minX) / cell).ceil().clamp(1, resolution);
  final rows = ((maxZ - minZ) / cell).ceil().clamp(1, resolution);

  // From the lowest splat up, by a counting sort: heights need no more than
  // a few thousand steps.
  const steps = 1 << 14;
  final levels = Int32List(n);
  final starts = Int32List(steps + 1);
  final perMeter = (steps - 1) / math.max(maxY - minY, 1e-9);
  for (var i = 0; i < n; i++) {
    final level = ((ys[i] - minY) * perMeter).floor().clamp(0, steps - 1);
    levels[i] = level;
    starts[level + 1]++;
  }
  for (var level = 0; level < steps; level++) {
    starts[level + 1] += starts[level];
  }
  final order = Int32List(n);
  for (var i = 0; i < n; i++) {
    order[starts[levels[i]]++] = i;
  }

  final light = Float32List(columns * rows)..fillRange(0, columns * rows, 1);
  final low = Float32List(columns * rows)
    ..fillRange(0, columns * rows, double.nan);
  for (final i in order) {
    final x = xs[i], y = ys[i], z = zs[i];
    if (y < minY || y > maxY) continue;
    final ex = reachX[i], ez = reachZ[i];
    // The haze of the sky and of what is far away.
    if (math.max(ex, ez) > extent / 8) continue;
    final i0 = ((x - ex - minX) / cell).floor();
    final i1 = ((x + ex - minX) / cell).floor();
    final j0 = ((z - ez - minZ) / cell).floor();
    final j1 = ((z + ez - minZ) / cell).floor();
    // The share of the squares it touches that it covers.
    final area = (i1 - i0 + 1) * (j1 - j0 + 1) * cell * cell;
    final share = math.min(1.0, 4 * ex * ez / area);
    final through = math.pow(1 - opacities[i] * share, step).toDouble();
    for (var j = math.max(j0, 0); j <= math.min(j1, rows - 1); j++) {
      for (var k = math.max(i0, 0); k <= math.min(i1, columns - 1); k++) {
        final at = j * columns + k;
        if (!low[at].isNaN) continue;
        light[at] *= through;
        if (light[at] <= 0.5) low[at] = y;
      }
    }
  }
  _dropSpikes(low, columns, rows);
  final ground = _withoutThings(low, columns, rows, resolution ~/ 5);

  final corners = <double>[], heights = <double>[], norths = <double>[];
  final indices = <int>[];
  for (var j = 0; j < rows; j++) {
    for (var i = 0; i < columns; i++) {
      final y = ground[j * columns + i];
      if (y.isNaN) continue;
      final first = corners.length;
      for (final (di, dj) in const [(0, 0), (1, 0), (1, 1), (0, 1)]) {
        corners.add(minX + (i + di) * cell);
        heights.add(y);
        norths.add(minZ + (j + dj) * cell);
      }
      indices.addAll([
        first,
        first + 1,
        first + 2,
        first,
        first + 2,
        first + 3,
      ]);
    }
  }
  if (indices.isEmpty) return null;
  return SurfaceMesh(
    Float32List.fromList(corners),
    Float32List.fromList(heights),
    Float32List.fromList(norths),
    indices,
  );
}

double _length(double x, double y, double z) =>
    math.sqrt(x * x + y * y + z * z);

/// Where the first [n] of [values] lie but for the outermost hundredth at
/// either end, and a little more: a few stray splats far out do not make a
/// scan larger.
(double, double) _middlePart(Float32List values, int n) {
  final step = (n / 20000).ceil();
  final some = Float32List.fromList([
    for (var i = 0; i < n; i += step) values[i],
  ])..sort();
  final cut = some.length ~/ 100;
  final low = some[cut], high = some[some.length - 1 - cut];
  final more = (high - low) * 0.03;
  return (math.max(low - more, some.first), math.min(high + more, some.last));
}

/// Lifts single squares that lie lower than all eight around them: a clump of
/// stray splats. A trench has more than one.
void _dropSpikes(Float32List low, int columns, int rows) {
  final from = Float32List.fromList(low);
  for (var j = 1; j < rows - 1; j++) {
    for (var i = 1; i < columns - 1; i++) {
      final at = j * columns + i;
      var around = double.infinity;
      for (var dj = -1; dj <= 1; dj++) {
        for (var di = -1; di <= 1; di++) {
          if (di == 0 && dj == 0) continue;
          final value = from[at + dj * columns + di];
          if (value < around) around = value;
        }
      }
      if (around.isFinite && from[at] < around) low[at] = around;
    }
  }
}

/// [low] without what is narrower than twice [reach] squares and stands out
/// of the ground: the highest of the lowest heights of all windows of that
/// size over a square (a morphological opening). Windows may hang over the
/// rim, so that a slope is not flattened there.
Float32List _withoutThings(Float32List low, int columns, int rows, int reach) {
  final wide = columns + 2 * reach, high = rows + 2 * reach;
  final lowest = Float32List(wide * high)
    ..fillRange(0, wide * high, double.infinity);
  for (var j = 0; j < rows; j++) {
    for (var i = 0; i < columns; i++) {
      final value = low[j * columns + i];
      if (value.isNaN) continue;
      lowest[(j + reach) * wide + i + reach] = value;
    }
  }
  _slide(lowest, wide, high, reach);
  // Windows with nothing in them say nothing.
  final highest = Float32List(wide * high);
  for (var i = 0; i < highest.length; i++) {
    highest[i] = lowest[i] == double.infinity ? double.infinity : -lowest[i];
  }
  _slide(highest, wide, high, reach);
  return Float32List.fromList([
    for (var j = 0; j < rows; j++)
      for (var i = 0; i < columns; i++)
        low[j * columns + i].isNaN
            ? double.nan
            : -highest[(j + reach) * wide + i + reach],
  ]);
}

/// Gives every square of [grid] the lowest value within [reach] squares,
/// first along the rows, then along the columns.
void _slide(Float32List grid, int columns, int rows, int reach) {
  void line(int first, int step, int length, Float32List from) {
    for (var i = 0; i < length; i++) {
      from[i] = grid[first + i * step];
    }
    for (var i = 0; i < length; i++) {
      var best = double.infinity;
      final end = math.min(i + reach, length - 1);
      for (var k = math.max(i - reach, 0); k <= end; k++) {
        if (from[k] < best) best = from[k];
      }
      grid[first + i * step] = best;
    }
  }

  final from = Float32List(math.max(columns, rows));
  for (var j = 0; j < rows; j++) {
    line(j * columns, 1, columns, from);
  }
  for (var i = 0; i < columns; i++) {
    line(i, columns, rows, from);
  }
}
