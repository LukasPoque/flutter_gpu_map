import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';

import 'tile_reading.dart' show packedPointFloats;

/// Points drawn as squares: every point is one instance of the same square of
/// four corners, which `points.fmat` spreads and turns to the camera. As a mesh
/// a point would take four corners and six indices, twenty times the memory.
///
/// The engine gives the transform of a node to each instance. Here an instance
/// is a point, so the material has the transform as its parameter
/// `cloud_transform`, which has to be set for every frame.
class PointGeometry extends UnskinnedGeometry {
  /// Gives [points] to the GPU, [packedPointFloats] numbers for each.
  PointGeometry(Float32List points)
    : count = points.length ~/ packedPointFloats {
    setVertexLayout(layout, bindsModelTransform: false);
    uploadVertexStreams([_corners, points], 4, indices: _indices);
  }

  /// The number of points.
  final int count;

  /// The memory the points take on the GPU.
  int get gpuBytes => count * packedPointFloats * 4;

  @override
  void draw(pass, {instanceCount = 1}) {
    if (count > 0) super.draw(pass, instanceCount: count);
  }

  /// The two triangles of the square.
  static final Uint16List _indices = Uint16List.fromList([0, 1, 2, 1, 3, 2]);

  /// What the shader reads for each corner: the transform of the engine (none)
  /// and the color that it multiplies with (white), where the corner is, and
  /// what the engine's shader takes for every mesh but `points.fmat` does not
  /// read (two texture coordinates and a tangent; they may not share bytes
  /// with the others).
  static const int _cornerFloats = 31;

  static final Float32List _corners = Float32List.fromList([
    for (final (x, y) in const [(-1, -1), (1, -1), (-1, 1), (1, 1)]) ...[
      ...const [1, 0, 0, 0],
      ...const [0, 1, 0, 0],
      ...const [0, 0, 1, 0],
      ...const [0, 0, 0, 1],
      ...const [1, 1, 1, 1],
      ...[x.toDouble(), y.toDouble(), 0],
      ...const [0, 0, 0, 0, 0, 0, 0, 0],
    ],
  ]);

  /// What the streams hold.
  @visibleForTesting
  static final VertexLayoutDescriptor layout = VertexLayoutDescriptor(
    buffers: const [
      VertexBufferDescriptor(
        strideInBytes: _cornerFloats * 4,
        attributes: [
          VertexAttributeDescriptor(
            name: 'model_transform_0',
            format: gpu.VertexFormat.float32x4,
          ),
          VertexAttributeDescriptor(
            name: 'model_transform_1',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 16,
          ),
          VertexAttributeDescriptor(
            name: 'model_transform_2',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 32,
          ),
          VertexAttributeDescriptor(
            name: 'model_transform_3',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 48,
          ),
          VertexAttributeDescriptor(
            name: 'instance_color',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 64,
          ),
          VertexAttributeDescriptor(
            name: 'normal',
            format: gpu.VertexFormat.float32x3,
            offsetInBytes: 80,
          ),
          VertexAttributeDescriptor(
            name: 'texture_coords',
            format: gpu.VertexFormat.float32x2,
            offsetInBytes: 92,
          ),
          VertexAttributeDescriptor(
            name: 'texture_coords_1',
            format: gpu.VertexFormat.float32x2,
            offsetInBytes: 100,
          ),
          VertexAttributeDescriptor(
            name: 'tangent',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 108,
          ),
        ],
      ),
      VertexBufferDescriptor(
        strideInBytes: packedPointFloats * 4,
        stepMode: gpu.VertexStepMode.instance,
        attributes: [
          VertexAttributeDescriptor(
            name: 'position',
            format: gpu.VertexFormat.float32x3,
          ),
          // One number: the shader takes the three channels out of it.
          VertexAttributeDescriptor(
            name: 'color',
            format: gpu.VertexFormat.float32,
            offsetInBytes: 12,
          ),
        ],
      ),
    ],
  );
}
