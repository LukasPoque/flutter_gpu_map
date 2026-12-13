import 'dart:math' as math;
import 'dart:typed_data';

import 'map_terrain.dart';

/// The heights of one elevation tile, in meters.
class ElevationTile {
  /// Creates a tile of [size] by [size] heights, row by row from the north.
  ElevationTile(this.size, this.heights)
    : assert(heights.length == size * size) {
    var low = double.infinity, high = double.negativeInfinity;
    for (final h in heights) {
      if (h < low) low = h;
      if (h > high) high = h;
    }
    min = heights.isEmpty ? 0 : low;
    max = heights.isEmpty ? 0 : high;
  }

  /// Reads the heights out of the [rgba] pixels (four bytes each) of an
  /// elevation image of [width] by [height] pixels. Heights below
  /// [minElevation] are raised to it.
  factory ElevationTile.decode(
    Uint8List rgba,
    int width,
    int height,
    ElevationEncoding encoding, {
    double minElevation = double.negativeInfinity,
  }) {
    assert(width == height, 'Elevation tiles are square.');
    final size = math.min(width, height);
    final heights = Float32List(size * size);
    for (var y = 0; y < size; y++) {
      var p = y * width * 4;
      for (var x = 0; x < size; x++, p += 4) {
        final r = rgba[p], g = rgba[p + 1], b = rgba[p + 2];
        final meters = switch (encoding) {
          ElevationEncoding.terrarium => r * 256.0 + g + b / 256.0 - 32768.0,
          ElevationEncoding.mapbox =>
            -10000.0 + (r * 65536.0 + g * 256.0 + b) * 0.1,
        };
        heights[y * size + x] = meters < minElevation ? minElevation : meters;
      }
    }
    return ElevationTile(size, heights);
  }

  /// The number of heights along each side.
  final int size;

  /// The heights in meters, row by row from the north-west corner.
  final Float32List heights;

  /// The lowest height.
  late final double min;

  /// The highest height.
  late final double max;

  /// The height at ([u], [v]), both 0..1 across the tile with `v` growing
  /// south, interpolated between the four nearest pixel centers.
  double sample(double u, double v) {
    final x = (u * size - 0.5).clamp(0.0, size - 1.0);
    final y = (v * size - 0.5).clamp(0.0, size - 1.0);
    final x0 = x.floor(), y0 = y.floor();
    final x1 = x0 + 1 < size ? x0 + 1 : x0;
    final y1 = y0 + 1 < size ? y0 + 1 : y0;
    final fx = x - x0, fy = y - y0;
    final top =
        heights[y0 * size + x0] * (1 - fx) + heights[y0 * size + x1] * fx;
    final bottom =
        heights[y1 * size + x0] * (1 - fx) + heights[y1 * size + x1] * fx;
    return top * (1 - fy) + bottom * fy;
  }
}
