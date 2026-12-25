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
  final points = <PackedPoints>[];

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
    parts.points.add(PackedPoints.of(cloud, file.frame));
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

/// A point cloud as it is drawn: four numbers for each point, x, y, z and its
/// color.
class PackedPoints {
  PackedPoints._(this.points, this.transform);

  /// The points of [cloud], a point cloud of the tile with [frame].
  factory PackedPoints.of(PointCloud cloud, TileFrame frame) {
    final matrix = frame.contentToLocalScene(rtcCenter: cloud.rtcCenter);
    // The points of a large tile are put where the map has their places,
    // one by one, like the corners of a large model.
    final projection = frame.projection;
    final count = cloud.length;
    final from = cloud.positions;
    final points = Float32List(count * packedPointFloats);
    final rgba = cloud.colors;
    final constant = packedPointColor(
      _byte(cloud.constantColor[0]),
      _byte(cloud.constantColor[1]),
      _byte(cloud.constantColor[2]),
    );
    for (var i = 0; i < count; i++) {
      final o = i * packedPointFloats;
      if (projection == null) {
        points[o] = from[i * 3];
        points[o + 1] = from[i * 3 + 1];
        points[o + 2] = from[i * 3 + 2];
      } else {
        final (lx, ly, lz) = Mat4d.transformPoint(
          matrix,
          from[i * 3],
          from[i * 3 + 1],
          from[i * 3 + 2],
        );
        final (x, y, z) = projection.project(lx, ly, lz);
        points[o] = x;
        points[o + 1] = y;
        points[o + 2] = z;
      }
      points[o + 3] = rgba == null
          ? constant
          : packedPointColor(rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2]);
    }
    return PackedPoints._(
      points,
      projection == null ? Float32List.fromList(matrix) : null,
    );
  }

  /// [packedPointFloats] numbers for each point.
  final Float32List points;

  /// Takes the points to the frame of the tile, or null when they are there.
  final Float32List? transform;

  static int _byte(double channel) => (channel * 255).round().clamp(0, 255);
}

/// The numbers a packed point has.
const int packedPointFloats = 4;

/// Three channels of 0 to 255, sRGB as they are in the file, in one number,
/// which `points.fmat` takes apart. It has 24 bits, as many as a 32-bit float
/// holds exactly.
double packedPointColor(int r, int g, int b) =>
    (r * 0x10000 + g * 0x100 + b).toDouble();
