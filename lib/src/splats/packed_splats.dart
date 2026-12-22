import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart'
    show GaussianSplats, SplatColorSpace, SplatData;
// Packing splats for the GPU takes a tenth of a second for a million of
// them. The public way to do it (GaussianSplats.fromData) does it on the UI
// thread; this file is the only place that reaches for the parts of it.
// ignore: implementation_imports
import 'package:flutter_scene/src/splats/splat_codec.dart'
    show
        PackedSplats,
        SplatDecodeOptions,
        packSplats,
        parseSplatFile,
        parseSplatPly;

export 'package:flutter_scene/src/splats/splat_codec.dart' show PackedSplats;

/// The highest degree of view-dependent color that [count] splats have room
/// for in one texture, no higher than [degree].
int fittingShDegree(int count, int degree) {
  const texels = 4096 * 4096;
  if (count * 8 > texels) degree = math.min(degree, 1);
  if (count * 4 > texels) degree = 0;
  return degree;
}

/// Lays [splats] out as the GPU reads them; for an isolate.
PackedSplats packForGpu(SplatData splats) => packSplats(finiteSplats(splats));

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

/// The splats of [packed], ready to be drawn.
GaussianSplats drawableSplats(
  PackedSplats packed, {
  required SplatColorSpace colorSpace,
}) =>
    // ignore: invalid_use_of_internal_member
    GaussianSplats.fromPacked(packed, colorSpace: colorSpace);
