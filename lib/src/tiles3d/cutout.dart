import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import 'ecef.dart';
import 'tileset.dart';

/// How low the layers below another layer must lie inside one of its
/// cutouts not to stick out of that layer: the height of its lowest model,
/// cell by cell.
@immutable
class MapCutoutFloor {
  /// Creates a floor over a grid of [columns] by [rows] cells of [cell]
  /// Mercator meters, whose corner with the lowest east and north is
  /// ([east], [north]) Mercator meters from the place ([mercatorX],
  /// [mercatorY]) in normalized Mercator. [heights] holds the floor of each
  /// cell in scene units, row by row from the south, NaN for none; [lowest]
  /// is the lowest of them.
  const MapCutoutFloor({
    required this.mercatorX,
    required this.mercatorY,
    required this.east,
    required this.north,
    required this.cell,
    required this.columns,
    required this.rows,
    required this.heights,
    required this.lowest,
  });

  /// The place the grid is laid out around, in normalized Mercator.
  final double mercatorX, mercatorY;

  /// The south-west corner of the grid, in Mercator meters from that place.
  final double east, north;

  /// The size of a cell in Mercator meters.
  final double cell;

  /// The number of cells towards the east and towards the north.
  final int columns, rows;

  /// The floor of each cell in scene units.
  final Float32List heights;

  /// The lowest floor of all.
  final double lowest;

  /// The floor at a place in normalized Mercator, in scene units.
  double at(double x, double y) {
    var dx = x - mercatorX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    final i = ((dx * WebMercator.worldSize - east) / cell).floor();
    final j = ((-(y - mercatorY) * WebMercator.worldSize - north) / cell)
        .floor();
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
}

/// An area of the ground that a layer claims for itself: where a detailed
/// 3D model stands, the coarser model of the layers below must not show.
///
/// With a [floor] the layers below are pressed down under it, so that they
/// neither stick out of the upper layer nor leave a hole to look into
/// beside it. Without one they are cut away.
@immutable
class MapCutout {
  /// Creates a cutout from the corners of its outline, in normalized
  /// Mercator (`x, y` pairs). [holes] are places inside the outline that
  /// are left as they are, each given like the outline.
  MapCutout(this.outline, {this.holes = const [], this.floor})
    : assert(outline.length >= 6 && outline.length.isEven),
      minX = _extreme(outline, 0, math.min),
      maxX = _extreme(outline, 0, math.max),
      minY = _extreme(outline, 1, math.min),
      maxY = _extreme(outline, 1, math.max);

  /// A cutout with the given geographic corners.
  factory MapCutout.fromLatLng(List<LatLng> corners, {MapCutoutFloor? floor}) =>
      MapCutout(
        Float64List.fromList([
          for (final corner in corners) ...[
            WebMercator.xFromLng(corner.longitude),
            WebMercator.yFromLat(corner.latitude),
          ],
        ]),
        floor: floor,
      );

  /// The footprint of a tileset whose root has [volume]: the ground under
  /// its bounding box, region or sphere. [scale] shrinks (below 1) or grows
  /// the footprint around its middle, since bounding volumes are generous.
  factory MapCutout.ofVolume(TileVolume volume, {double scale = 1}) {
    final corners = <(double, double)>[];
    void add(double x, double y, double z) {
      final (lat, lon, _) = Wgs84.toGeodetic(x, y, z);
      corners.add((lat, lon));
    }

    switch (volume) {
      case RegionVolume():
        corners
          ..add((volume.south, volume.west))
          ..add((volume.south, volume.east))
          ..add((volume.north, volume.east))
          ..add((volume.north, volume.west));
      case BoxVolume():
        // The two half axes that lie flattest span the footprint.
        final c = volume.center;
        final length = math.sqrt(c[0] * c[0] + c[1] * c[1] + c[2] * c[2]);
        final up = [c[0] / length, c[1] / length, c[2] / length];
        final axes = [0, 1, 2]
          ..sort(
            (a, b) =>
                _steepness(volume, a, up).compareTo(_steepness(volume, b, up)),
          );
        final u = axes[0] * 3, v = axes[1] * 3;
        for (final (su, sv) in const [(-1, -1), (1, -1), (1, 1), (-1, 1)]) {
          add(
            c[0] + volume.axes[u] * su + volume.axes[v] * sv,
            c[1] + volume.axes[u + 1] * su + volume.axes[v + 1] * sv,
            c[2] + volume.axes[u + 2] * su + volume.axes[v + 2] * sv,
          );
        }
      case SphereVolume():
        final (lat, lon, _) = Wgs84.toGeodetic(volume.x, volume.y, volume.z);
        final dLat = volume.radius / Wgs84.a;
        final dLon = dLat / math.max(math.cos(lat), 0.01);
        for (var i = 0; i < 16; i++) {
          final angle = i * math.pi / 8;
          corners.add((
            lat + math.sin(angle) * dLat,
            lon + math.cos(angle) * dLon,
          ));
        }
    }
    final outline = Float64List(corners.length * 2);
    var cx = 0.0, cy = 0.0;
    for (var i = 0; i < corners.length; i++) {
      final (lat, lon) = corners[i];
      outline[i * 2] = WebMercator.xFromLng(lon * 180 / math.pi);
      outline[i * 2 + 1] = WebMercator.yFromLat(lat * 180 / math.pi);
      cx += outline[i * 2] / corners.length;
      cy += outline[i * 2 + 1] / corners.length;
    }
    if (scale != 1) {
      for (var i = 0; i < corners.length; i++) {
        outline[i * 2] = cx + (outline[i * 2] - cx) * scale;
        outline[i * 2 + 1] = cy + (outline[i * 2 + 1] - cy) * scale;
      }
    }
    return MapCutout(outline);
  }

  /// How far half axis [axis] of [box] points away from level ground.
  static double _steepness(BoxVolume box, int axis, List<double> up) {
    final x = box.axes[axis * 3], y = box.axes[axis * 3 + 1];
    final z = box.axes[axis * 3 + 2];
    final length = math.sqrt(x * x + y * y + z * z);
    if (length == 0) return 1;
    return ((x * up[0] + y * up[1] + z * up[2]) / length).abs();
  }

  static double _extreme(
    Float64List outline,
    int offset,
    double Function(double, double) pick,
  ) {
    var value = outline[offset];
    for (var i = offset + 2; i < outline.length; i += 2) {
      value = pick(value, outline[i]);
    }
    return value;
  }

  /// The corners of the outline in normalized Mercator, `x, y` each.
  final Float64List outline;

  /// The outlines of the places inside [outline] that are not cut out.
  final List<Float64List> holes;

  /// How low the layers below have to lie inside the cutout, or null to
  /// cut them away there.
  final MapCutoutFloor? floor;

  /// The bounds of the outline.
  final double minX, maxX, minY, maxY;

  /// Whether the point ([x], [y]) in normalized Mercator is inside.
  bool contains(double x, double y) {
    if (x < minX || x > maxX || y < minY || y > maxY) return false;
    if (!pointInPolygon(outline, x, y)) return false;
    for (final hole in holes) {
      if (pointInPolygon(hole, x, y)) return false;
    }
    return true;
  }

  /// Whether a circle around ([x], [y]) of [radius] (all in normalized
  /// Mercator) may touch the cutout.
  bool mayTouch(double x, double y, double radius) =>
      x + radius >= minX &&
      x - radius <= maxX &&
      y + radius >= minY &&
      y - radius <= maxY;
}

/// Whether ([x], [y]) lies inside the polygon whose corners are the
/// interleaved coordinates [polygon].
bool pointInPolygon(List<double> polygon, double x, double y) {
  var inside = false;
  final n = polygon.length ~/ 2;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    final xi = polygon[i * 2], yi = polygon[i * 2 + 1];
    final xj = polygon[j * 2], yj = polygon[j * 2 + 1];
    if ((yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

/// A mesh after [cutMesh]: its vertex streams, with the vertices made along
/// the cut appended, and the triangles that are left.
class CutMesh {
  /// Creates a cut mesh.
  CutMesh({
    required this.positions,
    required this.indices,
    this.normals,
    this.texCoords,
    this.texCoords1,
    this.colors,
    this.tangents,
  });

  /// `x, y, z` per vertex.
  final Float32List positions;

  /// Three corners per triangle.
  final Uint32List indices;

  /// The other vertex streams of the mesh, where it has them.
  final Float32List? normals, texCoords, texCoords1, colors, tangents;
}

/// One vertex stream while a mesh is cut: its values so far and how many
/// make up a vertex.
class _Stream {
  _Stream(Float32List data, this.size) : values = data.toList();

  final List<double> values;
  final int size;

  /// Appends the value halfway between vertices [a] and [b].
  void middle(int a, int b) {
    for (var i = 0; i < size; i++) {
      values.add((values[a * size + i] + values[b * size + i]) / 2);
    }
  }
}

bool _segmentsCross(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double dx,
  double dy,
) {
  double side(
    double px,
    double py,
    double qx,
    double qy,
    double rx,
    double ry,
  ) => (qx - px) * (ry - py) - (qy - py) * (rx - px);
  final d1 = side(cx, cy, dx, dy, ax, ay), d2 = side(cx, cy, dx, dy, bx, by);
  final d3 = side(ax, ay, bx, by, cx, cy), d4 = side(ax, ay, bx, by, dx, dy);
  return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0));
}

/// Cuts [polygons] out of a mesh: what lies inside one of them is removed.
///
/// A triangle that crosses the edge of a polygon is divided into four, again
/// and again up to [maxDepth] times, and each small piece is kept or dropped
/// by where its middle lies. So the cut follows the polygon closely even
/// through large triangles, without ever cutting exactly along it.
///
/// [holes], when given, lists for each polygon the places inside it that
/// are kept: rings like the polygons themselves.
///
/// [positions] holds `x, y, z` per vertex and [indices] three corners per
/// triangle (null for a mesh without an index list). The other streams hold
/// 3 ([normals]), 2 ([texCoords], [texCoords1]) and 4 ([colors],
/// [tangents]) values per vertex. [transform] (4x4, column-major) takes the
/// positions to the frame of the polygons, whose corners are `x, z` pairs.
/// Pieces whose longest side is below [minEdge] (in that frame) are not
/// divided further.
///
/// Returns null when nothing is removed.
CutMesh? cutMesh({
  required Float32List positions,
  required Float64List transform,
  required List<Float64List> polygons,
  List<List<Float64List>>? holes,
  List<int>? indices,
  Float32List? normals,
  Float32List? texCoords,
  Float32List? texCoords1,
  Float32List? colors,
  Float32List? tangents,
  int maxDepth = 6,
  double minEdge = 0,
}) {
  if (polygons.isEmpty) return null;
  final position = _Stream(positions, 3);
  final others = <_Stream?>[
    normals == null ? null : _Stream(normals, 3),
    texCoords == null ? null : _Stream(texCoords, 2),
    texCoords1 == null ? null : _Stream(texCoords1, 2),
    colors == null ? null : _Stream(colors, 4),
    tangents == null ? null : _Stream(tangents, 4),
  ];
  final m = transform;
  // Each vertex in the frame of the polygons.
  final xs = <double>[], zs = <double>[];
  void project(int vertex) {
    final px = position.values[vertex * 3];
    final py = position.values[vertex * 3 + 1];
    final pz = position.values[vertex * 3 + 2];
    xs.add(m[0] * px + m[4] * py + m[8] * pz + m[12]);
    zs.add(m[2] * px + m[6] * py + m[10] * pz + m[14]);
  }

  final vertexCount = positions.length ~/ 3;
  for (var v = 0; v < vertexCount; v++) {
    project(v);
  }

  // The bounds of the polygons, to skip most triangles quickly.
  final bounds = <(double, double, double, double)>[];
  for (final polygon in polygons) {
    var minX = double.infinity, maxX = double.negativeInfinity;
    var minZ = double.infinity, maxZ = double.negativeInfinity;
    for (var i = 0; i < polygon.length; i += 2) {
      if (polygon[i] < minX) minX = polygon[i];
      if (polygon[i] > maxX) maxX = polygon[i];
      if (polygon[i + 1] < minZ) minZ = polygon[i + 1];
      if (polygon[i + 1] > maxZ) maxZ = polygon[i + 1];
    }
    bounds.add((minX, maxX, minZ, maxZ));
  }

  List<Float64List> holesOf(int polygon) =>
      holes != null && polygon < holes.length ? holes[polygon] : const [];

  bool inHole(int polygon, double x, double z) {
    for (final hole in holesOf(polygon)) {
      if (pointInPolygon(hole, x, z)) return true;
    }
    return false;
  }

  bool inside(double x, double z) {
    for (var p = 0; p < polygons.length; p++) {
      final (minX, maxX, minZ, maxZ) = bounds[p];
      if (x < minX || x > maxX || z < minZ || z > maxZ) continue;
      if (pointInPolygon(polygons[p], x, z) && !inHole(p, x, z)) return true;
    }
    return false;
  }

  /// 0: clear of every polygon, 1: wholly inside one, 2: on an edge.
  int classify(int a, int b, int c) {
    final ax = xs[a], az = zs[a], bx = xs[b], bz = zs[b];
    final cx = xs[c], cz = zs[c];
    final lowX = ax < bx ? (ax < cx ? ax : cx) : (bx < cx ? bx : cx);
    final highX = ax > bx ? (ax > cx ? ax : cx) : (bx > cx ? bx : cx);
    final lowZ = az < bz ? (az < cz ? az : cz) : (bz < cz ? bz : cz);
    final highZ = az > bz ? (az > cz ? az : cz) : (bz > cz ? bz : cz);
    var result = 0;
    for (var p = 0; p < polygons.length; p++) {
      final (minX, maxX, minZ, maxZ) = bounds[p];
      if (highX < minX || lowX > maxX || highZ < minZ || lowZ > maxZ) continue;
      final polygon = polygons[p];
      final rings = [polygon, ...holesOf(p)];
      for (final ring in rings) {
        final n = ring.length ~/ 2;
        for (var i = 0, j = n - 1; i < n; j = i++) {
          final px = ring[j * 2], pz = ring[j * 2 + 1];
          final qx = ring[i * 2], qz = ring[i * 2 + 1];
          if (_segmentsCross(ax, az, bx, bz, px, pz, qx, qz) ||
              _segmentsCross(bx, bz, cx, cz, px, pz, qx, qz) ||
              _segmentsCross(cx, cz, ax, az, px, pz, qx, qz)) {
            return 2;
          }
        }
      }
      // No edges cross: the triangle is inside the polygon, around it or a
      // hole of it, inside a hole, or beside it all.
      final triangle = [ax, az, bx, bz, cx, cz];
      for (final ring in rings) {
        if (pointInPolygon(triangle, ring[0], ring[1])) return 2;
      }
      // Its middle tells which: a corner may lie right on a rim.
      final mx = (ax + bx + cx) / 3, mz = (az + bz + cz) / 3;
      if (pointInPolygon(polygon, mx, mz) && !inHole(p, mx, mz)) result = 1;
    }
    return result;
  }

  final kept = <int>[];
  var removed = false;

  void visit(int a, int b, int c, int depth) {
    final kind = classify(a, b, c);
    if (kind == 0) {
      kept
        ..add(a)
        ..add(b)
        ..add(c);
      return;
    }
    if (kind == 1) {
      removed = true;
      return;
    }
    double edge(int p, int q) {
      final dx = xs[p] - xs[q], dz = zs[p] - zs[q];
      return dx * dx + dz * dz;
    }

    final ab = edge(a, b), bc = edge(b, c), ca = edge(c, a);
    final longest = ab > bc ? (ab > ca ? ab : ca) : (bc > ca ? bc : ca);
    if (depth >= maxDepth || longest <= minEdge * minEdge) {
      // Small enough: decided by its middle.
      if (inside((xs[a] + xs[b] + xs[c]) / 3, (zs[a] + zs[b] + zs[c]) / 3)) {
        removed = true;
      } else {
        kept
          ..add(a)
          ..add(b)
          ..add(c);
      }
      return;
    }
    int middle(int p, int q) {
      position.middle(p, q);
      for (final stream in others) {
        stream?.middle(p, q);
      }
      project(xs.length);
      return xs.length - 1;
    }

    final mab = middle(a, b), mbc = middle(b, c), mca = middle(c, a);
    visit(a, mab, mca, depth + 1);
    visit(mab, b, mbc, depth + 1);
    visit(mca, mbc, c, depth + 1);
    visit(mab, mbc, mca, depth + 1);
  }

  final triangles = (indices?.length ?? vertexCount) ~/ 3;
  for (var t = 0; t < triangles; t++) {
    visit(
      indices?[t * 3] ?? t * 3,
      indices?[t * 3 + 1] ?? t * 3 + 1,
      indices?[t * 3 + 2] ?? t * 3 + 2,
      0,
    );
  }
  if (!removed) return null;
  Float32List? take(_Stream? stream) =>
      stream == null ? null : Float32List.fromList(stream.values);
  return CutMesh(
    positions: Float32List.fromList(position.values),
    indices: Uint32List.fromList(kept),
    normals: take(others[0]),
    texCoords: take(others[1]),
    texCoords1: take(others[2]),
    colors: take(others[3]),
    tangents: take(others[4]),
  );
}

/// Presses a mesh down inside [polygons]: every corner there that lies
/// above the floor is lowered onto it. Nothing is removed, so the mesh stays
/// closed: seen from above there is no hole, and around the polygons a
/// steep piece leads down to the floor.
///
/// [floors] gives, for each polygon, the height (`y` in the frame of the
/// polygons) that the mesh may reach at a place. Triangles across the rim
/// of a polygon are divided as in [cutMesh], so the way down is short;
/// triangles inside are divided until no side is longer than
/// [maxInsideEdge], so the mesh can follow a floor that is not level. The
/// other arguments are those of [cutMesh].
///
/// Returns null when nothing is lowered.
CutMesh? pressMesh({
  required Float32List positions,
  required Float64List transform,
  required List<Float64List> polygons,
  required List<double Function(double x, double z)> floors,
  List<List<Float64List>>? holes,
  List<int>? indices,
  Float32List? normals,
  Float32List? texCoords,
  Float32List? texCoords1,
  Float32List? colors,
  Float32List? tangents,
  int maxDepth = 6,
  double minEdge = 0,
  double maxInsideEdge = double.infinity,
}) {
  if (polygons.isEmpty) return null;
  final position = _Stream(positions, 3);
  final others = <_Stream?>[
    normals == null ? null : _Stream(normals, 3),
    texCoords == null ? null : _Stream(texCoords, 2),
    texCoords1 == null ? null : _Stream(texCoords1, 2),
    colors == null ? null : _Stream(colors, 4),
    tangents == null ? null : _Stream(tangents, 4),
  ];
  final m = transform;
  final xs = <double>[], ys = <double>[], zs = <double>[];
  void project(int vertex) {
    final px = position.values[vertex * 3];
    final py = position.values[vertex * 3 + 1];
    final pz = position.values[vertex * 3 + 2];
    xs.add(m[0] * px + m[4] * py + m[8] * pz + m[12]);
    ys.add(m[1] * px + m[5] * py + m[9] * pz + m[13]);
    zs.add(m[2] * px + m[6] * py + m[10] * pz + m[14]);
  }

  final vertexCount = positions.length ~/ 3;
  for (var v = 0; v < vertexCount; v++) {
    project(v);
  }

  final bounds = <(double, double, double, double)>[];
  for (final polygon in polygons) {
    var minX = double.infinity, maxX = double.negativeInfinity;
    var minZ = double.infinity, maxZ = double.negativeInfinity;
    for (var i = 0; i < polygon.length; i += 2) {
      if (polygon[i] < minX) minX = polygon[i];
      if (polygon[i] > maxX) maxX = polygon[i];
      if (polygon[i + 1] < minZ) minZ = polygon[i + 1];
      if (polygon[i + 1] > maxZ) maxZ = polygon[i + 1];
    }
    bounds.add((minX, maxX, minZ, maxZ));
  }

  List<Float64List> holesOf(int polygon) =>
      holes != null && polygon < holes.length ? holes[polygon] : const [];

  /// The polygon that holds ([x], [z]), or -1.
  int polygonAt(double x, double z) {
    outer:
    for (var p = 0; p < polygons.length; p++) {
      final (minX, maxX, minZ, maxZ) = bounds[p];
      if (x < minX || x > maxX || z < minZ || z > maxZ) continue;
      if (!pointInPolygon(polygons[p], x, z)) continue;
      for (final hole in holesOf(p)) {
        if (pointInPolygon(hole, x, z)) continue outer;
      }
      return p;
    }
    return -1;
  }

  /// 0: clear of every polygon, 1: wholly inside one, 2: on a rim.
  int classify(int a, int b, int c) {
    final ax = xs[a], az = zs[a], bx = xs[b], bz = zs[b];
    final cx = xs[c], cz = zs[c];
    final lowX = math.min(ax, math.min(bx, cx));
    final highX = math.max(ax, math.max(bx, cx));
    final lowZ = math.min(az, math.min(bz, cz));
    final highZ = math.max(az, math.max(bz, cz));
    final triangle = [ax, az, bx, bz, cx, cz];
    for (var p = 0; p < polygons.length; p++) {
      final (minX, maxX, minZ, maxZ) = bounds[p];
      if (highX < minX || lowX > maxX || highZ < minZ || lowZ > maxZ) continue;
      final rings = [polygons[p], ...holesOf(p)];
      for (final ring in rings) {
        final n = ring.length ~/ 2;
        for (var i = 0, j = n - 1; i < n; j = i++) {
          final px = ring[j * 2], pz = ring[j * 2 + 1];
          final qx = ring[i * 2], qz = ring[i * 2 + 1];
          if (_segmentsCross(ax, az, bx, bz, px, pz, qx, qz) ||
              _segmentsCross(bx, bz, cx, cz, px, pz, qx, qz) ||
              _segmentsCross(cx, cz, ax, az, px, pz, qx, qz)) {
            return 2;
          }
        }
      }
      for (final ring in rings) {
        if (pointInPolygon(triangle, ring[0], ring[1])) return 2;
      }
    }
    return polygonAt((ax + bx + cx) / 3, (az + bz + cz) / 3) >= 0 ? 1 : 0;
  }

  final kept = <int>[];
  void visit(int a, int b, int c, int depth) {
    final kind = classify(a, b, c);
    double edge(int p, int q) {
      final dx = xs[p] - xs[q], dz = zs[p] - zs[q];
      return dx * dx + dz * dz;
    }

    final longest = math.max(edge(a, b), math.max(edge(b, c), edge(c, a)));
    final limit = kind == 2 ? minEdge : maxInsideEdge;
    if (kind == 0 || depth >= maxDepth || longest <= limit * limit) {
      kept
        ..add(a)
        ..add(b)
        ..add(c);
      return;
    }
    int middle(int p, int q) {
      position.middle(p, q);
      for (final stream in others) {
        stream?.middle(p, q);
      }
      project(xs.length);
      return xs.length - 1;
    }

    final mab = middle(a, b), mbc = middle(b, c), mca = middle(c, a);
    visit(a, mab, mca, depth + 1);
    visit(mab, b, mbc, depth + 1);
    visit(mca, mbc, c, depth + 1);
    visit(mab, mbc, mca, depth + 1);
  }

  final triangles = (indices?.length ?? vertexCount) ~/ 3;
  for (var t = 0; t < triangles; t++) {
    visit(
      indices?[t * 3] ?? t * 3,
      indices?[t * 3 + 1] ?? t * 3 + 1,
      indices?[t * 3 + 2] ?? t * 3 + 2,
      0,
    );
  }

  // One unit down in the frame of the polygons, in the mesh's own
  // coordinates: the middle column of the inverse of the transform.
  final det =
      m[0] * (m[5] * m[10] - m[9] * m[6]) -
      m[4] * (m[1] * m[10] - m[9] * m[2]) +
      m[8] * (m[1] * m[6] - m[5] * m[2]);
  if (det == 0) return null;
  final upX = (m[8] * m[6] - m[4] * m[10]) / det;
  final upY = (m[0] * m[10] - m[8] * m[2]) / det;
  final upZ = (m[4] * m[2] - m[0] * m[6]) / det;

  var lowered = false;
  final used = Uint8List(xs.length);
  for (final vertex in kept) {
    used[vertex] = 1;
  }
  for (var v = 0; v < xs.length; v++) {
    if (used[v] == 0) continue;
    final p = polygonAt(xs[v], zs[v]);
    if (p < 0) continue;
    final by = floors[p](xs[v], zs[v]) - ys[v];
    if (!(by < 0)) continue;
    position.values[v * 3] += upX * by;
    position.values[v * 3 + 1] += upY * by;
    position.values[v * 3 + 2] += upZ * by;
    lowered = true;
  }
  if (!lowered) return null;
  Float32List? take(_Stream? stream) =>
      stream == null ? null : Float32List.fromList(stream.values);
  return CutMesh(
    positions: Float32List.fromList(position.values),
    indices: Uint32List.fromList(kept),
    normals: take(others[0]),
    texCoords: take(others[1]),
    texCoords1: take(others[2]),
    colors: take(others[3]),
    tangents: take(others[4]),
  );
}
