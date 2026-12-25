import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// The public way to read a mesh back (Geometry.extractMeshData) takes its
// vertices apart one by one on the UI thread. This file is the only place that
// reaches for them as they are, for an isolate to take apart.
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu show IndexType;
import 'package:vector_math/vector_math.dart';

import 'mesh_work.dart';
import 'trim.dart';

/// The bytes of a vertex of an imported model.
const int _vertexBytes = 72;

/// Whether the triangles of [geometry] can be read back.
enum MeshKind {
  /// It has triangles, and they can be read.
  triangles,

  /// It draws points or lines.
  other,

  /// Its data is only on the GPU.
  unreadable,
}

/// What [workMeshOf] can do with [geometry].
MeshKind meshKindOf(Geometry geometry) {
  if (!geometry.isReadable) return MeshKind.unreadable;
  return geometry.primitiveType.name == 'triangle'
      ? MeshKind.triangles
      : MeshKind.other;
}

/// The triangles of [geometry] for the work in an isolate; [transform] takes
/// them to the frame of their tile. The geometry has to be of the kind
/// [MeshKind.triangles].
WorkMesh workMeshOf(
  Geometry geometry,
  Matrix4 transform, {
  bool isGround = true,
}) {
  final matrix = Float64List.fromList(transform.storage);
  final mirrored = transform.determinant() < 0;
  // ignore: invalid_use_of_internal_member
  final raw = geometry.cpuMeshData;
  final vertices = raw.vertices;
  if (vertices != null &&
      geometry is UnskinnedGeometry &&
      vertices.lengthInBytes == raw.vertexCount * _vertexBytes) {
    final bytes = raw.indices;
    return WorkMesh.interleaved(
      vertices: vertices,
      indices: bytes == null || raw.indexCount == 0
          ? null
          : raw.indexType == gpu.IndexType.int32
          ? Uint32List.sublistView(bytes)
          : Uint16List.sublistView(bytes),
      transform: matrix,
      isGround: isGround,
      mirrored: mirrored,
    );
  }
  final data = geometry.extractMeshData();
  final indices = data.indices;
  return WorkMesh(
    arrays: MeshArrays(
      positions: data.positions,
      normals: data.normals,
      texCoords: data.texCoords,
      texCoords1: data.texCoords1,
      colors: data.colors,
      tangents: data.tangents,
      indices: indices is Uint32List
          ? indices
          : Uint32List.fromList(
              indices ?? [for (var i = 0; i < data.vertexCount; i++) i],
            ),
    ),
    transform: matrix,
    isGround: isGround,
    mirrored: mirrored,
  );
}

/// [mesh] on the GPU.
MeshGeometry geometryOf(MadeMesh mesh) {
  final MadeMesh(:arrays, :box) = mesh;
  return MeshGeometry.fromArrays(
    positions: arrays.positions,
    normals: arrays.normals,
    texCoords: arrays.texCoords,
    texCoords1: arrays.texCoords1,
    colors: arrays.colors,
    tangents: arrays.tangents,
    indices: arrays.indices,
    bounds: box == null
        ? null
        : Aabb3.minMax(
            Vector3(box[0], box[1], box[2]),
            Vector3(box[3], box[4], box[5]),
          ),
  );
}
