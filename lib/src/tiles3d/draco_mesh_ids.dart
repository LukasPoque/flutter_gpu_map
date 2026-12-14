import 'dart:typed_data';

// The Draco mesh decoder of flutter_scene's glTF importer. It is not part
// of that package's public API: this file is the only place that reaches
// for it, and everything here fails softly (no feature ids) when it is not
// what it was.
// ignore: implementation_imports
import 'package:flutter_scene/src/importer/src/gltf/draco/mesh_decoder.dart'
    show decodeDracoMesh;

/// One whole number per point of the Draco-compressed mesh [payload], from
/// the attribute with the unique id [attribute]: the feature ids of a
/// compressed model. Null when they cannot be read.
Int32List? dracoMeshIds(Uint8List payload, int attribute) {
  try {
    final mesh = decodeDracoMesh(payload);
    final values = mesh.attributeByUniqueId(attribute);
    if (values == null || values.numComponents != 1) return null;
    final bytes = values.pointBytes(mesh.numPoints);
    final data = ByteData.sublistView(bytes);
    final size = values.componentBytes;
    final ids = Int32List(mesh.numPoints);
    for (var i = 0; i < ids.length; i++) {
      ids[i] = switch (values.dataType) {
        1 => data.getInt8(i),
        2 => data.getUint8(i),
        3 => data.getInt16(i * size, Endian.little),
        4 => data.getUint16(i * size, Endian.little),
        5 => data.getInt32(i * size, Endian.little),
        6 => data.getUint32(i * size, Endian.little),
        9 => data.getFloat32(i * size, Endian.little).round(),
        _ => throw const FormatException('not a number'),
      };
    }
    return ids;
  } on Object {
    return null;
  }
}
