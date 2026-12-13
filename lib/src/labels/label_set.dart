import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';

import 'label_atlas.dart';

/// The labels of one tile on the GPU: the atlas texture, a quad per label,
/// and each label's fade state.
class LabelSet {
  /// Uploads [atlas] and builds its quads. All labels start hidden.
  LabelSet(LabelAtlas atlas)
    : sprites = atlas.sprites,
      texture = Texture2D.fromPixels(
        atlas.pixels,
        atlas.width,
        atlas.height,
        content: TextureContent.data,
        sampling: const TextureSampling(
          mipmaps: false,
          addressMode: gpu.SamplerAddressMode.clampToEdge,
        ),
      ),
      _alpha = Float32List(atlas.sprites.length),
      shown = Uint8List(atlas.sprites.length),
      _colors = Float32List(atlas.sprites.length * 16) {
    final count = sprites.length;
    final positions = Float32List(count * 12);
    final corners = Float32List(count * 12);
    final uvs = Float32List(count * 8);
    final directions = Float32List(count * 16);
    final indices = Uint32List(count * 6);
    for (var i = 0; i < count; i++) {
      final s = sprites[i];
      final left = -s.anchorX, right = s.width - s.anchorX;
      final top = s.anchorY, bottom = s.anchorY - s.height;
      final angle = s.angle;
      final kind = angle == null ? 0.0 : 1.0;
      final cos = angle == null ? 1.0 : math.cos(angle);
      final sin = angle == null ? 0.0 : math.sin(angle);
      for (var v = 0; v < 4; v++) {
        final isRight = v.isOdd, isBottom = v >= 2;
        final p = (i * 4 + v) * 3;
        positions[p] = s.x;
        positions[p + 1] = s.y;
        positions[p + 2] = s.z;
        corners[p] = isRight ? right : left;
        corners[p + 1] = isBottom ? bottom : top;
        corners[p + 2] = kind;
        final t = (i * 4 + v) * 2;
        uvs[t] = isRight ? s.u1 : s.u0;
        uvs[t + 1] = isBottom ? s.v1 : s.v0;
        final d = (i * 4 + v) * 4;
        directions[d] = cos;
        directions[d + 1] = sin;
        _colors[d] = 1;
        _colors[d + 1] = 1;
        _colors[d + 2] = 1;
      }
      final b = i * 4, o = i * 6;
      indices[o] = b;
      indices[o + 1] = b + 2;
      indices[o + 2] = b + 1;
      indices[o + 3] = b + 1;
      indices[o + 4] = b + 2;
      indices[o + 5] = b + 3;
    }
    geometry = MeshGeometry.fromArrays(
      positions: positions,
      normals: corners,
      texCoords: uvs,
      tangents: directions,
      colors: _colors,
      indices: indices,
      storage: GeometryStorage.updatable,
    );
  }

  /// The labels, most important first.
  final List<LabelSprite> sprites;

  /// The atlas.
  final Texture2D texture;

  /// One quad per label.
  late final MeshGeometry geometry;

  /// Per label: 1 when placement wants it visible, else 0. Written by the
  /// label placer.
  final Uint8List shown;

  final Float32List _alpha;
  final Float32List _colors;

  /// Moves every label's opacity toward its [shown] state. Returns whether
  /// any label is still fading.
  bool advance(double deltaSeconds) {
    final step = deltaSeconds / 0.2;
    var changed = false;
    var fading = false;
    for (var i = 0; i < _alpha.length; i++) {
      final target = shown[i].toDouble();
      final current = _alpha[i];
      if (current == target) continue;
      final next = target > current
          ? math.min(current + step, target)
          : math.max(current - step, target);
      _alpha[i] = next;
      if (next != target) fading = true;
      changed = true;
      final c = i * 16;
      _colors[c + 3] = next;
      _colors[c + 7] = next;
      _colors[c + 11] = next;
      _colors[c + 15] = next;
    }
    if (changed) geometry.updateColors(_colors);
    return fading;
  }

  /// Hides every label at once.
  void hideAll() {
    shown.fillRange(0, shown.length, 0);
  }
}
