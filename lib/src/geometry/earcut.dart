// A Dart port of mapbox/earcut (https://github.com/mapbox/earcut), the
// ear-slicing polygon triangulator used by Mapbox GL and MapLibre.
//
// ISC License
//
// Copyright (c) 2016, Mapbox
//
// Permission to use, copy, modify, and/or distribute this software for any
// purpose with or without fee is hereby granted, provided that the above
// copyright notice and this permission notice appear in all copies.
//
// THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
// WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
// MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
// SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
// WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
// ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR
// IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

import 'dart:math' as math;

/// Triangulates a polygon with holes.
///
/// [data] holds interleaved `x, y` coordinates: the outer ring first, then
/// each hole. [holeIndices] holds the vertex index (not the float index) at
/// which each hole starts. Returns vertex indices, three per triangle.
List<int> earcut(List<double> data, [List<int>? holeIndices]) {
  const dim = 2;
  final hasHoles = holeIndices != null && holeIndices.isNotEmpty;
  final outerLen = hasHoles ? holeIndices[0] * dim : data.length;
  var outerNode = _linkedList(data, 0, outerLen, dim, true);
  final triangles = <int>[];

  if (outerNode == null || identical(outerNode.next, outerNode.prev)) {
    return triangles;
  }

  var minX = 0.0, minY = 0.0, invSize = 0.0;

  if (hasHoles) outerNode = _eliminateHoles(data, holeIndices, outerNode, dim);

  // If the shape is not too simple, use a z-order curve hash later; compute
  // the polygon bounding box for it.
  if (data.length > 80 * dim) {
    minX = data[0];
    minY = data[1];
    var maxX = minX, maxY = minY;
    for (var i = dim; i < outerLen; i += dim) {
      final x = data[i];
      final y = data[i + 1];
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
    }
    // minX, minY and invSize are later used to transform coords into
    // integers for z-order calculation.
    invSize = math.max(maxX - minX, maxY - minY);
    invSize = invSize != 0 ? 32767 / invSize : 0;
  }

  _earcutLinked(outerNode, triangles, dim, minX, minY, invSize, 0);
  return triangles;
}

class _Node {
  _Node(this.i, this.x, this.y);

  // Vertex index in the coordinates array.
  final int i;

  // Vertex coordinates.
  final double x;
  final double y;

  // Previous and next vertex nodes in a polygon ring.
  late _Node prev;
  late _Node next;

  // Z-order curve value.
  int z = 0;

  // Previous and next nodes in z-order.
  _Node? prevZ;
  _Node? nextZ;

  // Indicates whether this is a steiner point.
  bool steiner = false;
}

// Creates a circular doubly linked list from polygon points in the specified
// winding order.
_Node? _linkedList(
  List<double> data,
  int start,
  int end,
  int dim,
  bool clockwise,
) {
  _Node? last;
  if (clockwise == (_signedArea(data, start, end, dim) > 0)) {
    for (var i = start; i < end; i += dim) {
      last = _insertNode(i ~/ dim, data[i], data[i + 1], last);
    }
  } else {
    for (var i = end - dim; i >= start; i -= dim) {
      last = _insertNode(i ~/ dim, data[i], data[i + 1], last);
    }
  }
  if (last != null && _equals(last, last.next)) {
    _removeNode(last);
    last = last.next;
  }
  return last;
}

// Eliminates colinear or duplicate points.
_Node? _filterPoints(_Node? start, [_Node? end]) {
  if (start == null) return start;
  end ??= start;

  var p = start;
  bool again;
  do {
    again = false;
    if (!p.steiner && (_equals(p, p.next) || _area(p.prev, p, p.next) == 0)) {
      _removeNode(p);
      p = end = p.prev;
      if (identical(p, p.next)) break;
      again = true;
    } else {
      p = p.next;
    }
  } while (again || !identical(p, end));

  return end;
}

// Main ear slicing loop which triangulates a polygon (given as a linked list).
void _earcutLinked(
  _Node? ear,
  List<int> triangles,
  int dim,
  double minX,
  double minY,
  double invSize,
  int pass,
) {
  if (ear == null) return;

  // Interlink polygon nodes in z-order.
  if (pass == 0 && invSize != 0) _indexCurve(ear, minX, minY, invSize);

  var stop = ear;

  // Iterate through ears, slicing them one by one.
  while (!identical(ear!.prev, ear.next)) {
    final prev = ear.prev;
    final next = ear.next;

    if (invSize != 0 ? _isEarHashed(ear, minX, minY, invSize) : _isEar(ear)) {
      triangles
        ..add(prev.i)
        ..add(ear.i)
        ..add(next.i);

      _removeNode(ear);

      // Skipping the next vertex leads to less sliver triangles.
      ear = next.next;
      stop = next.next;
      continue;
    }

    ear = next;

    // If we looped through the whole remaining polygon and can't find any
    // more ears.
    if (identical(ear, stop)) {
      if (pass == 0) {
        // Try filtering points and slicing again.
        _earcutLinked(
          _filterPoints(ear),
          triangles,
          dim,
          minX,
          minY,
          invSize,
          1,
        );
      } else if (pass == 1) {
        // If this didn't work, try curing all small self-intersections
        // locally.
        ear = _cureLocalIntersections(_filterPoints(ear)!, triangles);
        _earcutLinked(ear, triangles, dim, minX, minY, invSize, 2);
      } else if (pass == 2) {
        // As a last resort, try splitting the remaining polygon into two.
        _splitEarcut(ear, triangles, dim, minX, minY, invSize);
      }
      break;
    }
  }
}

// Checks whether a polygon node forms a valid ear with adjacent nodes.
bool _isEar(_Node ear) {
  final a = ear.prev, b = ear, c = ear.next;

  if (_area(a, b, c) >= 0) return false; // Reflex, can't be an ear.

  // Now make sure we don't have other points inside the potential ear.
  final ax = a.x, bx = b.x, cx = c.x, ay = a.y, by = b.y, cy = c.y;

  // Triangle bbox.
  final x0 = math.min(ax, math.min(bx, cx));
  final y0 = math.min(ay, math.min(by, cy));
  final x1 = math.max(ax, math.max(bx, cx));
  final y1 = math.max(ay, math.max(by, cy));

  var p = c.next;
  while (!identical(p, a)) {
    if (p.x >= x0 &&
        p.x <= x1 &&
        p.y >= y0 &&
        p.y <= y1 &&
        _pointInTriangleExceptFirst(ax, ay, bx, by, cx, cy, p.x, p.y) &&
        _area(p.prev, p, p.next) >= 0) {
      return false;
    }
    p = p.next;
  }
  return true;
}

bool _isEarHashed(_Node ear, double minX, double minY, double invSize) {
  final a = ear.prev, b = ear, c = ear.next;

  if (_area(a, b, c) >= 0) return false; // Reflex, can't be an ear.

  final ax = a.x, bx = b.x, cx = c.x, ay = a.y, by = b.y, cy = c.y;

  // Triangle bbox.
  final x0 = math.min(ax, math.min(bx, cx));
  final y0 = math.min(ay, math.min(by, cy));
  final x1 = math.max(ax, math.max(bx, cx));
  final y1 = math.max(ay, math.max(by, cy));

  // Z-order range for the current triangle bbox.
  final minZ = _zOrder(x0, y0, minX, minY, invSize);
  final maxZ = _zOrder(x1, y1, minX, minY, invSize);

  var p = ear.prevZ;
  var n = ear.nextZ;

  // Look for points inside the triangle in both directions.
  while (p != null && p.z >= minZ && n != null && n.z <= maxZ) {
    if (p.x >= x0 &&
        p.x <= x1 &&
        p.y >= y0 &&
        p.y <= y1 &&
        !identical(p, a) &&
        !identical(p, c) &&
        _pointInTriangleExceptFirst(ax, ay, bx, by, cx, cy, p.x, p.y) &&
        _area(p.prev, p, p.next) >= 0) {
      return false;
    }
    p = p.prevZ;

    if (n.x >= x0 &&
        n.x <= x1 &&
        n.y >= y0 &&
        n.y <= y1 &&
        !identical(n, a) &&
        !identical(n, c) &&
        _pointInTriangleExceptFirst(ax, ay, bx, by, cx, cy, n.x, n.y) &&
        _area(n.prev, n, n.next) >= 0) {
      return false;
    }
    n = n.nextZ;
  }

  // Look for remaining points in decreasing z-order.
  while (p != null && p.z >= minZ) {
    if (p.x >= x0 &&
        p.x <= x1 &&
        p.y >= y0 &&
        p.y <= y1 &&
        !identical(p, a) &&
        !identical(p, c) &&
        _pointInTriangleExceptFirst(ax, ay, bx, by, cx, cy, p.x, p.y) &&
        _area(p.prev, p, p.next) >= 0) {
      return false;
    }
    p = p.prevZ;
  }

  // Look for remaining points in increasing z-order.
  while (n != null && n.z <= maxZ) {
    if (n.x >= x0 &&
        n.x <= x1 &&
        n.y >= y0 &&
        n.y <= y1 &&
        !identical(n, a) &&
        !identical(n, c) &&
        _pointInTriangleExceptFirst(ax, ay, bx, by, cx, cy, n.x, n.y) &&
        _area(n.prev, n, n.next) >= 0) {
      return false;
    }
    n = n.nextZ;
  }

  return true;
}

// Goes through all polygon nodes and cures small local self-intersections.
_Node _cureLocalIntersections(_Node start, List<int> triangles) {
  var p = start;
  do {
    final a = p.prev;
    final b = p.next.next;

    if (!_equals(a, b) &&
        _intersects(a, p, p.next, b) &&
        _locallyInside(a, b) &&
        _locallyInside(b, a)) {
      triangles
        ..add(a.i)
        ..add(p.i)
        ..add(b.i);

      // Remove two nodes involved.
      _removeNode(p);
      _removeNode(p.next);

      p = start = b;
    }
    p = p.next;
  } while (!identical(p, start));

  return _filterPoints(p)!;
}

// Tries splitting a polygon and triangulating the halves independently.
void _splitEarcut(
  _Node start,
  List<int> triangles,
  int dim,
  double minX,
  double minY,
  double invSize,
) {
  // Look for a valid diagonal that divides the polygon into two.
  var a = start;
  do {
    var b = a.next.next;
    while (!identical(b, a.prev)) {
      if (a.i != b.i && _isValidDiagonal(a, b)) {
        // Split the polygon in two by the diagonal.
        _Node? c = _splitPolygon(a, b);

        // Filter colinear points around the cuts.
        final a2 = _filterPoints(a, a.next);
        c = _filterPoints(c, c.next);

        // Run earcut on each half.
        _earcutLinked(a2, triangles, dim, minX, minY, invSize, 0);
        _earcutLinked(c, triangles, dim, minX, minY, invSize, 0);
        return;
      }
      b = b.next;
    }
    a = a.next;
  } while (!identical(a, start));
}

// Links every hole into the outer loop, producing a single-ring polygon
// without holes.
_Node _eliminateHoles(
  List<double> data,
  List<int> holeIndices,
  _Node outerNode,
  int dim,
) {
  final queue = <_Node>[];

  for (var i = 0, len = holeIndices.length; i < len; i++) {
    final start = holeIndices[i] * dim;
    final end = i < len - 1 ? holeIndices[i + 1] * dim : data.length;
    final list = _linkedList(data, start, end, dim, false);
    if (list == null) continue;
    if (identical(list, list.next)) list.steiner = true;
    queue.add(_getLeftmost(list));
  }

  queue.sort(_compareXYSlope);

  // Process holes from left to right.
  for (final hole in queue) {
    outerNode = _eliminateHole(hole, outerNode);
  }

  return outerNode;
}

int _compareXYSlope(_Node a, _Node b) {
  var result = a.x - b.x;
  // When the left-most point of 2 holes meet at a vertex, sort the holes
  // counterclockwise so that when we find the bridge to the outer shell is
  // always the point that they meet at.
  if (result == 0) {
    result = a.y - b.y;
    if (result == 0) {
      final aSlope = (a.next.y - a.y) / (a.next.x - a.x);
      final bSlope = (b.next.y - b.y) / (b.next.x - b.x);
      result = aSlope - bSlope;
    }
  }
  if (result.isNaN) return 0;
  return result < 0 ? -1 : (result > 0 ? 1 : 0);
}

// Finds a bridge between vertices that connects a hole with an outer ring
// and links it.
_Node _eliminateHole(_Node hole, _Node outerNode) {
  final bridge = _findHoleBridge(hole, outerNode);
  if (bridge == null) return outerNode;

  final bridgeReverse = _splitPolygon(bridge, hole);

  // Filter collinear points around the cuts.
  _filterPoints(bridgeReverse, bridgeReverse.next);
  return _filterPoints(bridge, bridge.next)!;
}

// David Eberly's algorithm for finding a bridge between hole and outer
// polygon.
_Node? _findHoleBridge(_Node hole, _Node outerNode) {
  var p = outerNode;
  final hx = hole.x;
  final hy = hole.y;
  var qx = double.negativeInfinity;
  _Node? m;

  // Find a segment intersected by a ray from the hole's leftmost point to
  // the left; the segment's endpoint with lesser x will be the potential
  // connection point. Unless they intersect at a vertex, then choose the
  // vertex.
  if (_equals(hole, p)) return p;
  do {
    if (_equals(hole, p.next)) {
      return p.next;
    } else if (hy <= p.y && hy >= p.next.y && p.next.y != p.y) {
      final x = p.x + (hy - p.y) * (p.next.x - p.x) / (p.next.y - p.y);
      if (x <= hx && x > qx) {
        qx = x;
        m = p.x < p.next.x ? p : p.next;
        // Hole touches the outer segment; pick the leftmost endpoint.
        if (x == hx) return m;
      }
    }
    p = p.next;
  } while (!identical(p, outerNode));

  if (m == null) return null;

  // Look for points inside the triangle of hole point, segment intersection
  // and endpoint; if there are no points found, we have a valid connection;
  // otherwise choose the point of the minimum angle with the ray as the
  // connection point.
  final stop = m;
  final mx = m.x;
  final my = m.y;
  var tanMin = double.infinity;

  p = m;

  do {
    if (hx >= p.x &&
        p.x >= mx &&
        hx != p.x &&
        _pointInTriangle(
          hy < my ? hx : qx,
          hy,
          mx,
          my,
          hy < my ? qx : hx,
          hy,
          p.x,
          p.y,
        )) {
      final tan = (hy - p.y).abs() / (hx - p.x); // Tangential.

      if (_locallyInside(p, hole) &&
          (tan < tanMin ||
              (tan == tanMin &&
                  (p.x > m!.x ||
                      (p.x == m.x && _sectorContainsSector(m, p)))))) {
        m = p;
        tanMin = tan;
      }
    }

    p = p.next;
  } while (!identical(p, stop));

  return m;
}

// Whether sector in vertex m contains sector in vertex p in the same
// coordinates.
bool _sectorContainsSector(_Node m, _Node p) =>
    _area(m.prev, m, p.prev) < 0 && _area(p.next, m, m.next) < 0;

// Interlinks polygon nodes in z-order.
void _indexCurve(_Node start, double minX, double minY, double invSize) {
  var p = start;
  do {
    if (p.z == 0) p.z = _zOrder(p.x, p.y, minX, minY, invSize);
    p.prevZ = p.prev;
    p.nextZ = p.next;
    p = p.next;
  } while (!identical(p, start));

  p.prevZ!.nextZ = null;
  p.prevZ = null;

  _sortLinked(p);
}

// Simon Tatham's linked list merge sort algorithm.
_Node? _sortLinked(_Node? list) {
  int numMerges;
  var inSize = 1;

  do {
    var p = list;
    _Node? e;
    list = null;
    _Node? tail;
    numMerges = 0;

    while (p != null) {
      numMerges++;
      var pSize = 0;
      _Node? qn = p;
      for (var i = 0; i < inSize; i++) {
        pSize++;
        qn = qn!.nextZ;
        if (qn == null) break;
      }
      var qSize = inSize;
      _Node? qq = qn;
      _Node? pp = p;

      while (pSize > 0 || (qSize > 0 && qq != null)) {
        if (pSize != 0 && (qSize == 0 || qq == null || pp!.z <= qq.z)) {
          e = pp;
          pp = pp!.nextZ;
          pSize--;
        } else {
          e = qq;
          qq = qq!.nextZ;
          qSize--;
        }

        if (tail != null) {
          tail.nextZ = e;
        } else {
          list = e;
        }

        e!.prevZ = tail;
        tail = e;
      }

      p = qq;
    }

    tail!.nextZ = null;
    inSize *= 2;
  } while (numMerges > 1);

  return list;
}

// Z-order of a point given coords and inverse of the longer side of the data
// bbox.
int _zOrder(double x0, double y0, double minX, double minY, double invSize) {
  // Coords are transformed into non-negative 15-bit integer range.
  var x = ((x0 - minX) * invSize).toInt();
  var y = ((y0 - minY) * invSize).toInt();

  x = (x | (x << 8)) & 0x00FF00FF;
  x = (x | (x << 4)) & 0x0F0F0F0F;
  x = (x | (x << 2)) & 0x33333333;
  x = (x | (x << 1)) & 0x55555555;

  y = (y | (y << 8)) & 0x00FF00FF;
  y = (y | (y << 4)) & 0x0F0F0F0F;
  y = (y | (y << 2)) & 0x33333333;
  y = (y | (y << 1)) & 0x55555555;

  return x | (y << 1);
}

// Finds the leftmost node of a polygon ring.
_Node _getLeftmost(_Node start) {
  var p = start;
  var leftmost = start;
  do {
    if (p.x < leftmost.x || (p.x == leftmost.x && p.y < leftmost.y)) {
      leftmost = p;
    }
    p = p.next;
  } while (!identical(p, start));

  return leftmost;
}

// Checks if a point lies within a convex triangle.
bool _pointInTriangle(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double px,
  double py,
) =>
    (cx - px) * (ay - py) >= (ax - px) * (cy - py) &&
    (ax - px) * (by - py) >= (bx - px) * (ay - py) &&
    (bx - px) * (cy - py) >= (cx - px) * (by - py);

// Checks if a point lies within a convex triangle but false if it equals the
// first point of the triangle.
bool _pointInTriangleExceptFirst(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double px,
  double py,
) =>
    !(ax == px && ay == py) && _pointInTriangle(ax, ay, bx, by, cx, cy, px, py);

// Checks if a diagonal between two polygon nodes is valid (lies in polygon
// interior).
bool _isValidDiagonal(_Node a, _Node b) =>
    a.next.i != b.i &&
    a.prev.i != b.i &&
    !_intersectsPolygon(a, b) && // Doesn't intersect other edges.
    ((_locallyInside(a, b) &&
            _locallyInside(b, a) &&
            _middleInside(a, b) && // Locally visible.
            // Does not create opposite-facing sectors.
            (_area(a.prev, a, b.prev) != 0 || _area(a, b.prev, b) != 0)) ||
        // Special zero-length case.
        (_equals(a, b) &&
            _area(a.prev, a, a.next) > 0 &&
            _area(b.prev, b, b.next) > 0));

// Signed area of a triangle.
double _area(_Node p, _Node q, _Node r) =>
    (q.y - p.y) * (r.x - q.x) - (q.x - p.x) * (r.y - q.y);

// Checks if two points are equal.
bool _equals(_Node p1, _Node p2) => p1.x == p2.x && p1.y == p2.y;

// Checks if two segments intersect.
bool _intersects(_Node p1, _Node q1, _Node p2, _Node q2) {
  final o1 = _sign(_area(p1, q1, p2));
  final o2 = _sign(_area(p1, q1, q2));
  final o3 = _sign(_area(p2, q2, p1));
  final o4 = _sign(_area(p2, q2, q1));

  if (o1 != o2 && o3 != o4) return true; // General case.

  // p1, q1 and p2 are collinear and p2 lies on p1q1.
  if (o1 == 0 && _onSegment(p1, p2, q1)) return true;
  // p1, q1 and q2 are collinear and q2 lies on p1q1.
  if (o2 == 0 && _onSegment(p1, q2, q1)) return true;
  // p2, q2 and p1 are collinear and p1 lies on p2q2.
  if (o3 == 0 && _onSegment(p2, p1, q2)) return true;
  // p2, q2 and q1 are collinear and q1 lies on p2q2.
  if (o4 == 0 && _onSegment(p2, q1, q2)) return true;

  return false;
}

// For collinear points p, q, r, checks if point q lies on segment pr.
bool _onSegment(_Node p, _Node q, _Node r) =>
    q.x <= math.max(p.x, r.x) &&
    q.x >= math.min(p.x, r.x) &&
    q.y <= math.max(p.y, r.y) &&
    q.y >= math.min(p.y, r.y);

int _sign(double v) => v > 0 ? 1 : (v < 0 ? -1 : 0);

// Checks if a polygon diagonal intersects any polygon segments.
bool _intersectsPolygon(_Node a, _Node b) {
  var p = a;
  do {
    if (p.i != a.i &&
        p.next.i != a.i &&
        p.i != b.i &&
        p.next.i != b.i &&
        _intersects(p, p.next, a, b)) {
      return true;
    }
    p = p.next;
  } while (!identical(p, a));

  return false;
}

// Checks if a polygon diagonal is locally inside the polygon.
bool _locallyInside(_Node a, _Node b) => _area(a.prev, a, a.next) < 0
    ? _area(a, b, a.next) >= 0 && _area(a, a.prev, b) >= 0
    : _area(a, b, a.prev) < 0 || _area(a, a.next, b) < 0;

// Checks if the middle point of a polygon diagonal is inside the polygon.
bool _middleInside(_Node a, _Node b) {
  var p = a;
  var inside = false;
  final px = (a.x + b.x) / 2;
  final py = (a.y + b.y) / 2;
  do {
    if (((p.y > py) != (p.next.y > py)) &&
        p.next.y != p.y &&
        (px < (p.next.x - p.x) * (py - p.y) / (p.next.y - p.y) + p.x)) {
      inside = !inside;
    }
    p = p.next;
  } while (!identical(p, a));

  return inside;
}

// Links two polygon vertices with a bridge; if the vertices belong to the
// same ring, it splits the polygon into two; if one belongs to the outer
// ring and another to a hole, it merges it into a single ring.
_Node _splitPolygon(_Node a, _Node b) {
  final a2 = _Node(a.i, a.x, a.y);
  final b2 = _Node(b.i, b.x, b.y);
  final an = a.next;
  final bp = b.prev;

  a.next = b;
  b.prev = a;

  a2.next = an;
  an.prev = a2;

  b2.next = a2;
  a2.prev = b2;

  bp.next = b2;
  b2.prev = bp;

  return b2;
}

// Creates a node and optionally links it with the previous one (in a
// circular doubly linked list).
_Node _insertNode(int i, double x, double y, _Node? last) {
  final p = _Node(i, x, y);

  if (last == null) {
    p.prev = p;
    p.next = p;
  } else {
    p.next = last.next;
    p.prev = last;
    last.next.prev = p;
    last.next = p;
  }
  return p;
}

void _removeNode(_Node p) {
  p.next.prev = p.prev;
  p.prev.next = p.next;

  final prevZ = p.prevZ;
  final nextZ = p.nextZ;
  if (prevZ != null) prevZ.nextZ = nextZ;
  if (nextZ != null) nextZ.prevZ = prevZ;
}

double _signedArea(List<double> data, int start, int end, int dim) {
  var sum = 0.0;
  for (var i = start, j = end - dim; i < end; i += dim) {
    sum += (data[j] - data[i]) * (data[i + 1] + data[j + 1]);
    j = i;
  }
  return sum;
}
