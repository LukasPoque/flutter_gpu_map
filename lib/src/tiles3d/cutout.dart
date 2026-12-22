import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../geometry/feature_query.dart' show pointInPolygon;
import 'ecef.dart';
import 'surface.dart';
import 'tileset.dart';

export '../geometry/feature_query.dart' show pointInPolygon;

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
    return floorAt(
      heights,
      columns,
      rows,
      ((dx * WebMercator.worldSize - east) / cell).floor(),
      ((-(y - mercatorY) * WebMercator.worldSize - north) / cell).floor(),
      lowest,
    );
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
        _joined(
          Float64List.fromList([
            for (final corner in corners) ...[
              WebMercator.xFromLng(corner.longitude),
              WebMercator.yFromLat(corner.latitude),
            ],
          ]),
        ),
        floor: floor,
      );

  /// [outline] with every corner in the copy of the world where it is
  /// nearest to the corner before, so that an outline across the antimeridian
  /// is one piece.
  static Float64List _joined(Float64List outline) {
    for (var i = 2; i < outline.length; i += 2) {
      outline[i] += (outline[i - 2] - outline[i]).roundToDouble();
    }
    return outline;
  }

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
    for (var i = 0; i < corners.length; i++) {
      final (lat, lon) = corners[i];
      outline[i * 2] = WebMercator.xFromLng(lon * 180 / math.pi);
      outline[i * 2 + 1] = WebMercator.yFromLat(lat * 180 / math.pi);
    }
    // The edges of a region are in one piece already, and it may be wider
    // than half the world.
    if (volume is! RegionVolume) _joined(outline);
    var cx = 0.0, cy = 0.0;
    for (var i = 0; i < corners.length; i++) {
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

  /// [x] in the copy of the world in which it is nearest to the middle of
  /// the cutout.
  double _near(double x) => x + ((minX + maxX) / 2 - x).roundToDouble();

  /// Whether the point ([x], [y]) in normalized Mercator is inside.
  bool contains(double x, double y) {
    x = _near(x);
    if (x < minX || x > maxX || y < minY || y > maxY) return false;
    if (!pointInPolygon(outline, x, y)) return false;
    for (final hole in holes) {
      if (pointInPolygon(hole, x, y)) return false;
    }
    return true;
  }

  /// Whether a circle around ([x], [y]) of [radius] (all in normalized
  /// Mercator) may touch the cutout.
  bool mayTouch(double x, double y, double radius) {
    x = _near(x);
    return x + radius >= minX &&
        x - radius <= maxX &&
        y + radius >= minY &&
        y - radius <= maxY;
  }

  /// The [outline] and the [holes] in scene units around the place ([x], [y])
  /// in normalized Mercator: `x` east and `z` north of it, also across the
  /// antimeridian.
  ({Float64List outline, List<Float64List> holes}) around(double x, double y) {
    x = _near(x);
    Float64List local(Float64List ring) => Float64List.fromList([
      for (var i = 0; i < ring.length; i += 2) ...[
        (ring[i] - x) * WebMercator.worldSize,
        -(ring[i + 1] - y) * WebMercator.worldSize,
      ],
    ]);
    return (outline: local(outline), holes: [for (final h in holes) local(h)]);
  }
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

/// Where a triangle lies among the polygons of a [_DividedMesh].
enum _Place { clear, inside, rim }

/// A mesh whose triangles are divided along the rims of polygons, for
/// [cutMesh] and [pressMesh].
class _DividedMesh {
  _DividedMesh({
    required Float32List positions,
    required this.transform,
    required this.polygons,
    required this.holes,
    required this.indices,
    required Float32List? normals,
    required Float32List? texCoords,
    required Float32List? texCoords1,
    required Float32List? colors,
    required Float32List? tangents,
    required this.maxDepth,
  }) : vertexCount = positions.length ~/ 3,
       position = _Stream(positions, 3),
       others = [
         normals == null ? null : _Stream(normals, 3),
         texCoords == null ? null : _Stream(texCoords, 2),
         texCoords1 == null ? null : _Stream(texCoords1, 2),
         colors == null ? null : _Stream(colors, 4),
         tangents == null ? null : _Stream(tangents, 4),
       ] {
    for (var v = 0; v < vertexCount; v++) {
      _project(v);
    }
    // The bounds of the polygons, to skip most triangles quickly.
    for (final polygon in polygons) {
      _bounds.add(_boundsOf(polygon));
    }
  }

  final Float64List transform;
  final List<Float64List> polygons;
  final List<List<Float64List>>? holes;
  final List<int>? indices;
  final int maxDepth;

  /// The number of vertices before any triangle was divided.
  final int vertexCount;

  final _Stream position;
  final List<_Stream?> others;

  /// Each vertex in the frame of the polygons.
  final xs = <double>[], ys = <double>[], zs = <double>[];

  /// The triangles that are left, three vertices each.
  final kept = <int>[];

  final _bounds = <(double, double, double, double)>[];

  static (double, double, double, double) _boundsOf(Float64List polygon) {
    var minX = double.infinity, maxX = double.negativeInfinity;
    var minZ = double.infinity, maxZ = double.negativeInfinity;
    for (var i = 0; i < polygon.length; i += 2) {
      if (polygon[i] < minX) minX = polygon[i];
      if (polygon[i] > maxX) maxX = polygon[i];
      if (polygon[i + 1] < minZ) minZ = polygon[i + 1];
      if (polygon[i + 1] > maxZ) maxZ = polygon[i + 1];
    }
    return (minX, maxX, minZ, maxZ);
  }

  void _project(int vertex) {
    final m = transform;
    final px = position.values[vertex * 3];
    final py = position.values[vertex * 3 + 1];
    final pz = position.values[vertex * 3 + 2];
    xs.add(m[0] * px + m[4] * py + m[8] * pz + m[12]);
    ys.add(m[1] * px + m[5] * py + m[9] * pz + m[13]);
    zs.add(m[2] * px + m[6] * py + m[10] * pz + m[14]);
  }

  /// Whether the mesh reaches the bounds of any polygon at all.
  bool get touchesPolygons {
    var lowX = double.infinity, highX = double.negativeInfinity;
    var lowZ = double.infinity, highZ = double.negativeInfinity;
    for (var v = 0; v < vertexCount; v++) {
      final x = xs[v], z = zs[v];
      if (x < lowX) lowX = x;
      if (x > highX) highX = x;
      if (z < lowZ) lowZ = z;
      if (z > highZ) highZ = z;
    }
    return _bounds.any(
      (b) => highX >= b.$1 && lowX <= b.$2 && highZ >= b.$3 && lowZ <= b.$4,
    );
  }

  List<Float64List> _holesOf(int polygon) {
    final holes = this.holes;
    return holes != null && polygon < holes.length ? holes[polygon] : const [];
  }

  /// The polygon that holds ([x], [z]), or -1.
  int polygonAt(double x, double z) {
    outer:
    for (var p = 0; p < polygons.length; p++) {
      final (minX, maxX, minZ, maxZ) = _bounds[p];
      if (x < minX || x > maxX || z < minZ || z > maxZ) continue;
      if (!pointInPolygon(polygons[p], x, z)) continue;
      for (final hole in _holesOf(p)) {
        if (pointInPolygon(hole, x, z)) continue outer;
      }
      return p;
    }
    return -1;
  }

  /// Whether the middle of a triangle lies in a polygon.
  bool _middleInside(int a, int b, int c) =>
      polygonAt((xs[a] + xs[b] + xs[c]) / 3, (zs[a] + zs[b] + zs[c]) / 3) >= 0;

  _Place _placeOf(int a, int b, int c) {
    final ax = xs[a], az = zs[a], bx = xs[b], bz = zs[b];
    final cx = xs[c], cz = zs[c];
    final lowX = ax < bx ? (ax < cx ? ax : cx) : (bx < cx ? bx : cx);
    final highX = ax > bx ? (ax > cx ? ax : cx) : (bx > cx ? bx : cx);
    final lowZ = az < bz ? (az < cz ? az : cz) : (bz < cz ? bz : cz);
    final highZ = az > bz ? (az > cz ? az : cz) : (bz > cz ? bz : cz);
    var near = false;
    for (var p = 0; p < polygons.length; p++) {
      final (minX, maxX, minZ, maxZ) = _bounds[p];
      if (highX < minX || lowX > maxX || highZ < minZ || lowZ > maxZ) continue;
      near = true;
      final rings = [polygons[p], ..._holesOf(p)];
      for (final ring in rings) {
        final n = ring.length ~/ 2;
        for (var i = 0, j = n - 1; i < n; j = i++) {
          final px = ring[j * 2], pz = ring[j * 2 + 1];
          final qx = ring[i * 2], qz = ring[i * 2 + 1];
          if (_segmentsCross(ax, az, bx, bz, px, pz, qx, qz) ||
              _segmentsCross(bx, bz, cx, cz, px, pz, qx, qz) ||
              _segmentsCross(cx, cz, ax, az, px, pz, qx, qz)) {
            return _Place.rim;
          }
        }
      }
      // No edges cross: the triangle is inside the polygon, around it or a
      // hole of it, inside a hole, or beside it all.
      final triangle = [ax, az, bx, bz, cx, cz];
      for (final ring in rings) {
        if (pointInPolygon(triangle, ring[0], ring[1])) return _Place.rim;
      }
    }
    // Its middle tells which: a corner may lie right on a rim.
    return near && _middleInside(a, b, c) ? _Place.inside : _Place.clear;
  }

  /// Fills [kept]: divides every triangle until [isDone] says that a piece
  /// at a place, with a longest side of the given square, is small enough,
  /// or it was divided [maxDepth] times. Of such pieces those are kept for
  /// which [keep] holds; what is clear of the polygons always is.
  void divide({
    required bool Function(_Place place, double longestSquared) isDone,
    required bool Function(_Place place, int a, int b, int c) keep,
  }) {
    double edge(int p, int q) {
      final dx = xs[p] - xs[q], dz = zs[p] - zs[q];
      return dx * dx + dz * dz;
    }

    int middle(int p, int q) {
      position.middle(p, q);
      for (final stream in others) {
        stream?.middle(p, q);
      }
      _project(xs.length);
      return xs.length - 1;
    }

    void visit(int a, int b, int c, int depth) {
      final place = _placeOf(a, b, c);
      if (place == _Place.clear ||
          depth >= maxDepth ||
          isDone(
            place,
            math.max(edge(a, b), math.max(edge(b, c), edge(c, a))),
          )) {
        if (place == _Place.clear || keep(place, a, b, c)) {
          kept
            ..add(a)
            ..add(b)
            ..add(c);
        }
        return;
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
  }

  /// The mesh of the triangles that were kept.
  CutMesh take() {
    Float32List? values(_Stream? stream) =>
        stream == null ? null : Float32List.fromList(stream.values);
    return CutMesh(
      positions: Float32List.fromList(position.values),
      indices: Uint32List.fromList(kept),
      normals: values(others[0]),
      texCoords: values(others[1]),
      texCoords1: values(others[2]),
      colors: values(others[3]),
      tangents: values(others[4]),
    );
  }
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
  final mesh = _DividedMesh(
    positions: positions,
    transform: transform,
    polygons: polygons,
    holes: holes,
    indices: indices,
    normals: normals,
    texCoords: texCoords,
    texCoords1: texCoords1,
    colors: colors,
    tangents: tangents,
    maxDepth: maxDepth,
  );
  if (!mesh.touchesPolygons) return null;
  var removed = false;
  mesh.divide(
    isDone: (place, longestSquared) =>
        place == _Place.inside || longestSquared <= minEdge * minEdge,
    keep: (place, a, b, c) {
      // A small piece on the rim is decided by its middle.
      if (place == _Place.rim && !mesh._middleInside(a, b, c)) return true;
      removed = true;
      return false;
    },
  );
  return removed ? mesh.take() : null;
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
  final mesh = _DividedMesh(
    positions: positions,
    transform: transform,
    polygons: polygons,
    holes: holes,
    indices: indices,
    normals: normals,
    texCoords: texCoords,
    texCoords1: texCoords1,
    colors: colors,
    tangents: tangents,
    maxDepth: maxDepth,
  );
  if (!mesh.touchesPolygons) return null;
  mesh.divide(
    isDone: (place, longestSquared) {
      final limit = place == _Place.rim ? minEdge : maxInsideEdge;
      return longestSquared <= limit * limit;
    },
    keep: (_, _, _, _) => true,
  );

  final m = transform;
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

  final position = mesh.position.values;
  var lowered = false;
  final xs = mesh.xs, ys = mesh.ys, zs = mesh.zs;
  final used = Uint8List(xs.length);
  for (final vertex in mesh.kept) {
    used[vertex] = 1;
  }
  for (var v = 0; v < xs.length; v++) {
    if (used[v] == 0) continue;
    final p = mesh.polygonAt(xs[v], zs[v]);
    if (p < 0) continue;
    final by = floors[p](xs[v], zs[v]) - ys[v];
    if (!(by < 0)) continue;
    position[v * 3] += upX * by;
    position[v * 3 + 1] += upY * by;
    position[v * 3 + 2] += upZ * by;
    lowered = true;
  }
  return lowered ? mesh.take() : null;
}
