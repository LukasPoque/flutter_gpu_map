import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart'
    show GaussianSplats, SplatColorSpace, SplatData;

import 'gltf_splats.dart';
import 'packed_splats.dart';
import 'splat_placement.dart';
import 'spz.dart';

/// The files that hold nothing but Gaussian splats.
enum SplatFile {
  /// Niantic's compressed format, versions 1 to 3.
  spz,

  /// What the training writes: a binary PLY file with `f_dc_0`, `scale_0`,
  /// `rot_0` and so on.
  ply,

  /// 32 bytes for each splat and nothing else.
  splat;

  /// What kind of splat file [bytes] are, null when they are none. A
  /// `.splat` file has no mark of its own: it is told by its [name], or,
  /// without one, by its length.
  static SplatFile? of(Uint8List bytes, {String? name}) {
    bool startsWith(List<int> mark) {
      if (bytes.length < mark.length) return false;
      for (var i = 0; i < mark.length; i++) {
        if (bytes[i] != mark[i]) return false;
      }
      return true;
    }

    // Gzip, or "NGSP" of version 4, which its reader refuses with a reason.
    if (startsWith(const [0x1f, 0x8b]) ||
        startsWith(const [0x4e, 0x47, 0x53, 0x50])) {
      return spz;
    }
    if (startsWith(const [0x70, 0x6c, 0x79, 0x0a]) ||
        startsWith(const [0x70, 0x6c, 0x79, 0x0d])) {
      return ply;
    }
    if (startsWith(const [0x67, 0x6c, 0x54, 0x46])) return null; // "glTF"
    if (name != null) {
      return name.toLowerCase().endsWith('.splat') ? splat : null;
    }
    // JSON begins with a brace, after white space at most.
    final isText =
        bytes.isEmpty ||
        const [0x7b, 0x20, 9, 10, 13, 0xef].contains(bytes.first);
    return !isText && bytes.length % 32 == 0 ? splat : null;
  }
}

/// Reads a file of splats, in its own axes. Throws a [FormatException] when
/// it is broken.
Future<SplatData> readSplatFile(
  Uint8List bytes,
  SplatFile file, {
  int maxShDegree = maxDrawnShDegree,
}) async {
  try {
    return switch (file) {
      SplatFile.spz => await decodeSpz(bytes, maxShDegree: maxShDegree),
      SplatFile.ply => parsePlySplats(bytes, maxShDegree: maxShDegree),
      SplatFile.splat => parseRawSplats(bytes),
    };
  } on FormatException {
    rethrow;
  } on Object catch (error) {
    throw FormatException('Broken ${file.name} file: $error');
  }
}

/// The splats of a 3D model: a file of splats, or those of a glTF file.
typedef ModelSplatsJob = ({
  Uint8List? bytes,
  SplatFile? file,
  GltfSplats? gltf,
});

/// Reads the splats of a model and lays them out for the GPU, in the
/// coordinates in which the glTF importer hands models over: `+y` up and
/// the front at `-z`. Null when there is nothing to see. For an isolate.
///
/// Without view-dependent color: it is looked up by the direction in the
/// scene, and models turn in it.
Future<(PackedSplats, SplatColorSpace)?> readModelSplats(
  ModelSplatsJob job,
) async {
  final mirror = Float64List(16)
    ..[0] = 1
    ..[5] = 1
    ..[10] = -1
    ..[15] = 1;
  if (job.gltf case final gltf?) {
    final found = await readGltfSplats(gltf, mirror, maxShDegree: 0);
    return found == null ? null : (packForGpu(found.$1), found.$2);
  }
  final data = await readSplatFile(job.bytes!, job.file!, maxShDegree: 0);
  if (data.count == 0) return null;
  if (job.file != SplatFile.spz) {
    // The files of the training have y down and z to the back: half a turn
    // about x.
    mirror
      ..[5] = -1
      ..[10] = 1;
  }
  placeSplats(data, mirror);
  return (packForGpu(data), SplatColorSpace.displayReferred);
}

/// Reads the splats of a model off the UI thread, ready to be drawn.
Future<GaussianSplats?> loadModelSplats(ModelSplatsJob job) async {
  final read = await compute(readModelSplats, job);
  if (read == null) return null;
  return drawableSplats(read.$1, colorSpace: read.$2);
}
