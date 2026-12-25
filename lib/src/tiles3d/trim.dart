import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

/// The vertex streams of a mesh and its triangles, as numbers that can go to
/// another isolate.
class MeshArrays {
  /// Creates a mesh.
  MeshArrays({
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

  /// The other vertex streams of the mesh, where it has them: 3 values per
  /// vertex for [normals], 2 for [texCoords] and [texCoords1], 4 for [colors]
  /// and [tangents].
  final Float32List? normals, texCoords, texCoords1, colors, tangents;
}

/// One vertex stream while a mesh is cut: its values so far and how many
/// make up a vertex.
class _Stream {
  _Stream(this._values, this.size) : _length = _values.length;

  // The mesh's own values until the first vertex is added: most meshes are
  // looked at and left alone.
  Float32List _values;
  int _length;
  final int size;

  /// Appends the value halfway between vertices [a] and [b].
  void middle(int a, int b) {
    if (_length + size > _values.length) {
      _values = Float32List(_length + _length ~/ 2 + 64 * size)
        ..setRange(0, _length, _values);
    }
    final from = a * size, to = b * size;
    for (var i = 0; i < size; i++) {
      _values[_length++] = (_values[from + i] + _values[to + i]) / 2;
    }
  }

  /// The values, without room to grow.
  Float32List take() => _values.length == _length
      ? _values
      : Float32List.fromList(Float32List.sublistView(_values, 0, _length));
}

/// Whether the lines from A to B and from C to D cross.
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
  final d1 = (dx - cx) * (ay - cy) - (dy - cy) * (ax - cx);
  final d2 = (dx - cx) * (by - cy) - (dy - cy) * (bx - cx);
  if ((d1 > 0) == (d2 > 0)) return false;
  final d3 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
  final d4 = (bx - ax) * (dy - ay) - (by - ay) * (dx - ax);
  return (d3 > 0) != (d4 > 0);
}

/// Where a triangle lies among the polygons of a [_DividedMesh].
enum _Place { clear, inside, rim }

/// A polygon with holes whose edges are sorted into rows along `z`, so that
/// a place or a triangle is compared with the few edges beside it.
class _Area {
  _Area(Float64List outline, List<Float64List> holes) {
    final rings = [outline, ...holes];
    var edges = 0;
    for (final ring in rings) {
      edges += ring.length ~/ 2;
    }
    _x0 = Float64List(edges);
    _z0 = Float64List(edges);
    _x1 = Float64List(edges);
    _z1 = Float64List(edges);
    _ring = Int32List(edges);
    var at = 0;
    for (final (r, ring) in rings.indexed) {
      final n = ring.length ~/ 2;
      if (n > 0) _starts.add((ring[0], ring[1]));
      for (var i = 0, j = n - 1; i < n; j = i++) {
        _x0[at] = ring[j * 2];
        _z0[at] = ring[j * 2 + 1];
        _x1[at] = ring[i * 2];
        _z1[at] = ring[i * 2 + 1];
        _ring[at++] = r;
      }
    }
    for (var i = 0; i < outline.length; i += 2) {
      minX = math.min(minX, outline[i]);
      maxX = math.max(maxX, outline[i]);
      minZ = math.min(minZ, outline[i + 1]);
      maxZ = math.max(maxZ, outline[i + 1]);
    }
    _rows = (edges ~/ 2).clamp(1, 512);
    final height = maxZ - minZ;
    _scale = height > 0 ? _rows / height : 0;
    // The edges of each row, those of one ring after those of another.
    final counts = Int32List(_rows + 1);
    for (var e = 0; e < edges; e++) {
      for (var r = _low(e); r <= _high(e); r++) {
        counts[r + 1]++;
      }
    }
    for (var r = 0; r < _rows; r++) {
      counts[r + 1] += counts[r];
    }
    _rowStart = counts;
    _rowEdges = Int32List(counts[_rows]);
    final next = Int32List.fromList(counts);
    for (var e = 0; e < edges; e++) {
      for (var r = _low(e); r <= _high(e); r++) {
        _rowEdges[next[r]++] = e;
      }
    }
  }

  /// The bounds of the outline.
  double minX = double.infinity, maxX = double.negativeInfinity;
  double minZ = double.infinity, maxZ = double.negativeInfinity;

  late final Float64List _x0, _z0, _x1, _z1;
  // The ring each edge is of: 0 for the outline, then the holes.
  late final Int32List _ring;
  final _starts = <(double, double)>[];
  late final int _rows;
  late final double _scale;
  late final Int32List _rowStart, _rowEdges;

  int _row(double z) {
    final row = (z - minZ) * _scale;
    return row <= 0 ? 0 : (row >= _rows ? _rows - 1 : row.toInt());
  }

  int _low(int edge) => _row(math.min(_z0[edge], _z1[edge]));
  int _high(int edge) => _row(math.max(_z0[edge], _z1[edge]));

  /// Whether ([x], [z]) is in the outline and in none of the holes.
  bool contains(double x, double z) {
    // Not the other way around: a broken corner (NaN) is nowhere.
    if (!(x >= minX && x <= maxX && z >= minZ && z <= maxZ)) return false;
    final row = _row(z);
    var ring = 0;
    var inside = false;
    for (var i = _rowStart[row]; i < _rowStart[row + 1]; i++) {
      final e = _rowEdges[i];
      if (_ring[e] != ring) {
        // Not in the outline, or in the hole that ends here.
        if (inside != (ring == 0)) return false;
        ring = _ring[e];
        inside = false;
      }
      final z0 = _z0[e], z1 = _z1[e];
      if ((z1 > z) != (z0 > z) &&
          x < (_x0[e] - _x1[e]) * (z - z1) / (z0 - z1) + _x1[e]) {
        inside = !inside;
      }
    }
    return inside == (ring == 0);
  }

  /// Whether a rim goes through the triangle A, B, C with the given bounds,
  /// or lies in it.
  bool hasRimIn(
    double ax,
    double az,
    double bx,
    double bz,
    double cx,
    double cz,
    double lowX,
    double highX,
    double lowZ,
    double highZ,
  ) {
    final last = _row(highZ);
    for (var row = _row(lowZ); row <= last; row++) {
      for (var i = _rowStart[row]; i < _rowStart[row + 1]; i++) {
        final e = _rowEdges[i];
        final px = _x0[e], pz = _z0[e], qx = _x1[e], qz = _z1[e];
        if (px < lowX && qx < lowX || px > highX && qx > highX) continue;
        if (pz < lowZ && qz < lowZ || pz > highZ && qz > highZ) continue;
        if (_segmentsCross(ax, az, bx, bz, px, pz, qx, qz) ||
            _segmentsCross(bx, bz, cx, cz, px, pz, qx, qz) ||
            _segmentsCross(cx, cz, ax, az, px, pz, qx, qz)) {
          return true;
        }
      }
    }
    // No edges cross: the triangle is inside the polygon, around it or a
    // hole of it, inside a hole, or beside it all.
    for (final (x, z) in _starts) {
      if (x < lowX || x > highX || z < lowZ || z > highZ) continue;
      var inside = false;
      if ((az > z) != (cz > z) && x < (cx - ax) * (z - az) / (cz - az) + ax) {
        inside = !inside;
      }
      if ((bz > z) != (az > z) && x < (ax - bx) * (z - bz) / (az - bz) + bx) {
        inside = !inside;
      }
      if ((cz > z) != (bz > z) && x < (bx - cx) * (z - cz) / (bz - cz) + cx) {
        inside = !inside;
      }
      if (inside) return true;
    }
    return false;
  }
}

/// A mesh whose triangles are divided along the rims of polygons, for
/// [cutMesh] and [pressMesh].
class _DividedMesh {
  _DividedMesh({
    required Float32List positions,
    required this.transform,
    required List<Float64List> polygons,
    required List<List<Float64List>>? holes,
    required this.indices,
    required Float32List? normals,
    required Float32List? texCoords,
    required Float32List? texCoords1,
    required Float32List? colors,
    required Float32List? tangents,
    required this.maxDepth,
  }) : vertexCount = positions.length ~/ 3,
       count = positions.length ~/ 3,
       position = _Stream(positions, 3),
       others = [
         normals == null ? null : _Stream(normals, 3),
         texCoords == null ? null : _Stream(texCoords, 2),
         texCoords1 == null ? null : _Stream(texCoords1, 2),
         colors == null ? null : _Stream(colors, 4),
         tangents == null ? null : _Stream(tangents, 4),
       ],
       xs = Float64List(positions.length ~/ 3),
       ys = Float64List(positions.length ~/ 3),
       zs = Float64List(positions.length ~/ 3),
       _same = Int32List(positions.length ~/ 3)
         ..fillRange(0, positions.length ~/ 3, -1),
       _from = Int32List(positions.length ~/ 3),
       _to = Int32List(positions.length ~/ 3),
       areas = [
         for (final (i, polygon) in polygons.indexed)
           _Area(
             polygon,
             holes != null && i < holes.length ? holes[i] : const [],
           ),
       ] {
    for (var v = 0; v < vertexCount; v++) {
      _project(v, positions);
    }
  }

  final Float64List transform;
  final List<_Area> areas;
  final List<int>? indices;
  final int maxDepth;

  /// The number of vertices before any triangle was divided.
  final int vertexCount;

  /// The number of vertices now.
  int count;

  final _Stream position;
  final List<_Stream?> others;

  /// Each vertex in the frame of the polygons.
  Float64List xs, ys, zs;

  // One vertex for all at the same place: at the seams of a texture every
  // side has its own. For the vertices of the mesh -1 until it is asked for.
  Int32List _same;
  // The ends of the edge that a new vertex is the middle of.
  Int32List _from, _to;
  // The middle of every edge that was divided, and the vertices of the mesh
  // by their place.
  final _middles = HashMap<int, int>();
  final _places = HashMap<(double, double, double), int>();

  /// The triangles that are left, three vertices each: the first
  /// [keptLength] numbers.
  Uint32List kept = Uint32List(0);
  int keptLength = 0;

  void _project(int vertex, Float32List positions) {
    final m = transform;
    final px = positions[vertex * 3];
    final py = positions[vertex * 3 + 1];
    final pz = positions[vertex * 3 + 2];
    xs[vertex] = m[0] * px + m[4] * py + m[8] * pz + m[12];
    ys[vertex] = m[1] * px + m[5] * py + m[9] * pz + m[13];
    zs[vertex] = m[2] * px + m[6] * py + m[10] * pz + m[14];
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
    return areas.any(
      (area) =>
          highX >= area.minX &&
          lowX <= area.maxX &&
          highZ >= area.minZ &&
          lowZ <= area.maxZ,
    );
  }

  /// The polygon that holds ([x], [z]), or -1.
  int polygonAt(double x, double z) {
    for (var p = 0; p < areas.length; p++) {
      if (areas[p].contains(x, z)) return p;
    }
    return -1;
  }

  /// Whether the middle of a triangle lies in a polygon.
  bool _middleInside(int a, int b, int c) =>
      polygonAt((xs[a] + xs[b] + xs[c]) / 3, (zs[a] + zs[b] + zs[c]) / 3) >= 0;

  _Place _placeOf(int a, int b, int c) {
    final ax = xs[a], az = zs[a], bx = xs[b], bz = zs[b];
    final cx = xs[c], cz = zs[c];
    // A triangle with a broken corner is nowhere.
    if (!(ax + az + bx + bz + cx + cz).isFinite) return _Place.clear;
    final lowX = ax < bx ? (ax < cx ? ax : cx) : (bx < cx ? bx : cx);
    final highX = ax > bx ? (ax > cx ? ax : cx) : (bx > cx ? bx : cx);
    final lowZ = az < bz ? (az < cz ? az : cz) : (bz < cz ? bz : cz);
    final highZ = az > bz ? (az > cz ? az : cz) : (bz > cz ? bz : cz);
    var near = false;
    for (final area in areas) {
      if (highX < area.minX ||
          lowX > area.maxX ||
          highZ < area.minZ ||
          lowZ > area.maxZ) {
        continue;
      }
      near = true;
      if (area.hasRimIn(ax, az, bx, bz, cx, cz, lowX, highX, lowZ, highZ)) {
        return _Place.rim;
      }
    }
    // Its middle tells which: a corner may lie right on a rim.
    return near && _middleInside(a, b, c) ? _Place.inside : _Place.clear;
  }

  int _sameAs(int vertex) {
    final known = _same[vertex];
    if (known >= 0) return known;
    return _same[vertex] = _places.putIfAbsent((
      xs[vertex],
      ys[vertex],
      zs[vertex],
    ), () => vertex);
  }

  /// The edge between two places as one number, which the web has exactly.
  int _edgeOf(int p, int q) {
    final a = _sameAs(p), b = _sameAs(q);
    return a < b ? a * 0x4000000 + b : b * 0x4000000 + a;
  }

  int _middle(int p, int q) {
    final edge = _edgeOf(p, q);
    final known = _middles[edge];
    if (known != null &&
        (_from[known] == p && _to[known] == q ||
            _from[known] == q && _to[known] == p)) {
      return known;
    }
    position.middle(p, q);
    for (final stream in others) {
      stream?.middle(p, q);
    }
    if (count == xs.length) {
      Float64List grown(Float64List from) =>
          Float64List(count + count ~/ 2 + 64)..setRange(0, count, from);
      xs = grown(xs);
      ys = grown(ys);
      zs = grown(zs);
      Int32List longer(Int32List from) =>
          Int32List(xs.length)..setRange(0, count, from);
      _same = longer(_same);
      _from = longer(_from);
      _to = longer(_to);
    }
    // The middle of an edge stays the middle in the frame of the polygons.
    xs[count] = (xs[p] + xs[q]) / 2;
    ys[count] = (ys[p] + ys[q]) / 2;
    zs[count] = (zs[p] + zs[q]) / 2;
    _from[count] = p;
    _to[count] = q;
    _same[count] = known ?? (_middles[edge] = count);
    return count++;
  }

  /// How far each vertex has to go down to be at most at the height that
  /// [floorAt] gives, so that the mesh does not tear.
  ///
  /// A triangle may be divided and the one beside it not. The new vertices
  /// on the side between them then go down with that side, not by the floor
  /// at their own place.
  Float64List drops(double Function(int vertex) floorAt) {
    // The middles of edges that a triangle has as a whole.
    final isOnSide = Uint8List(count);
    void note(int p, int q) {
      if (_same[p] < 0 || _same[q] < 0) return;
      final middle = _middles[_edgeOf(p, q)];
      if (middle != null) isOnSide[middle] = 1;
    }

    final isUsed = Uint8List(count);
    for (var i = 0; i < keptLength; i += 3) {
      final a = kept[i], b = kept[i + 1], c = kept[i + 2];
      isUsed[a] = isUsed[b] = isUsed[c] = 1;
      if (_middles.isEmpty) continue;
      note(a, b);
      note(b, c);
      note(c, a);
    }
    final drops = Float64List(count);
    // The ends of an edge come before its middle.
    for (var v = 0; v < count; v++) {
      if (v >= vertexCount && isOnSide[_same[v]] == 1) {
        drops[v] = (drops[_from[v]] + drops[_to[v]]) / 2;
        if (_same[v] == v) {
          note(_from[v], v);
          note(v, _to[v]);
        }
      } else if (isUsed[v] == 1) {
        final drop = ys[v] - floorAt(v);
        if (drop > 0) drops[v] = drop;
      }
    }
    return drops;
  }

  void _keep(int a, int b, int c) {
    if (keptLength + 3 > kept.length) {
      kept = Uint32List(keptLength + keptLength ~/ 2 + 192)
        ..setRange(0, keptLength, kept);
    }
    kept[keptLength++] = a;
    kept[keptLength++] = b;
    kept[keptLength++] = c;
  }

  double _edge(int p, int q) {
    final dx = xs[p] - xs[q], dz = zs[p] - zs[q];
    return dx * dx + dz * dz;
  }

  /// Fills [kept]: divides every triangle until [isDone] says that a piece
  /// at a place, with a longest side of the given square, is small enough,
  /// or it was divided [maxDepth] times. Of such pieces those are kept for
  /// which [keep] holds; what is clear of the polygons always is.
  void divide({
    required bool Function(_Place place, double longestSquared) isDone,
    required bool Function(_Place place, int a, int b, int c) keep,
  }) {
    void visit(int a, int b, int c, int depth) {
      final place = _placeOf(a, b, c);
      if (place == _Place.clear) {
        _keep(a, b, c);
        return;
      }
      if (depth >= maxDepth ||
          isDone(
            place,
            math.max(_edge(a, b), math.max(_edge(b, c), _edge(c, a))),
          )) {
        if (keep(place, a, b, c)) _keep(a, b, c);
        return;
      }
      final mab = _middle(a, b), mbc = _middle(b, c), mca = _middle(c, a);
      visit(a, mab, mca, depth + 1);
      visit(mab, b, mbc, depth + 1);
      visit(mca, mbc, c, depth + 1);
      visit(mab, mbc, mca, depth + 1);
    }

    final triangles = (indices?.length ?? vertexCount) ~/ 3;
    kept = Uint32List(triangles * 3);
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
  MeshArrays take() => MeshArrays(
    positions: position.take(),
    indices: kept.length == keptLength
        ? kept
        : Uint32List.fromList(Uint32List.sublistView(kept, 0, keptLength)),
    normals: others[0]?.take(),
    texCoords: others[1]?.take(),
    texCoords1: others[2]?.take(),
    colors: others[3]?.take(),
    tangents: others[4]?.take(),
  );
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
MeshArrays? cutMesh({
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
MeshArrays? pressMesh({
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

  // The mesh that was given stays as it is.
  final position = Float32List.fromList(mesh.position.take());
  mesh.position._values = position;
  var lowered = false;
  final xs = mesh.xs, zs = mesh.zs;
  final drops = mesh.drops((v) {
    final p = mesh.polygonAt(xs[v], zs[v]);
    return p < 0 ? double.infinity : floors[p](xs[v], zs[v]);
  });
  for (var v = 0; v < mesh.count; v++) {
    final drop = drops[v];
    if (drop == 0) continue;
    position[v * 3] -= upX * drop;
    position[v * 3 + 1] -= upY * drop;
    position[v * 3 + 2] -= upZ * drop;
    lowered = true;
  }
  return lowered ? mesh.take() : null;
}
