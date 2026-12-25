import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/web_mercator.dart';
import '../splats/splat_ground.dart';
import 'cutout.dart';
import 'surface.dart';
import 'tileset.dart';
import 'trim.dart';

/// The triangles of a model as plain numbers that can go to another isolate,
/// where the work on them is done.
class WorkMesh {
  /// Creates a mesh of separate vertex streams.
  WorkMesh({
    required MeshArrays this.arrays,
    required this.transform,
    this.isGround = true,
    this.mirrored = false,
  }) : vertices = null,
       indices = null;

  /// Creates a mesh of [vertices] in the layout of the engine: 18 floats
  /// each, for the position (3), the normal (3), two texture coordinates
  /// (2 and 2), the color (4) and the tangent (4). [indices] holds 16 or 32
  /// bit numbers, three per triangle, or is null.
  WorkMesh.interleaved({
    required ByteData this.vertices,
    required this.indices,
    required this.transform,
    this.isGround = true,
    this.mirrored = false,
  }) : arrays = null;

  /// The vertex streams, or null when they are [vertices].
  final MeshArrays? arrays;

  /// The vertices one after the other, or null when they are [arrays].
  final ByteData? vertices;

  /// The corners of the triangles in [vertices].
  final List<int>? indices;

  /// Takes the vertices to the frame of the tile (4x4, column-major).
  final Float64List transform;

  /// Whether the mesh tells the height of the ground: instanced models stand
  /// on it instead.
  final bool isGround;

  /// Whether [transform] mirrors the mesh.
  final bool mirrored;

  static const int _floats = 18;

  /// The vertex streams of the mesh.
  MeshArrays read() {
    final arrays = this.arrays;
    if (arrays != null) return arrays;
    final from = Float32List.sublistView(vertices!);
    final count = from.length ~/ _floats;
    Float32List stream(int offset, int size) {
      final to = Float32List(count * size);
      var at = 0;
      for (var v = offset; v < from.length; v += _floats) {
        for (var i = 0; i < size; i++) {
          to[at++] = from[v + i];
        }
      }
      return to;
    }

    return MeshArrays(
      positions: stream(0, 3),
      normals: stream(3, 3),
      texCoords: stream(6, 2),
      texCoords1: stream(8, 2),
      colors: stream(10, 4),
      tangents: stream(14, 4),
      indices: _indicesOf(indices, count),
    );
  }

  static Uint32List _indicesOf(List<int>? indices, int count) {
    if (indices is Uint32List) return indices;
    if (indices != null) return Uint32List.fromList(indices);
    final all = Uint32List(count);
    for (var i = 0; i < count; i++) {
      all[i] = i;
    }
    return all;
  }
}

/// A mesh made off the UI thread, and the box around it.
class MadeMesh {
  /// Notes the box around [arrays].
  factory MadeMesh(MeshArrays arrays) {
    final p = arrays.positions;
    var minX = double.infinity, maxX = double.negativeInfinity;
    var minY = double.infinity, maxY = double.negativeInfinity;
    var minZ = double.infinity, maxZ = double.negativeInfinity;
    for (var i = 0; i + 2 < p.length; i += 3) {
      final x = p[i], y = p[i + 1], z = p[i + 2];
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
    }
    return MadeMesh._(
      arrays,
      minX <= maxX ? [minX, minY, minZ, maxX, maxY, maxZ] : null,
    );
  }

  MadeMesh._(this.arrays, this.box);

  /// The vertex streams.
  final MeshArrays arrays;

  /// The least `x, y, z` and the greatest, or null for a mesh without
  /// vertices.
  final List<double>? box;
}

/// What is to be done with the meshes of a tile.
class MeshJob {
  /// Creates the job.
  MeshJob({
    required this.meshes,
    this.projection,
    this.wantsHeights = false,
    this.cuts = const [],
    this.mercatorX = 0,
    this.mercatorY = 0,
    this.base = 0,
    this.unitsPerMeter = 1,
  });

  /// The meshes, each with its way to the frame of the tile: `x` east and `z`
  /// north of its middle, in scene units.
  final List<WorkMesh> meshes;

  /// Puts every corner where the map has its place, for a tile too large to
  /// be one stiff piece.
  final LocalProjection? projection;

  /// Whether to tell the heights of the meshes, as the ground of the map.
  final bool wantsHeights;

  /// The areas that the layers above claim, those that reach the tile.
  final List<MapCutout> cuts;

  /// The middle of the tile in normalized Mercator.
  final double mercatorX, mercatorY;

  /// The height of the middle of the tile on the map, in scene units.
  final double base;

  /// Scene units per meter at the tile.
  final double unitsPerMeter;
}

/// What came out of a [MeshJob].
class MeshWork {
  /// Creates the result.
  MeshWork({this.projected, required this.trimmed, this.heights});

  /// Each mesh as it lies on the map, for a tile that is projected.
  final List<MadeMesh>? projected;

  /// Each mesh as it is left by the layers above, null for one that they
  /// leave alone.
  final List<MadeMesh?> trimmed;

  /// The heights of the meshes, before they were trimmed.
  final TileHeights? heights;
}

/// Does a [MeshJob]; a function of its own to run off the UI thread.
MeshWork workOnMeshes(MeshJob job) {
  final arrays = [for (final mesh in job.meshes) mesh.read()];
  final transforms = [for (final mesh in job.meshes) mesh.transform];
  final projection = job.projection;
  if (projection != null) {
    final identity = Float64List(16);
    for (var i = 0; i < 16; i += 5) {
      identity[i] = 1;
    }
    for (final (i, mesh) in job.meshes.indexed) {
      arrays[i] = projectMesh(
        arrays[i],
        mesh.transform,
        projection,
        mirrored: mesh.mirrored,
      );
      transforms[i] = identity;
    }
  }
  final shape = TrimShape.of(
    job.cuts,
    mercatorX: job.mercatorX,
    mercatorY: job.mercatorY,
    base: job.base,
    unitsPerMeter: job.unitsPerMeter,
  );
  return MeshWork(
    projected: projection == null
        ? null
        : [for (final mesh in arrays) MadeMesh(mesh)],
    trimmed: [
      for (var i = 0; i < arrays.length; i++)
        if (shape?.trim(arrays[i], transforms[i]) case final trimmed?)
          MadeMesh(trimmed)
        else
          null,
    ],
    heights: job.wantsHeights
        ? TileHeights.build([
            for (var i = 0; i < arrays.length; i++)
              if (job.meshes[i].isGround)
                SurfaceMesh.from(
                  arrays[i].positions,
                  arrays[i].indices,
                  transforms[i],
                ),
          ])
        : null,
  );
}

/// [mesh] with every corner where the map has its place: [transform] takes it
/// to the frame of the tile, [projection] from there to the map.
MeshArrays projectMesh(
  MeshArrays mesh,
  Float64List transform,
  LocalProjection projection, {
  bool mirrored = false,
}) {
  final m = transform;
  final from = mesh.positions;
  var indices = mesh.indices;
  if (mirrored) {
    // The engine turns the front of a mirrored node around; the copy on the
    // map is not mirrored, so its triangles are turned here.
    indices = Uint32List.fromList(indices);
    for (var i = 0; i + 2 < indices.length; i += 3) {
      final b = indices[i + 1];
      indices[i + 1] = indices[i + 2];
      indices[i + 2] = b;
    }
  }
  final positions = Float32List(from.length);
  for (var i = 0; i + 2 < from.length; i += 3) {
    final px = from[i], py = from[i + 1], pz = from[i + 2];
    final (x, y, z) = projection.project(
      m[0] * px + m[4] * py + m[8] * pz + m[12],
      m[1] * px + m[5] * py + m[9] * pz + m[13],
      m[2] * px + m[6] * py + m[10] * pz + m[14],
    );
    positions[i] = x;
    positions[i + 1] = y;
    positions[i + 2] = z;
  }
  Float32List? normals;
  final before = mesh.normals;
  if (before != null) {
    normals = Float32List(before.length);
    for (var i = 0; i + 2 < before.length; i += 3) {
      final nx = before[i], ny = before[i + 1], nz = before[i + 2];
      final x = m[0] * nx + m[4] * ny + m[8] * nz;
      final y = m[1] * nx + m[5] * ny + m[9] * nz;
      final z = m[2] * nx + m[6] * ny + m[10] * nz;
      final length = math.sqrt(x * x + y * y + z * z);
      final f = length == 0 ? 1.0 : 1 / length;
      normals[i] = x * f;
      normals[i + 1] = y * f;
      normals[i + 2] = z * f;
    }
  }
  return MeshArrays(
    positions: positions,
    normals: normals,
    texCoords: mesh.texCoords,
    texCoords1: mesh.texCoords1,
    colors: mesh.colors,
    tangents: mesh.tangents,
    indices: indices,
  );
}

/// What the layers above a tile clear in it, in the frame of the tile: inside
/// a cutout with a floor its meshes are pressed down under it, inside one
/// without every triangle is left out.
class TrimShape {
  TrimShape._(
    this._cutPolygons,
    this._cutHoles,
    this._pressPolygons,
    this._pressHoles,
    this._floors,
    this._finest,
    this._minEdge,
  );

  /// The shape of [cuts] for a tile around ([mercatorX], [mercatorY]) whose
  /// middle lies at the height [base] in scene units; null without any.
  static TrimShape? of(
    List<MapCutout> cuts, {
    required double mercatorX,
    required double mercatorY,
    required double base,
    required double unitsPerMeter,
  }) {
    if (cuts.isEmpty) return null;
    final cutPolygons = <Float64List>[], pressPolygons = <Float64List>[];
    final cutHoles = <List<Float64List>>[], pressHoles = <List<Float64List>>[];
    final floors = <double Function(double x, double z)>[];
    var finest = double.infinity;
    for (final cut in cuts) {
      final (:outline, :holes) = cut.around(mercatorX, mercatorY);
      final floor = cut.floor;
      if (floor == null) {
        cutPolygons.add(outline);
        cutHoles.add(holes);
        continue;
      }
      pressPolygons.add(outline);
      pressHoles.add(holes);
      finest = math.min(finest, floor.cell);
      // Floors are heights on the map; the tile's own corners are measured
      // from its middle.
      floors.add(
        (x, z) =>
            floor.at(
              mercatorX + x / WebMercator.worldSize,
              mercatorY - z / WebMercator.worldSize,
            ) -
            base,
      );
    }
    return TrimShape._(
      cutPolygons,
      cutHoles,
      pressPolygons,
      pressHoles,
      floors,
      finest,
      // Down to about a quarter of a meter along a rim.
      0.25 * unitsPerMeter,
    );
  }

  final List<Float64List> _cutPolygons, _pressPolygons;
  final List<List<Float64List>> _cutHoles, _pressHoles;
  final List<double Function(double x, double z)> _floors;
  final double _finest, _minEdge;

  /// What is left of [mesh], which [transform] takes to the frame of the tile,
  /// or null when it stays as it is.
  MeshArrays? trim(MeshArrays mesh, Float64List transform) {
    final cut = cutMesh(
      positions: mesh.positions,
      indices: mesh.indices,
      normals: mesh.normals,
      texCoords: mesh.texCoords,
      texCoords1: mesh.texCoords1,
      colors: mesh.colors,
      tangents: mesh.tangents,
      transform: transform,
      polygons: _cutPolygons,
      holes: _cutHoles,
      minEdge: _minEdge,
    );
    final left = cut ?? mesh;
    return pressMesh(
          positions: left.positions,
          indices: left.indices,
          normals: left.normals,
          texCoords: left.texCoords,
          texCoords1: left.texCoords1,
          colors: left.colors,
          tangents: left.tangents,
          transform: transform,
          polygons: _pressPolygons,
          holes: _pressHoles,
          floors: _floors,
          minEdge: _minEdge,
          // Fine enough to follow a floor that is not level.
          maxInsideEdge: _finest * 4,
          maxDepth: 7,
        ) ??
        cut;
  }
}

/// A mesh of a tile, and how far to move it (east, up, north) from the frame
/// of its tile to that of the tileset.
typedef PlacedMesh = ({WorkMesh mesh, double dx, double dy, double dz});

/// The models that tell what ground a tileset covers; see [findCutouts].
typedef CoverJob = ({
  List<PlacedMesh> meshes,
  List<PlacedSplats> splats,

  /// The place the meshes are laid out around, in normalized Mercator, and
  /// the scene units per meter there.
  double mercatorX,
  double mercatorY,
  double unitsPerMeter,

  /// How far the models may be off finer ones, in meters.
  double error,

  /// How far to draw the outline in, and how far the layer is lifted, both
  /// in meters.
  double inset,
  double lift,

  /// The outline that the layer states, in place of the one of the models.
  MapCutout? stated,

  /// Whether the layers below are cut away, not pressed down.
  bool cut,
});

/// The areas that a tileset clears in the layers below it: where its models
/// stand, and how low the layers below have to lie there. A function of its
/// own to run off the UI thread.
List<MapCutout> findCutouts(CoverJob job) {
  final unit = job.unitsPerMeter;
  final ground = splatGround(job.splats);
  final cover = groundCover(
    [
      for (final (:mesh, :dx, :dy, :dz) in job.meshes)
        if (mesh.read() case final arrays)
          SurfaceMesh.from(
            arrays.positions,
            arrays.indices,
            mesh.transform,
            dx: dx,
            dy: dy,
            dz: dz,
          ),
      ?ground,
    ],
    minCell: 0.05 * unit,
    inset: job.inset * unit,
    floorMargin: (math.min(job.error, 3.0) + 0.2) * unit,
  );
  Float64List onMap(Float64List ring) => Float64List.fromList([
    for (var i = 0; i < ring.length; i += 2) ...[
      job.mercatorX + ring[i] / WebMercator.worldSize,
      job.mercatorY - ring[i + 1] / WebMercator.worldSize,
    ],
  ]);
  final grid = cover.floor;
  MapCutoutFloor? floor;
  if (grid != null && !job.cut) {
    final lift = job.lift * unit;
    floor = MapCutoutFloor(
      mercatorX: job.mercatorX,
      mercatorY: job.mercatorY,
      east: grid.originX,
      north: grid.originZ,
      cell: grid.cell,
      columns: grid.columns,
      rows: grid.rows,
      heights: Float32List.fromList([
        for (final height in grid.heights) height + lift,
      ]),
      lowest: grid.lowest + lift,
    );
  }
  final stated = job.stated;
  return [
    if (stated != null)
      MapCutout(stated.outline, holes: stated.holes, floor: floor)
    else
      for (final piece in cover.pieces)
        MapCutout(
          onMap(piece.outline),
          holes: [for (final hole in piece.holes) onMap(hole)],
          floor: floor,
        ),
  ];
}

/// The [cutouts] of several captures of one place in one: the ground that any
/// of them covers, with the floor under the lowest of them. The layers below
/// then need not change when another one of the captures is shown. Cutouts
/// without a floor are joined with each other. A function of its own to run
/// off the UI thread.
List<MapCutout> joinCutouts(List<MapCutout> cutouts) => [
  ..._join([
    for (final cutout in cutouts)
      if (cutout.floor != null) cutout,
  ]),
  ..._join([
    for (final cutout in cutouts)
      if (cutout.floor == null) cutout,
  ]),
];

List<MapCutout> _join(List<MapCutout> cutouts, {int resolution = 256}) {
  if (cutouts.length < 2) return cutouts;
  // Everything is laid out around one corner, in scene units.
  final x = cutouts.first.outline[0], y = cutouts.first.outline[1];
  final areas = [for (final cutout in cutouts) cutout.around(x, y)];
  var minX = double.infinity, maxX = double.negativeInfinity;
  var minZ = double.infinity, maxZ = double.negativeInfinity;
  for (final (:outline, holes: _) in areas) {
    for (var i = 0; i < outline.length; i += 2) {
      minX = math.min(minX, outline[i]);
      maxX = math.max(maxX, outline[i]);
      minZ = math.min(minZ, outline[i + 1]);
      maxZ = math.max(maxZ, outline[i + 1]);
    }
  }
  // The pieces of one capture share their floor.
  final floors = Set<MapCutoutFloor>.identity()
    ..addAll([for (final cutout in cutouts) ?cutout.floor]);
  final cell = math.max(
    math.max(maxX - minX, maxZ - minZ) / resolution,
    floors.fold(1e-3, (least, floor) => math.max(least, floor.cell)),
  );
  // Empty cells all around, so that the outside is one piece.
  const margin = 2;
  final originX = minX - margin * cell, originZ = minZ - margin * cell;
  final columns = ((maxX - minX) / cell).ceil() + 1 + margin * 2;
  final rows = ((maxZ - minZ) / cell).ceil() + 1 + margin * 2;

  final filled = Uint8List(columns * rows);
  final crossings = <double>[];
  for (final (:outline, :holes) in areas) {
    for (var j = 0; j < rows; j++) {
      // Where the rings cross the middle of the row: inside between the first
      // and the second, the third and the fourth, and so on.
      final z = originZ + (j + 0.5) * cell;
      crossings.clear();
      for (final ring in [outline, ...holes]) {
        for (var i = 0, k = ring.length - 2; i < ring.length; k = i, i += 2) {
          final az = ring[k + 1], bz = ring[i + 1];
          if ((az > z) == (bz > z)) continue;
          crossings.add(ring[k] + (z - az) / (bz - az) * (ring[i] - ring[k]));
        }
      }
      crossings.sort();
      for (var c = 0; c + 1 < crossings.length; c += 2) {
        final from = ((crossings[c] - originX) / cell - 0.5).ceil();
        final to = ((crossings[c + 1] - originX) / cell - 0.5).floor();
        for (var i = math.max(from, 0); i <= to && i < columns; i++) {
          filled[j * columns + i] = 1;
        }
      }
    }
  }

  MapCutoutFloor? floor;
  if (floors.isNotEmpty) {
    final heights = Float32List(columns * rows)
      ..fillRange(0, columns * rows, double.nan);
    var lowest = double.infinity;
    for (final each in floors) {
      lowest = math.min(lowest, each.lowest);
      // The corner of its grid, from the common one.
      var dx = each.mercatorX - x;
      dx -= dx.roundToDouble();
      final east = dx * WebMercator.worldSize + each.east - originX;
      final north =
          -(each.mercatorY - y) * WebMercator.worldSize + each.north - originZ;
      for (var j = 0; j < rows; j++) {
        // All of its cells that the cell reaches count.
        final j0 = math.max(((j * cell - north) / each.cell).floor(), 0);
        final j1 = math.min(
          (((j + 1) * cell - north) / each.cell).floor(),
          each.rows - 1,
        );
        for (var i = 0; i < columns; i++) {
          final i0 = math.max(((i * cell - east) / each.cell).floor(), 0);
          final i1 = math.min(
            (((i + 1) * cell - east) / each.cell).floor(),
            each.columns - 1,
          );
          final at = j * columns + i;
          for (var v = j0; v <= j1; v++) {
            for (var u = i0; u <= i1; u++) {
              final height = each.heights[v * each.columns + u];
              if (height.isNaN || heights[at] <= height) continue;
              heights[at] = height;
            }
          }
        }
      }
    }
    floor = MapCutoutFloor(
      mercatorX: x,
      mercatorY: y,
      east: originX,
      north: originZ,
      cell: cell,
      columns: columns,
      rows: rows,
      heights: heights,
      lowest: lowest,
    );
  }

  Float64List onMap(Float64List ring) => Float64List.fromList([
    for (var i = 0; i < ring.length; i += 2) ...[
      x + ring[i] / WebMercator.worldSize,
      y - ring[i + 1] / WebMercator.worldSize,
    ],
  ]);
  return [
    for (final piece in outlinesOfCells(
      filled,
      columns,
      rows,
      originX: originX,
      originZ: originZ,
      cell: cell,
    ))
      MapCutout(
        onMap(piece.outline),
        holes: [for (final hole in piece.holes) onMap(hole)],
        floor: floor,
      ),
  ];
}
