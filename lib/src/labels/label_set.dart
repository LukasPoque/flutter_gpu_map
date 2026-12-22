import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';

import 'label_atlas.dart';
import 'label_placer.dart';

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

/// How the quad of a letter of bending text is laid out: on the ground,
/// turned as it is told. [bendLetters] chose the way the whole text reads;
/// `LabelQuadKind.line` would turn every letter around by itself, some of a
/// name that runs up the screen and bends one way, some the other.
const LabelQuadKind bentLetterKind = LabelQuadKind.ground;

/// Puts the quads from [firstQuad] on, one per letter and of
/// [bentLetterKind], where [bendLetters] put the letters, at the height [y].
void layLetters(
  LabelQuads quads,
  int firstQuad,
  List<(double x, double z, double tx, double tz)> letters,
  double y,
) {
  for (var k = 0; k < letters.length; k++) {
    final (x, z, tx, tz) = letters[k];
    quads
      ..moveTo(firstQuad + k, x, y, z)
      // The top of a letter is to the left of the way it reads.
      ..pointTo(firstQuad + k, -tz, tx);
  }
}

/// The vertex streams of quads of labels, as `label.fmat` reads them: four
/// corners per quad that share the anchor of their label.
class LabelQuads {
  /// Room for [count] quads, all empty.
  LabelQuads(int count)
    : positions = Float32List(count * 12),
      corners = Float32List(count * 12),
      uvs = Float32List(count * 8),
      directions = Float32List(count * 16),
      colors = Float32List(count * 16);

  /// The anchor of every corner: x, y, z.
  final Float32List positions;

  /// Every corner in logical pixels from its anchor (x right, y up), and
  /// the kind of its quad (`LabelQuadKind.index`).
  final Float32List corners;

  /// Where every corner is in the atlas.
  final Float32List uvs;

  /// The direction of every corner's quad (see `LabelIcon.direction`); the
  /// direction of its line for a quad along one.
  final Float32List directions;

  /// The opacity of every corner's quad in `r`, its fade in `a`.
  final Float32List colors;

  /// The number of quads.
  int get count => positions.length ~/ 12;

  /// Writes quad [q]: anchored at ([x], [y], [z]), from [left] to [right]
  /// and from [top] down to [bottom] (logical pixels from the anchor, y
  /// up), showing the atlas rectangle [u0], [v0] to [u1], [v1].
  void write(
    int q, {
    required double x,
    required double y,
    required double z,
    required double left,
    required double right,
    required double top,
    required double bottom,
    required double u0,
    required double v0,
    required double u1,
    required double v1,
    required LabelQuadKind kind,
    double directionX = 0,
    double directionY = 1,
    double opacity = 1,
    double fade = 0,
  }) {
    for (var v = 0; v < 4; v++) {
      final isRight = v.isOdd, isBottom = v >= 2;
      final p = (q * 4 + v) * 3;
      positions[p] = x;
      positions[p + 1] = y;
      positions[p + 2] = z;
      corners[p] = isRight ? right : left;
      corners[p + 1] = isBottom ? bottom : top;
      corners[p + 2] = kind.index.toDouble();
      final t = (q * 4 + v) * 2;
      uvs[t] = isRight ? u1 : u0;
      uvs[t + 1] = isBottom ? v1 : v0;
      final d = (q * 4 + v) * 4;
      directions[d] = directionX;
      directions[d + 1] = directionY;
      directions[d + 2] = 0;
      directions[d + 3] = 0;
      colors[d] = opacity;
      colors[d + 1] = 1;
      colors[d + 2] = 1;
      colors[d + 3] = fade;
    }
  }

  /// Moves the anchor of quad [q] to ([x], [y], [z]).
  void moveTo(int q, double x, double y, double z) {
    for (var p = q * 12; p < q * 12 + 12; p += 3) {
      positions[p] = x;
      positions[p + 1] = y;
      positions[p + 2] = z;
    }
  }

  /// Points quad [q] in direction ([x], [y]).
  void pointTo(int q, double x, double y) {
    for (var d = q * 16; d < q * 16 + 16; d += 4) {
      directions[d] = x;
      directions[d + 1] = y;
    }
  }

  /// Sets the opacity of quad [q].
  void setOpacity(int q, double opacity) {
    for (var c = q * 16; c < q * 16 + 16; c += 4) {
      colors[c] = opacity;
    }
  }

  /// Sets the fade of quad [q].
  void setFade(int q, double fade) {
    for (var c = q * 16 + 3; c < q * 16 + 16; c += 4) {
      colors[c] = fade;
    }
  }

  /// The two triangles of every quad of the labels [order], which have
  /// [per] quads each, drawn in that order: later ones over earlier ones.
  static Uint32List indicesOf(List<int> order, [int per = 1]) {
    final indices = Uint32List(order.length * per * 6);
    var o = 0;
    for (var i = 0; i < order.length; i++) {
      final first = order[i] * per * 4;
      for (var b = first; b < first + per * 4; b += 4) {
        indices[o] = b;
        indices[o + 1] = b + 2;
        indices[o + 2] = b + 1;
        indices[o + 3] = b + 1;
        indices[o + 4] = b + 2;
        indices[o + 5] = b + 3;
        o += 6;
      }
    }
    return indices;
  }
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
class LabelSet implements PlaceableLabels {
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
      quads += quadsOf(sprites[i]);
    }
    _firstQuad[sprites.length] = quads;

    final streams = _quads = LabelQuads(quads);

    for (var i = 0; i < sprites.length; i++) {
      final s = sprites[i];
      final angle = s.angle;
      // Along a line: its direction; facing the screen: upright.
      final dx = angle == null ? 0.0 : math.cos(angle);
      final dy = angle == null ? 1.0 : math.sin(angle);
      final kind = angle == null ? LabelQuadKind.screen : LabelQuadKind.line;
      var q = _firstQuad[i];
      // The icon under the text.
      final icon = s.icon;
      if (icon != null) {
        final (ix, iy) = icon.direction;
        streams.write(
          q++,
          x: s.x,
          y: s.y,
          z: s.z,
          left: -icon.anchorX,
          right: icon.width - icon.anchorX,
          top: icon.anchorY,
          bottom: icon.anchorY - icon.height,
          u0: icon.u0,
          v0: icon.v0,
          u1: icon.u1,
          v1: icon.v1,
          kind: icon.kind,
          directionX: ix,
          directionY: iy,
          opacity: icon.opacity,
        );
      }
      if (!s.hasBody) continue;
      final strips = s.strips;
      final path = s.path;
      if (strips == null || path == null) {
        streams.write(
          q,
          x: s.x,
          y: s.y,
          z: s.z,
          left: -s.anchorX,
          right: s.width - s.anchorX,
          top: s.anchorY,
          bottom: s.anchorY - s.height,
          u0: s.u0,
          v0: s.v0,
          u1: s.u1,
          v1: s.v1,
          kind: kind,
          directionX: dx,
          directionY: dy,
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
        streams.write(
          q + k,
          x: s.x,
          y: s.y,
          z: s.z,
          left: -half,
          right: half,
          top: s.anchorY,
          bottom: s.anchorY - s.height,
          u0: s.u0 + (s.u1 - s.u0) * x0 / s.width,
          v0: s.v0,
          u1: s.u0 + (s.u1 - s.u0) * x1 / s.width,
          v1: s.v1,
          kind: bentLetterKind,
          directionX: -dy,
          directionY: dx,
        );
      }
      _bent.add(_Bent(s, q, offsets, path));
    }

    geometry = MeshGeometry.fromArrays(
      positions: streams.positions,
      normals: streams.corners,
      texCoords: streams.uvs,
      tangents: streams.directions,
      colors: streams.colors,
      indices: LabelQuads.indicesOf(List.generate(quads, (i) => i)),
      storage: GeometryStorage.updatable,
    );
  }

  /// How many quads [sprite] takes: its icon, its text (one quad per
  /// letter for text that bends with its line), or the whole label.
  static int quadsOf(LabelSprite sprite) {
    final strips = sprite.strips;
    final body = !sprite.hasBody
        ? 0
        : strips != null && sprite.path != null
        ? strips.length ~/ 2
        : 1;
    return body + (sprite.icon == null ? 0 : 1);
  }

  @override
  final List<LabelSprite> sprites;

  /// The atlas.
  final Texture2D texture;

  /// The quads of all labels.
  late final MeshGeometry geometry;

  @override
  final Uint8List shown;

  final Float32List _alpha;
  final Int32List _firstQuad;
  late final LabelQuads _quads;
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
      layLetters(_quads, bent.firstQuad, letters, bent.sprite.y);
    }
    geometry
      ..updatePositions(_quads.positions)
      ..updateTangents(_quads.directions);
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
        _quads.positions[p] = height;
      }
    }
    if (moved) geometry.updatePositions(_quads.positions);
    return moved;
  }

  /// When [setHeights] last ran, on the clock of whoever calls it, and the
  /// state of the ground it read then (`ChangingGround.groundChange`).
  double heightsSetAt = double.negativeInfinity;

  /// See [heightsSetAt].
  int? heightsOf;

  @override
  late final bool overlapsFreely = sprites.every((sprite) => sprite.overlap);

  bool _fading = false;

  @override
  void placed() => _fading = true;

  @override
  bool advance(double deltaSeconds) {
    if (!_fading) return false;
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
        _quads.colors[c] = next;
      }
    }
    _fading = fading;
    if (changed) geometry.updateColors(_quads.colors);
    return fading;
  }
}
