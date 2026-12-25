import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show SplatColorSpace;

import '../splats/gltf_splats.dart';
import '../splats/packed_splats.dart';
import 'ecef.dart';
import 'tile_content.dart';
import 'tileset.dart';

/// A content file of a tile, to be read off the UI thread.
typedef TileFile = ({Uint8List bytes, TileFrame frame});

/// The splats of a file, laid out for the GPU in the frame of their tile.
typedef TileSplats = ({
  PackedSplats splats,
  SplatColorSpace colorSpace,
  String? copyright,
});

/// What a content file holds, as far as it can be made ready without the
/// GPU.
class TileParts {
  /// The batched models and plain glTF models.
  final models = <TileModel>[];

  /// The instanced models, each with the model that its copies show when that
  /// is in the file.
  final instances = <(InstancedModel, TileModel?)>[];

  /// The point clouds.
  final points = <PointMesh>[];

  /// The Gaussian splats.
  final splats = <TileSplats>[];
}

/// Reads a content file; a function of its own to run off the UI thread.
Future<TileParts> readTile(TileFile file) async {
  final contents = decodeTile(file.bytes);
  final parts = TileParts()..models.addAll(contents.models);
  for (final instanced in contents.instances) {
    final glb = instanced.glb;
    parts.instances.add((instanced, glb == null ? null : prepareGlb(glb)));
  }
  for (final cloud in contents.points) {
    parts.points.add(PointMesh.of(cloud, file.frame));
  }
  for (final model in contents.splats) {
    final splats = await readSplats((model: model, frame: file.frame));
    if (splats != null) parts.splats.add(splats);
  }
  return parts;
}

/// Reads the splats of a tile and lays them out for the GPU, null when there
/// are none to see; a function of its own to run off the UI thread.
Future<TileSplats?> readSplats(
  ({SplatModel model, TileFrame frame}) job,
) async {
  final (:model, :frame) = job;
  final found = await readGltfSplats(
    model.splats,
    frame.modelToLocalScene(
      rtcCenter: model.rtcCenter,
      gltfOffset: model.gltfOffset,
      mirrored: false,
    ),
    project: frame.projection?.project,
  );
  if (found == null) return null;
  final (data, colorSpace) = found;
  return (
    splats: packForGpu(data),
    colorSpace: colorSpace,
    copyright: model.copyright,
  );
}

/// A point cloud as the mesh that draws it: four corners per point, spread
/// into a square facing the camera by the point material.
class PointMesh {
  PointMesh._(
    this.positions,
    this.corners,
    this.colors,
    this.indices,
    this.transform,
  );

  /// The mesh of [cloud], a point cloud of the tile with [frame].
  factory PointMesh.of(PointCloud cloud, TileFrame frame) {
    final matrix = frame.contentToLocalScene(rtcCenter: cloud.rtcCenter);
    // The points of a large tile are put where the map has their places,
    // one by one, like the corners of a large model.
    final projection = frame.projection;
    final count = cloud.length;
    final positions = Float32List(count * 12);
    final corners = Float32List(count * 12);
    final colors = Float32List(count * 16);
    final indices = Uint32List(count * 6);
    final rgba = cloud.colors;
    final constant = cloud.constantColor;
    for (var i = 0; i < count; i++) {
      final r = _linear(rgba == null ? constant[0] : rgba[i * 4] / 255);
      final g = _linear(rgba == null ? constant[1] : rgba[i * 4 + 1] / 255);
      final b = _linear(rgba == null ? constant[2] : rgba[i * 4 + 2] / 255);
      var x = cloud.positions[i * 3].toDouble();
      var y = cloud.positions[i * 3 + 1].toDouble();
      var z = cloud.positions[i * 3 + 2].toDouble();
      if (projection != null) {
        final (lx, ly, lz) = Mat4d.transformPoint(matrix, x, y, z);
        (x, y, z) = projection.project(lx, ly, lz);
      }
      for (var v = 0; v < 4; v++) {
        final p = (i * 4 + v) * 3;
        positions[p] = x;
        positions[p + 1] = y;
        positions[p + 2] = z;
        corners[p] = v.isOdd ? 1 : -1;
        corners[p + 1] = v >= 2 ? 1 : -1;
        final c = (i * 4 + v) * 4;
        colors[c] = r;
        colors[c + 1] = g;
        colors[c + 2] = b;
        colors[c + 3] = 1;
      }
      final base = i * 4, o = i * 6;
      indices[o] = base;
      indices[o + 1] = base + 1;
      indices[o + 2] = base + 2;
      indices[o + 3] = base + 1;
      indices[o + 4] = base + 3;
      indices[o + 5] = base + 2;
    }
    return PointMesh._(
      positions,
      corners,
      colors,
      indices,
      projection == null ? Float32List.fromList(matrix) : null,
    );
  }

  /// The vertex streams.
  final Float32List positions, corners, colors;

  /// Three corners per triangle.
  final Uint32List indices;

  /// Takes the points to the frame of the tile, or null when they are there.
  final Float32List? transform;

  static double _linear(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}
