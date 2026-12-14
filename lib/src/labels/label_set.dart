import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';

import 'label_atlas.dart';

/// The distance along [path] (interleaved `x, z`) of each of its points.
Float64List lineLengths(Float64List path) {
  final lengths = Float64List(path.length ~/ 2);
  for (var i = 1; i < lengths.length; i++) {
    final dx = path[i * 2] - path[i * 2 - 2];
    final dz = path[i * 2 + 1] - path[i * 2 - 1];
    lengths[i] = lengths[i - 1] + math.sqrt(dx * dx + dz * dz);
  }
  return lengths;
}

/// The point of [path] at [distance] along it and the direction of the line
/// there. Beyond its ends the line goes on straight. [lengths] is
/// [lineLengths] of the path.
(double x, double z, double tx, double tz) sampleLine(
  Float64List path,
  Float64List lengths,
  double distance,
) {
  final last = lengths.length - 1;
  var segment = 1;
  while (segment < last && lengths[segment] < distance) {
    segment++;
  }
  final x0 = path[segment * 2 - 2], z0 = path[segment * 2 - 1];
  final x1 = path[segment * 2], z1 = path[segment * 2 + 1];
  final length = lengths[segment] - lengths[segment - 1];
  if (length <= 0) return (x0, z0, 1, 0);
  final tx = (x1 - x0) / length, tz = (z1 - z0) / length;
  final along = distance - lengths[segment - 1];
  return (x0 + tx * along, z0 + tz * along, tx, tz);
}

/// Where the letters of a bending label go: for each of [offsets] (the
/// distance of a letter's middle from the anchor in logical pixels) the
/// point on [path] and the reading direction there.
///
/// The anchor is [anchor] scene units along the path. The text reads toward
/// ([rightX], [rightZ]), the view's right-hand direction on the ground, so
/// that it is never upside down.
List<(double x, double z, double tx, double tz)> bendLetters(
  Float64List path,
  Float64List lengths,
  double anchor,
  Float32List offsets,
  double unitsPerPixel,
  double rightX,
  double rightZ,
) {
  final total = lengths[lengths.length - 1];
  final (_, _, ax, az) = sampleLine(path, lengths, anchor.clamp(0.0, total));
  final sign = ax * rightX + az * rightZ < 0 ? -1.0 : 1.0;
  return [
    for (final offset in offsets)
      () {
        final (x, z, tx, tz) = sampleLine(
          path,
          lengths,
          anchor + sign * offset * unitsPerPixel,
        );
        return (x, z, tx * sign, tz * sign);
      }(),
  ];
}

/// A label whose text bends with its line: the quads of its letters and the
/// line they are laid along.
class _Bent {
  _Bent(this.sprite, this.firstQuad, this.offsets, this.path)
    : lengths = lineLengths(path);

  final LabelSprite sprite;

  /// The index of the quad of the first letter.
  final int firstQuad;

  /// Per letter: how far its middle is from the label's anchor along the
  /// line, in logical pixels.
  final Float32List offsets;

  /// The line, as interleaved tile-local `x, z`.
  final Float64List path;

  /// The distance along [path] of each of its points.
  final Float64List lengths;
}

/// The labels of one tile on the GPU: the atlas texture, the quads of the
/// labels, and each label's fade state.
///
/// A label is one quad, except text that bends with its line: that is one
/// quad per letter, laid along the line again by [layout] whenever the zoom
/// or the bearing changes.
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
      _firstQuad = Int32List(atlas.sprites.length + 1) {
    // How many quads each label takes.
    var quads = 0;
    for (var i = 0; i < sprites.length; i++) {
      _firstQuad[i] = quads;
      final s = sprites[i];
      final strips = s.strips;
      quads += strips != null && s.path != null ? strips.length ~/ 2 : 1;
    }
    _firstQuad[sprites.length] = quads;

    _positions = Float32List(quads * 12);
    _directions = Float32List(quads * 16);
    _colors = Float32List(quads * 16);
    final corners = Float32List(quads * 12);
    final uvs = Float32List(quads * 8);
    final indices = Uint32List(quads * 6);

    void quad(
      int q,
      LabelSprite s,
      double left,
      double right,
      double u0,
      double u1,
      double cos,
      double sin,
    ) {
      final top = s.anchorY, bottom = s.anchorY - s.height;
      final kind = s.angle == null ? 0.0 : 1.0;
      for (var v = 0; v < 4; v++) {
        final isRight = v.isOdd, isBottom = v >= 2;
        final p = (q * 4 + v) * 3;
        _positions[p] = s.x;
        _positions[p + 1] = s.y;
        _positions[p + 2] = s.z;
        corners[p] = isRight ? right : left;
        corners[p + 1] = isBottom ? bottom : top;
        corners[p + 2] = kind;
        final t = (q * 4 + v) * 2;
        uvs[t] = isRight ? u1 : u0;
        uvs[t + 1] = isBottom ? s.v1 : s.v0;
        final d = (q * 4 + v) * 4;
        _directions[d] = cos;
        _directions[d + 1] = sin;
        _colors[d] = 1;
        _colors[d + 1] = 1;
        _colors[d + 2] = 1;
      }
      final b = q * 4, o = q * 6;
      indices[o] = b;
      indices[o + 1] = b + 2;
      indices[o + 2] = b + 1;
      indices[o + 3] = b + 1;
      indices[o + 4] = b + 2;
      indices[o + 5] = b + 3;
    }

    for (var i = 0; i < sprites.length; i++) {
      final s = sprites[i];
      final angle = s.angle;
      final cos = angle == null ? 1.0 : math.cos(angle);
      final sin = angle == null ? 0.0 : math.sin(angle);
      final strips = s.strips;
      final path = s.path;
      if (strips == null || path == null) {
        quad(
          _firstQuad[i],
          s,
          -s.anchorX,
          s.width - s.anchorX,
          s.u0,
          s.u1,
          cos,
          sin,
        );
        continue;
      }
      // One quad per letter, each around its own middle.
      final count = strips.length ~/ 2;
      final offsets = Float32List(count);
      for (var k = 0; k < count; k++) {
        final x0 = strips[k * 2], x1 = strips[k * 2 + 1];
        final half = (x1 - x0) / 2;
        offsets[k] = (x0 + x1) / 2 - s.anchorX;
        quad(
          _firstQuad[i] + k,
          s,
          -half,
          half,
          s.u0 + (s.u1 - s.u0) * x0 / s.width,
          s.u0 + (s.u1 - s.u0) * x1 / s.width,
          cos,
          sin,
        );
      }
      _bent.add(_Bent(s, _firstQuad[i], offsets, path));
    }

    geometry = MeshGeometry.fromArrays(
      positions: _positions,
      normals: corners,
      texCoords: uvs,
      tangents: _directions,
      colors: _colors,
      indices: indices,
      storage: GeometryStorage.updatable,
    );
  }

  /// The labels, most important first.
  final List<LabelSprite> sprites;

  /// The atlas.
  final Texture2D texture;

  /// The quads of all labels.
  late final MeshGeometry geometry;

  /// Per label: 1 when placement wants it visible, else 0. Written by the
  /// label placer.
  final Uint8List shown;

  final Float32List _alpha;
  final Int32List _firstQuad;
  late final Float32List _positions;
  late final Float32List _directions;
  late final Float32List _colors;
  final _bent = <_Bent>[];

  // What the letters were last laid out for.
  double _unitsPerPixel = 0;
  double _rightX = 0, _rightZ = 0;

  /// The number of quads, for tests.
  int get quadCount => _firstQuad[sprites.length];

  /// Whether any label bends with its line.
  bool get hasBentLabels => _bent.isNotEmpty;

  /// Lays the letters of bending labels along their lines for a view with
  /// [unitsPerPixel] scene units per logical pixel, whose right-hand
  /// direction on the ground is ([rightX], [rightZ]). Text keeps its size on
  /// screen, so its letters move along the line as the map zooms, and it
  /// turns around when it would read upside down.
  ///
  /// Returns whether anything moved.
  bool layout(double unitsPerPixel, double rightX, double rightZ) {
    if (_bent.isEmpty) return false;
    if ((unitsPerPixel - _unitsPerPixel).abs() <= _unitsPerPixel * 0.003 &&
        rightX * _rightX + rightZ * _rightZ > 0.9998) {
      return false;
    }
    _unitsPerPixel = unitsPerPixel;
    _rightX = rightX;
    _rightZ = rightZ;

    for (final bent in _bent) {
      final letters = bendLetters(
        bent.path,
        bent.lengths,
        bent.sprite.pathAnchor,
        bent.offsets,
        unitsPerPixel,
        rightX,
        rightZ,
      );
      for (var k = 0; k < letters.length; k++) {
        final (x, z, tx, tz) = letters[k];
        final q = bent.firstQuad + k;
        for (var v = 0; v < 4; v++) {
          final p = (q * 4 + v) * 3;
          _positions[p] = x;
          _positions[p + 2] = z;
          final d = (q * 4 + v) * 4;
          _directions[d] = tx;
          _directions[d + 1] = tz;
        }
      }
    }
    geometry
      ..updatePositions(_positions)
      ..updateTangents(_directions);
    return true;
  }

  /// Puts every label at the height [heightOf] gives for it, in scene units
  /// like `LabelSprite.y`: for a ground that is only known while the map is
  /// drawn, such as the surface of a streamed 3D model. Returns whether any
  /// label moved by more than [tolerance].
  bool setHeights(
    double Function(LabelSprite sprite) heightOf, {
    double tolerance = 0.01,
  }) {
    var moved = false;
    for (var i = 0; i < sprites.length; i++) {
      final sprite = sprites[i];
      final height = heightOf(sprite);
      if ((height - sprite.y).abs() <= tolerance) continue;
      sprite.y = height;
      moved = true;
      // Every corner of every quad of the label.
      for (var p = _firstQuad[i] * 12 + 1; p < _firstQuad[i + 1] * 12; p += 3) {
        _positions[p] = height;
      }
    }
    if (moved) geometry.updatePositions(_positions);
    return moved;
  }

  /// When [setHeights] last ran, on the clock of whoever calls it, and the
  /// state of the ground it read then (`ChangingGround.groundChange`).
  double heightsSetAt = double.negativeInfinity;

  /// See [heightsSetAt].
  int? heightsOf;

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
      // The alpha of every corner of every quad of the label.
      for (var c = _firstQuad[i] * 16 + 3; c < _firstQuad[i + 1] * 16; c += 4) {
        _colors[c] = next;
      }
    }
    if (changed) geometry.updateColors(_colors);
    return fading;
  }

  /// Hides every label at once.
  void hideAll() {
    shown.fillRange(0, shown.length, 0);
  }
}
