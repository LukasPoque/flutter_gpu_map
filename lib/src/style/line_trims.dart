import 'package:flutter/foundation.dart';

import 'map_style.dart';
import 'style_layer.dart';

/// How many trimmed line styles one map layer can have: the flat material
/// holds the ranges of eight.
const int maxTrimSlots = 8;

/// For every layer of [layers] its trim slot: the place of its range among
/// the trims the flat material knows. -1 for a layer without a trim, and
/// for trimmed line styles past [maxTrimSlots].
List<int> trimSlotsOf(List<StyleLayer> layers) {
  var next = 0;
  return [
    for (final layer in layers)
      if (layer is LineStyle && layer.trim != null && next < maxTrimSlots)
        next++
      else
        -1,
  ];
}

/// The ranges of the trimmed line styles of [layers] as the flat material
/// reads them: a 4 by 4 matrix, column by column, with the start and end
/// of slot `s` at `2 * s` and `2 * s + 1`, in order and within 0 to 1.
Float64List trimRangesOf(List<StyleLayer> layers) {
  final out = Float64List(16);
  final slots = trimSlotsOf(layers);
  for (var i = 0; i < layers.length; i++) {
    final slot = slots[i];
    if (slot < 0) continue;
    final (a, b) = (layers[i] as LineStyle).trim!;
    out[2 * slot] = (a < b ? a : b).clamp(0.0, 1.0);
    out[2 * slot + 1] = (a < b ? b : a).clamp(0.0, 1.0);
  }
  return out;
}

/// Whether [a] and [b] draw the same tiles and differ at most in the
/// values of their trims, which the flat material takes every frame.
bool onlyTrimsDiffer(MapStyle a, MapStyle b) =>
    a.source == b.source &&
    a.background == b.background &&
    a.sprite == b.sprite &&
    identical(a.images, b.images) &&
    a.fontFamily == b.fontFamily &&
    listEquals(a.fontFamilyFallback, b.fontFamilyFallback) &&
    sameLayersButTrims(a.layers, b.layers);
