import 'dart:math' as math;
import 'dart:typed_data';

import '../geometry/feature_query.dart' show pointInPolygon;

/// The triangles of a model laid out on the ground: `x` east and `z` north
/// in scene units, `y` the height.
class SurfaceMesh {
  /// Creates a mesh from its corners and, three per triangle, the [indices]
  /// of them (null when the corners already come in threes).
  SurfaceMesh(this.xs, this.ys, this.zs, this.indices);

  /// Takes the corners of a mesh to the ground frame: [positions] holds
  /// `x, y, z` per corner, [transform] (4x4, column-major) takes them there,
  /// and ([dx], [dy], [dz]) is added afterwards. [project], when given,
  /// moves each corner once more before that.
  factory SurfaceMesh.from(
    Float32List positions,
    List<int>? indices,
    List<double> transform, {
    double dx = 0,
    double dy = 0,
    double dz = 0,
    (double, double, double) Function(double x, double y, double z)? project,
  }) {
    final count = positions.length ~/ 3;
    final xs = Float32List(count), ys = Float32List(count);
    final zs = Float32List(count);
    final m = transform;
    for (var i = 0; i < count; i++) {
      final px = positions[i * 3], py = positions[i * 3 + 1];
      final pz = positions[i * 3 + 2];
      var x = m[0] * px + m[4] * py + m[8] * pz + m[12];
      var y = m[1] * px + m[5] * py + m[9] * pz + m[13];
      var z = m[2] * px + m[6] * py + m[10] * pz + m[14];
      if (project != null) (x, y, z) = project(x, y, z);
      xs[i] = x + dx;
      ys[i] = y + dy;
      zs[i] = z + dz;
    }
    return SurfaceMesh(xs, ys, zs, indices);
  }

  /// The corners.
  final Float32List xs, ys, zs;

  /// Three corners per triangle, or null.
  final List<int>? indices;

  /// The number of triangles.
  int get triangles => (indices?.length ?? xs.length) ~/ 3;

  /// Corner [corner] (0 to 2) of triangle [triangle].
  int corner(int triangle, int corner) =>
      indices?[triangle * 3 + corner] ?? triangle * 3 + corner;
}

/// The heights of a tile's models over a grid: how high the surface is at a
/// place, without going through its triangles each time.
class TileHeights {
  TileHeights._(
    this.minX,
    this.minZ,
    this.cellX,
    this.cellZ,
    this.columns,
    this.rows,
    this.values,
    this.low,
    this.high,
  );

  /// The heights of [meshes] over a grid of [size] by [size] cells, or null
  /// when they hold no triangle.
  static TileHeights? build(List<SurfaceMesh> meshes, {int size = 32}) {
    var minX = double.infinity, maxX = double.negativeInfinity;
    var minZ = double.infinity, maxZ = double.negativeInfinity;
    var low = double.infinity, high = double.negativeInfinity;
    var any = false;
    for (final mesh in meshes) {
      if (mesh.triangles == 0) continue;
      for (var i = 0; i < mesh.xs.length; i++) {
        final x = mesh.xs[i], y = mesh.ys[i], z = mesh.zs[i];
        if (!x.isFinite || !y.isFinite || !z.isFinite) continue;
        any = true;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (z < minZ) minZ = z;
        if (z > maxZ) maxZ = z;
        if (y < low) low = y;
        if (y > high) high = y;
      }
    }
    if (!any) return null;
    final cellX = math.max((maxX - minX) / size, 1e-6);
    final cellZ = math.max((maxZ - minZ) / size, 1e-6);
    final values = Float32List(size * size)
      ..fillRange(0, size * size, double.nan);
    // Where no triangle covers the middle of a cell: the highest corner of
    // the small triangles that lie in it.
    final small = Float32List(size * size)
      ..fillRange(0, size * size, double.nan);

    int cellOf(double v, double min, double cell) =>
        ((v - min) / cell).floor().clamp(0, size - 1);

    for (final mesh in meshes) {
      final xs = mesh.xs, ys = mesh.ys, zs = mesh.zs;
      for (var t = 0; t < mesh.triangles; t++) {
        final a = mesh.corner(t, 0), b = mesh.corner(t, 1);
        final c = mesh.corner(t, 2);
        final ax = xs[a], az = zs[a], bx = xs[b], bz = zs[b];
        final cx = xs[c], cz = zs[c];
        final ay = ys[a], by = ys[b], cy = ys[c];
        if (!(ax + bx + cx + az + bz + cz + ay + by + cy).isFinite) continue;
        final top = math.max(ay, math.max(by, cy));
        final center =
            cellOf((az + bz + cz) / 3, minZ, cellZ) * size +
            cellOf((ax + bx + cx) / 3, minX, cellX);
        if (!(small[center] >= top)) small[center] = top;

        final area = (bx - ax) * (cz - az) - (cx - ax) * (bz - az);
        if (area.abs() < 1e-12) continue;
        // The cells whose middle may lie in the triangle.
        final i0 = ((math.min(ax, math.min(bx, cx)) - minX) / cellX - 0.5)
            .ceil()
            .clamp(0, size - 1);
        final i1 = ((math.max(ax, math.max(bx, cx)) - minX) / cellX - 0.5)
            .floor()
            .clamp(0, size - 1);
        final j0 = ((math.min(az, math.min(bz, cz)) - minZ) / cellZ - 0.5)
            .ceil()
            .clamp(0, size - 1);
        final j1 = ((math.max(az, math.max(bz, cz)) - minZ) / cellZ - 0.5)
            .floor()
            .clamp(0, size - 1);
        for (var j = j0; j <= j1; j++) {
          final z = minZ + (j + 0.5) * cellZ;
          for (var i = i0; i <= i1; i++) {
            final x = minX + (i + 0.5) * cellX;
            final wa = ((bx - x) * (cz - z) - (cx - x) * (bz - z)) / area;
            final wb = ((cx - x) * (az - z) - (ax - x) * (cz - z)) / area;
            final wc = 1 - wa - wb;
            if (wa < 0 || wb < 0 || wc < 0) continue;
            final y = wa * ay + wb * by + wc * cy;
            final at = j * size + i;
            if (!(values[at] >= y)) values[at] = y;
          }
        }
      }
    }
    for (var i = 0; i < values.length; i++) {
      if (values[i].isNaN) values[i] = small[i];
    }
    return TileHeights._(
      minX,
      minZ,
      cellX,
      cellZ,
      size,
      size,
      values,
      low,
      high,
    );
  }

  /// The corner of the grid with the lowest `x` and `z`.
  final double minX, minZ;

  /// The size of a cell.
  final double cellX, cellZ;

  /// The number of cells along `x` and along `z`.
  final int columns, rows;

  /// The height of each cell, row by row from [minZ]; NaN where the models
  /// have nothing.
  final Float32List values;

  /// The lowest and the highest corner of the models.
  final double low, high;

  /// The height at ([x], [z]), or null where the models have nothing.
  double? at(double x, double z) {
    final i = ((x - minX) / cellX).floor();
    final j = ((z - minZ) / cellZ).floor();
    if (i < 0 || j < 0 || i >= columns || j >= rows) return null;
    final value = values[j * columns + i];
    return value.isNaN ? null : value;
  }
}

/// One piece of ground that meshes cover: its outline and the holes in it,
/// each a ring of `x, z` pairs.
class Footprint {
  /// Creates a piece from its [outline] and [holes].
  Footprint(this.outline, [this.holes = const []]);

  /// The rim of the piece.
  final Float64List outline;

  /// The rims of the places inside the outline that the meshes leave open.
  final List<Float64List> holes;
}

/// How low the ground under a set of meshes must lie not to stick out of
/// them: the height of the lowest mesh, cell by cell.
class FloorGrid {
  /// Creates a grid of [columns] by [rows] cells of size [cell], its corner
  /// with the lowest `x` and `z` at ([originX], [originZ]).
  FloorGrid(
    this.originX,
    this.originZ,
    this.cell,
    this.columns,
    this.rows,
    this.heights,
    this.lowest,
  );

  /// The corner of the grid with the lowest `x` and `z`.
  final double originX, originZ;

  /// The size of a cell.
  final double cell;

  /// The number of cells along `x` and along `z`.
  final int columns, rows;

  /// The floor of each cell, row by row from [originZ]; NaN where there is
  /// no mesh.
  final Float32List heights;

  /// The lowest floor of all.
  final double lowest;

  /// The floor at ([x], [z]): that of the cell there, of a cell close by
  /// when it has none, and else [lowest].
  double at(double x, double z) {
    return floorAt(
      heights,
      columns,
      rows,
      ((x - originX) / cell).floor(),
      ((z - originZ) / cell).floor(),
      lowest,
    );
  }
}

/// The floor of the cell in column [i] of row [j] in [heights], a grid of
/// [columns] by [rows] cells with NaN where there is no floor: that of the
/// cell itself, of the lowest one close by when it has none, and else
/// [lowest].
double floorAt(
  Float32List heights,
  int columns,
  int rows,
  int i,
  int j,
  double lowest,
) {
  if (i >= 0 && j >= 0 && i < columns && j < rows) {
    final value = heights[j * columns + i];
    if (!value.isNaN) return value;
  }
  for (var reach = 1; reach <= 3; reach++) {
    var best = double.infinity;
    for (var dj = -reach; dj <= reach; dj++) {
      for (var di = -reach; di <= reach; di++) {
        final ni = i + di, nj = j + dj;
        if (ni < 0 || nj < 0 || ni >= columns || nj >= rows) continue;
        final value = heights[nj * columns + ni];
        if (value < best) best = value;
      }
    }
    if (best.isFinite) return best;
  }
  return lowest;
}

/// The ground under a set of meshes: its pieces and the floor under them.
class GroundCover {
  /// Creates the description of a ground.
  GroundCover(this.pieces, this.floor);

  /// The separate pieces of ground, largest first.
  final List<Footprint> pieces;

  /// How low the ground has to lie under the meshes, or null when there are
  /// none.
  final FloorGrid? floor;
}

/// The outlines of the ground that [meshes] cover; see [groundCover].
List<Footprint> footprintOutlines(
  List<SurfaceMesh> meshes, {
  int resolution = 256,
  double minCell = 0.05,
  double inset = 0,
  int maxRings = 8,
}) => groundCover(
  meshes,
  resolution: resolution,
  minCell: minCell,
  inset: inset,
  maxRings: maxRings,
).pieces;

/// The ground that [meshes] cover: one [Footprint] per separate piece,
/// largest first, at most [maxRings].
///
/// The ground is divided into cells, about [resolution] along its longer
/// side and never smaller than [minCell]. Gaps of a cell or two are closed,
/// then the area is drawn in by [inset] (a distance; negative to let it
/// out), and by one cell when [inset] is 0, so that what is cut away along
/// the outline still reaches a little under the rim of the meshes. Holes
/// stay holes, so that what lies under them is kept, unless they are only a
/// few cells large.
///
/// The floor is [floorMargin] under the lowest mesh of each cell and of
/// the cells around it.
GroundCover groundCover(
  List<SurfaceMesh> meshes, {
  int resolution = 256,
  double minCell = 0.05,
  double inset = 0,
  int maxRings = 8,
  double floorMargin = 0,
}) {
  var minX = double.infinity, maxX = double.negativeInfinity;
  var minZ = double.infinity, maxZ = double.negativeInfinity;
  for (final mesh in meshes) {
    if (mesh.triangles == 0) continue;
    for (var i = 0; i < mesh.xs.length; i++) {
      final x = mesh.xs[i], z = mesh.zs[i];
      if (!x.isFinite || !z.isFinite) continue;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
    }
  }
  if (!minX.isFinite) return GroundCover(const [], null);
  final extent = math.max(maxX - minX, maxZ - minZ);
  final cell = math.max(extent / resolution, minCell);
  // How many cells the area is drawn in (or, negative, let out) at the end.
  final int steps = inset == 0 ? 1 : (inset / cell).round().clamp(-64, 64);
  // Empty cells all around, so that the outside is one piece and the area
  // has room to be let out.
  final int margin = 2 + math.max(0, -steps);
  final columns = ((maxX - minX) / cell).ceil() + 1 + margin * 2;
  final rows = ((maxZ - minZ) / cell).ceil() + 1 + margin * 2;
  if (columns * rows > 4 << 20) return GroundCover(const [], null);
  final originX = minX - margin * cell, originZ = minZ - margin * cell;
  var filled = Uint8List(columns * rows);
  // The lowest mesh over each cell.
  final low = Float32List(columns * rows)
    ..fillRange(0, columns * rows, double.nan);
  void lower(int at, double y) {
    if (!(low[at] <= y)) low[at] = y;
  }

  int column(double x) => ((x - originX) / cell).floor().clamp(0, columns - 1);
  int row(double z) => ((z - originZ) / cell).floor().clamp(0, rows - 1);

  for (final mesh in meshes) {
    final xs = mesh.xs, ys = mesh.ys, zs = mesh.zs;
    for (var t = 0; t < mesh.triangles; t++) {
      final a = mesh.corner(t, 0), b = mesh.corner(t, 1);
      final c = mesh.corner(t, 2);
      final ax = xs[a], az = zs[a], bx = xs[b], bz = zs[b];
      final cx = xs[c], cz = zs[c];
      final ay = ys[a], by = ys[b], cy = ys[c];
      if (!(ax + bx + cx + az + bz + cz + ay + by + cy).isFinite) continue;
      final area = (bx - ax) * (cz - az) - (cx - ax) * (bz - az);
      // A wall seen from above covers no ground.
      if (area.abs() < cell * cell * 1e-3) continue;
      for (final (x, y, z) in [(ax, ay, az), (bx, by, bz), (cx, cy, cz)]) {
        final at = row(z) * columns + column(x);
        filled[at] = 1;
        lower(at, y);
      }
      final i0 = column(math.min(ax, math.min(bx, cx)));
      final i1 = column(math.max(ax, math.max(bx, cx)));
      final j0 = row(math.min(az, math.min(bz, cz)));
      final j1 = row(math.max(az, math.max(bz, cz)));
      for (var j = j0; j <= j1; j++) {
        final z = originZ + (j + 0.5) * cell;
        for (var i = i0; i <= i1; i++) {
          final x = originX + (i + 0.5) * cell;
          final wa = ((bx - x) * (cz - z) - (cx - x) * (bz - z)) / area;
          final wb = ((cx - x) * (az - z) - (ax - x) * (cz - z)) / area;
          if (wa < 0 || wb < 0 || wa + wb > 1) continue;
          filled[j * columns + i] = 1;
          lower(j * columns + i, wa * ay + wb * by + (1 - wa - wb) * cy);
        }
      }
    }
  }

  // The floor: under the lowest mesh of a cell and of the cells around it,
  // so that a step in the meshes is safe on both sides.
  final floors = Float32List(columns * rows);
  var lowest = double.infinity;
  for (var j = 0; j < rows; j++) {
    for (var i = 0; i < columns; i++) {
      var best = double.infinity;
      for (var dj = -1; dj <= 1; dj++) {
        for (var di = -1; di <= 1; di++) {
          final ni = i + di, nj = j + dj;
          if (ni < 0 || nj < 0 || ni >= columns || nj >= rows) continue;
          final value = low[nj * columns + ni];
          if (value < best) best = value;
        }
      }
      final floor = best.isFinite ? best - floorMargin : double.nan;
      floors[j * columns + i] = floor;
      if (floor < lowest) lowest = floor;
    }
  }
  final floor = lowest.isFinite
      ? FloorGrid(originX, originZ, cell, columns, rows, floors, lowest)
      : null;

  /// Every cell that has, or (with [grow] false) lacks, a neighbor of the
  /// other kind changes sides.
  Uint8List morph(Uint8List from, {required bool grow}) {
    final to = Uint8List.fromList(from);
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < columns; i++) {
        final at = j * columns + i;
        if ((from[at] == 1) == grow) continue;
        var touches = false;
        for (var dj = -1; dj <= 1 && !touches; dj++) {
          for (var di = -1; di <= 1; di++) {
            final ni = i + di, nj = j + dj;
            final other = ni < 0 || nj < 0 || ni >= columns || nj >= rows
                ? 0
                : from[nj * columns + ni];
            if ((other == 1) == grow) {
              touches = true;
              break;
            }
          }
        }
        if (touches) to[at] = grow ? 1 : 0;
      }
    }
    return to;
  }

  // Close gaps of a cell or two.
  filled = morph(morph(filled, grow: true), grow: false);

  for (var i = 0; i < steps.abs(); i++) {
    filled = morph(filled, grow: steps < 0);
  }

  final pieces = outlinesOfCells(
    filled,
    columns,
    rows,
    originX: originX,
    originZ: originZ,
    cell: cell,
    maxPieces: maxRings,
  );
  return GroundCover(pieces, floor);
}

/// The outlines of the cells that are 1 in [filled], a grid of [columns] by
/// [rows] cells of size [cell] whose corner with the lowest `x` and `z` is at
/// ([originX], [originZ]): one [Footprint] for each separate piece, largest
/// first, at most [maxPieces]. Holes of a few cells are closed.
List<Footprint> outlinesOfCells(
  Uint8List filled,
  int columns,
  int rows, {
  required double originX,
  required double originZ,
  required double cell,
  int maxPieces = 8,
}) {
  // The edges between a filled cell and an empty one, each going around
  // its filled cell counterclockwise, by the grid corner they start at.
  final stride = columns + 1;
  final edges = <int, List<int>>{};
  void edge(int fromI, int fromJ, int toI, int toJ) =>
      (edges[fromJ * stride + fromI] ??= []).add(toJ * stride + toI);
  bool isFilled(int i, int j) =>
      i >= 0 &&
      j >= 0 &&
      i < columns &&
      j < rows &&
      filled[j * columns + i] == 1;
  for (var j = 0; j < rows; j++) {
    for (var i = 0; i < columns; i++) {
      if (filled[j * columns + i] == 0) continue;
      if (!isFilled(i, j - 1)) edge(i, j, i + 1, j);
      if (!isFilled(i + 1, j)) edge(i + 1, j, i + 1, j + 1);
      if (!isFilled(i, j + 1)) edge(i + 1, j + 1, i, j + 1);
      if (!isFilled(i - 1, j)) edge(i, j + 1, i, j);
    }
  }

  // Holes smaller than this many cells are not worth keeping.
  const smallestHole = 36.0;
  final outlines = <(double, Float64List)>[];
  final holes = <Float64List>[];
  while (edges.isNotEmpty) {
    final start = edges.keys.first;
    final corners = <int>[start];
    var at = start;
    while (true) {
      final next = edges[at];
      if (next == null) break;
      final to = next.removeLast();
      if (next.isEmpty) edges.remove(at);
      if (to == start) break;
      corners.add(to);
      at = to;
    }
    if (corners.length < 4) continue;
    final points = Float64List(corners.length * 2);
    for (var i = 0; i < corners.length; i++) {
      points[i * 2] = (corners[i] % stride).toDouble();
      points[i * 2 + 1] = (corners[i] ~/ stride).toDouble();
    }
    // Counterclockwise rings go around a piece, clockwise ones around a
    // hole in one.
    final area = _ringArea(points);
    if (area < 4 && area > -smallestHole) continue;
    final simple = simplifyRing(points, 0.75);
    if (simple.length < 6) continue;
    for (var i = 0; i < simple.length; i += 2) {
      simple[i] = originX + simple[i] * cell;
      simple[i + 1] = originZ + simple[i + 1] * cell;
    }
    if (area > 0) {
      outlines.add((area, simple));
    } else {
      holes.add(simple);
    }
  }
  // Every hole belongs to the smallest piece around it.
  outlines.sort((a, b) => a.$1.compareTo(b.$1));
  final pieces = [for (final (_, outline) in outlines) Footprint(outline, [])];
  for (final hole in holes) {
    for (final piece in pieces) {
      if (pointInPolygon(piece.outline, hole[0], hole[1])) {
        piece.holes.add(hole);
        break;
      }
    }
  }
  return pieces.reversed.take(maxPieces).toList();
}

double _ringArea(Float64List ring) {
  var sum = 0.0;
  final n = ring.length ~/ 2;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    sum += ring[j * 2] * ring[i * 2 + 1] - ring[i * 2] * ring[j * 2 + 1];
  }
  return sum / 2;
}

/// A closed ring of `x, y` pairs with the corners left out that lie within
/// [tolerance] of the line between the corners that stay.
Float64List simplifyRing(Float64List ring, double tolerance) {
  final n = ring.length ~/ 2;
  if (n < 4) return Float64List.fromList(ring);
  // Split where the ring is widest, then simplify both halves.
  var far = 0;
  var best = -1.0;
  for (var i = 1; i < n; i++) {
    final dx = ring[i * 2] - ring[0], dy = ring[i * 2 + 1] - ring[1];
    final d = dx * dx + dy * dy;
    if (d > best) {
      best = d;
      far = i;
    }
  }
  final keep = Uint8List(n);
  keep[0] = 1;
  keep[far] = 1;

  void reduce(int first, int last) {
    // The corners between first and last, last may wrap around to 0.
    final stack = <(int, int)>[(first, last)];
    while (stack.isNotEmpty) {
      final (a, b) = stack.removeLast();
      final end = b % n;
      final ax = ring[a * 2], ay = ring[a * 2 + 1];
      final bx = ring[end * 2], by = ring[end * 2 + 1];
      final dx = bx - ax, dy = by - ay;
      final length = math.sqrt(dx * dx + dy * dy);
      var worst = -1.0;
      var at = -1;
      for (var i = a + 1; i < b; i++) {
        final px = ring[i * 2] - ax, py = ring[i * 2 + 1] - ay;
        final d = length == 0
            ? math.sqrt(px * px + py * py)
            : (px * dy - py * dx).abs() / length;
        if (d > worst) {
          worst = d;
          at = i;
        }
      }
      if (at >= 0 && worst > tolerance) {
        keep[at] = 1;
        stack
          ..add((a, at))
          ..add((at, b));
      }
    }
  }

  reduce(0, far);
  reduce(far, n);
  final out = <double>[];
  for (var i = 0; i < n; i++) {
    if (keep[i] == 1) {
      out
        ..add(ring[i * 2])
        ..add(ring[i * 2 + 1]);
    }
  }
  return Float64List.fromList(out);
}
