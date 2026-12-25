import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show SplatData;
// Packing splats for the GPU takes a tenth of a second for a million of
// them. The public way to do it (GaussianSplats.fromData) does it on the UI
// thread; this file is the only place that reaches for the parts of it.
// ignore: implementation_imports
import 'package:flutter_scene/src/splats/splat_codec.dart'
    show SplatDecodeOptions, packSplats, parseSplatFile, parseSplatPly;
import 'package:vector_math/vector_math.dart' show Aabb3;

/// The highest degree of view-dependent color that [count] splats have room
/// for in one texture, no higher than [degree].
int fittingShDegree(int count, int degree) {
  const texels = 4096 * 4096;
  if (count * 8 > texels) degree = math.min(degree, 1);
  if (count * 4 > texels) degree = 0;
  return degree;
}

/// Splats laid out as the engine's shader reads them, and what the map still
/// needs of them once they are on the GPU.
class PackedSplats {
  /// Creates the splats of a file or a tile, ready for the GPU.
  PackedSplats({
    required this.data,
    required this.bounds,
    required this.texels,
    required this.width,
    required this.height,
    required this.shDegree,
    this.shTexels,
    this.shWidth = 0,
    this.shHeight = 0,
    this.shStride = 0,
  });

  /// Where the splats are and how large: for sorting, hits and the ground
  /// under them. Their colors are not in it.
  final SplatData data;

  /// The box around the splats.
  final Aabb3? bounds;

  /// The picture that holds the splats, 32-bit floats, and its size.
  final Float32List texels;

  /// The size of the picture in [texels].
  final int width, height;

  /// The degree of the view-dependent color.
  final int shDegree;

  /// The picture that holds the view-dependent color as 16-bit floats: they
  /// are small numbers, and in 32 bits they would take twice the memory of
  /// the splats themselves.
  final Uint16List? shTexels;

  /// The size of the picture in [shTexels], and its pixels for each splat.
  final int shWidth, shHeight, shStride;

  /// The bytes the splats take on the GPU, with the order they are drawn in.
  int get gpuBytes =>
      texels.lengthInBytes + (shTexels?.lengthInBytes ?? 0) + data.count * 12;
}

/// Lays [splats] out as the GPU reads them; for an isolate.
PackedSplats packForGpu(SplatData splats) {
  final whole = finiteSplats(splats);
  final packed = packSplats(whole);
  return PackedSplats(
    data: SplatData(
      count: whole.count,
      positions: whole.positions,
      scales: whole.scales,
      rotations: whole.rotations,
      opacities: whole.opacities,
      // Only the GPU needs the colors. A list of this length has to be here,
      // so it is one that is here anyway.
      colors: whole.positions,
    ),
    bounds: whole.computeBounds(),
    texels: packed.paramsTexels,
    width: packed.paramsWidth,
    height: packed.paramsHeight,
    shDegree: whole.shDegree,
    shTexels: switch (packed.shTexels) {
      final texels? => halfFloats(texels),
      null => null,
    },
    shWidth: packed.shWidth,
    shHeight: packed.shHeight,
    shStride: packed.shStride,
  );
}

/// [values] as 16-bit floats, rounded to the nearest. What is too large for
/// them becomes the largest there is, 65504.
Uint16List halfFloats(Float32List values) {
  final bits = Uint32List.sublistView(values);
  final halves = Uint16List(values.length);
  for (var i = 0; i < bits.length; i++) {
    final bit = bits[i];
    final sign = bit >> 16 & 0x8000;
    final exponent = (bit >> 23 & 0xff) - 112;
    var mantissa = bit & 0x7fffff;
    int half;
    if (exponent >= 31) {
      half = 0x7bff;
    } else if (exponent > 0) {
      half = math.min(
        (exponent << 10) + (mantissa >> 13) + (mantissa >> 12 & 1),
        0x7bff,
      );
    } else if (exponent < -10) {
      half = 0;
    } else {
      // Too small for a leading one: the number itself, in 1024ths.
      mantissa |= 0x800000;
      final shift = 14 - exponent;
      half = (mantissa >> shift) + (mantissa >> (shift - 1) & 1);
    }
    halves[i] = sign | half;
  }
  return halves;
}

/// [splats] without those that are nowhere: broken numbers in a file, which
/// the sorting cannot put in an order.
SplatData finiteSplats(SplatData splats) {
  final p = splats.positions, s = splats.scales, q = splats.rotations;
  bool isWhole(int i) {
    final i3 = i * 3, i4 = i * 4;
    // A sum is only finite when all of it is.
    return (p[i3].abs() +
            p[i3 + 1].abs() +
            p[i3 + 2].abs() +
            s[i3].abs() +
            s[i3 + 1].abs() +
            s[i3 + 2].abs() +
            q[i4].abs() +
            q[i4 + 1].abs() +
            q[i4 + 2].abs() +
            q[i4 + 3].abs())
        .isFinite;
  }

  final whole = [
    for (var i = 0; i < splats.count; i++)
      if (isWhole(i)) i,
  ];
  if (whole.length == splats.count) return splats;
  Float32List pick(Float32List from, int size) {
    final out = Float32List(whole.length * size);
    for (var to = 0; to < whole.length; to++) {
      out.setRange(to * size, (to + 1) * size, from, whole[to] * size);
    }
    return out;
  }

  final sh = splats.sh;
  return SplatData(
    count: whole.length,
    positions: pick(p, 3),
    scales: pick(s, 3),
    rotations: pick(q, 4),
    colors: pick(splats.colors, 3),
    opacities: pick(splats.opacities, 1),
    sh: sh == null
        ? null
        : pick(sh, SplatData.shRestCoeffCount(splats.shDegree) * 3),
    shDegree: splats.shDegree,
  );
}

/// The splats of a `.ply` file as the training writes it.
SplatData parsePlySplats(Uint8List bytes, {required int maxShDegree}) =>
    parseSplatPly(bytes, options: SplatDecodeOptions(maxShDegree: maxShDegree));

/// The splats of a `.splat` file.
SplatData parseRawSplats(Uint8List bytes) => parseSplatFile(bytes);
