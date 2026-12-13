import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'terrain_grid.dart';

/// Builds the surface of [grid] as a mesh one unit wide and deep around the
/// origin (`x` and `z` from -0.5 to 0.5, `uv` from the north-west corner),
/// with heights in scene units. Scale its node by the tile size in `x` and
/// `z` only.
///
/// With [skirt] above 0 a wall of that height (in scene units) hangs from
/// the edges, hiding the gaps to neighboring tiles of another resolution.
MeshGeometry buildTerrainMesh(TerrainGrid grid, {double skirt = 0}) {
  final n = grid.cells;
  final side = n + 1;
  final hasSkirt = skirt > 0;
  final vertexCount = side * side + (hasSkirt ? 4 * side : 0);
  final positions = Float32List(vertexCount * 3);
  final normals = Float32List(vertexCount * 3);
  final uvs = Float32List(vertexCount * 2);
  final indices = Uint32List(n * n * 6 + (hasSkirt ? 4 * n * 6 : 0));

  var p = 0, t = 0;
  void vertex(int i, int j, double drop) {
    final u = i / n, v = j / n;
    positions[p] = u - 0.5;
    positions[p + 1] = grid.heights[j * side + i] - drop;
    positions[p + 2] = 0.5 - v;
    normals[p + 1] = 1;
    uvs[t] = u;
    uvs[t + 1] = v;
    p += 3;
    t += 2;
  }

  for (var j = 0; j < side; j++) {
    for (var i = 0; i < side; i++) {
      vertex(i, j, 0);
    }
  }
  var k = 0;
  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final nw = j * side + i, ne = nw + 1, sw = nw + side, se = sw + 1;
      indices[k++] = nw;
      indices[k++] = ne;
      indices[k++] = se;
      indices[k++] = nw;
      indices[k++] = se;
      indices[k++] = sw;
    }
  }

  if (hasSkirt) {
    // One lowered copy of each edge, joined to the edge above it.
    var base = side * side;
    void edge(int Function(int s) i, int Function(int s) j) {
      for (var s = 0; s < side; s++) {
        vertex(i(s), j(s), skirt);
      }
      for (var s = 0; s < n; s++) {
        final a = j(s) * side + i(s), b = j(s + 1) * side + i(s + 1);
        final c = base + s, d = base + s + 1;
        indices[k++] = a;
        indices[k++] = b;
        indices[k++] = d;
        indices[k++] = a;
        indices[k++] = d;
        indices[k++] = c;
      }
      base += side;
    }

    edge((s) => s, (_) => 0);
    edge((s) => s, (_) => n);
    edge((_) => 0, (s) => s);
    edge((_) => n, (s) => s);
  }

  return MeshGeometry.fromArrays(
    positions: positions,
    normals: normals,
    texCoords: uvs,
    indices: indices,
    bounds: Aabb3.minMax(
      Vector3(-0.5, grid.minHeight - skirt - 0.01, -0.5),
      Vector3(0.5, grid.maxHeight + 0.01, 0.5),
    ),
    retainCpuData: false,
  );
}
