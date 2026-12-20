import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import '../mvt/vector_tile.dart';
import '../style/filter.dart';

/// Everything needed to paint the heatmap of one tile off the UI thread.
class HeatmapJob {
  /// Creates a job.
  HeatmapJob({
    required this.tiles,
    required this.sourceLayer,
    required this.ramp,
    this.filter,
    this.radius = 30,
    this.intensity = 1,
    this.opacity = 1,
    this.weight = 1,
    this.weightProperty,
    this.weightStops,
    this.size = 256,
    this.tileSize = 512,
    this.zoom = 0,
  }) : assert(tiles.length == 9);

  /// The decompressed vector tiles around the tile to paint, row by row
  /// from the north-west: the tile itself is `tiles[4]`. Null or empty
  /// where there is none.
  final List<Uint8List?> tiles;

  /// The source layer whose points make the heat.
  final String sourceLayer;

  /// Restricts the heat to matching features.
  final Filter? filter;

  /// The reach of a point in logical pixels at the tile's own zoom.
  final double radius;

  /// Multiplies the heat of every point.
  final double intensity;

  /// The opacity of the picture, 0 to 1.
  final double opacity;

  /// The weight of a point; with [weightProperty], the factor its
  /// property is multiplied with.
  final double weight;

  /// The feature property that weighs a point, or null for the same
  /// weight everywhere.
  final String? weightProperty;

  /// Maps the value of [weightProperty] to a weight, linearly between
  /// stops of `value, weight`. Null takes the value itself.
  final List<(double, double)>? weightStops;

  /// The colors of the heat: 256 sRGB colors with straight alpha, from
  /// none to full (see [heatmapRamp]).
  final Uint8List ramp;

  /// The side of the picture in pixels.
  final int size;

  /// The side of a tile on screen at its own zoom, in logical pixels.
  final int tileSize;

  /// The zoom of the tile, for a [filter] that reads it.
  final double zoom;
}

/// The gradient of a heatmap as 256 RGBA colors: [stops] of `heat, color`
/// with heat from 0 to 1, in rising order, blended linearly in between.
Uint8List heatmapRamp(List<(double, Color)> stops) {
  assert(stops.isNotEmpty);
  final out = Uint8List(256 * 4);
  var next = 0;
  for (var i = 0; i < 256; i++) {
    final t = i / 255;
    while (next < stops.length && stops[next].$1 <= t) {
      next++;
    }
    final Color color;
    if (next == 0) {
      color = stops.first.$2;
    } else if (next == stops.length) {
      color = stops.last.$2;
    } else {
      final (t0, c0) = stops[next - 1];
      final (t1, c1) = stops[next];
      color = Color.lerp(c0, c1, (t - t0) / (t1 - t0))!;
    }
    out[i * 4] = (color.r * 255).round();
    out[i * 4 + 1] = (color.g * 255).round();
    out[i * 4 + 2] = (color.b * 255).round();
    out[i * 4 + 3] = (color.a * 255).round();
  }
  return out;
}

double _weightOf(HeatmapJob job, MvtFeature feature) {
  final property = job.weightProperty;
  if (property == null) return job.weight;
  final raw = feature[property];
  final value = raw is num
      ? raw.toDouble()
      : raw is String
      ? double.tryParse(raw)
      : null;
  if (value == null) return 0;
  final stops = job.weightStops;
  if (stops == null || stops.isEmpty) return value * job.weight;
  if (value <= stops.first.$1) return stops.first.$2 * job.weight;
  for (var i = 1; i < stops.length; i++) {
    final (v1, w1) = stops[i];
    if (value <= v1) {
      final (v0, w0) = stops[i - 1];
      final t = v1 == v0 ? 1.0 : (value - v0) / (v1 - v0);
      return (w0 + (w1 - w0) * t) * job.weight;
    }
  }
  return stops.last.$2 * job.weight;
}

/// How much heat the points of the tiles of [job] put on every pixel of
/// its middle tile: `size * size` values, row by row from the north-west,
/// or null where there is no point within reach.
///
/// Every point spreads its weight as a bell around itself that has faded
/// out [HeatmapJob.radius] pixels away, the way MapLibre draws heatmaps;
/// the bells of all points add up.
Float32List? heatmapDensity(HeatmapJob job) {
  final size = job.size;
  // The reach of a point in pixels of the picture.
  final reach = job.radius / job.tileSize * size;
  if (reach <= 0) return null;
  final margin = math.min(reach.ceil(), size);
  final side = size + 2 * margin;
  final grid = Float32List(side * side);
  var any = false;

  for (var row = 0; row < 3; row++) {
    for (var column = 0; column < 3; column++) {
      final bytes = job.tiles[row * 3 + column];
      if (bytes == null || bytes.isEmpty) continue;
      final layer = MvtTile.decode(bytes).layers[job.sourceLayer];
      if (layer == null) continue;
      final extent = layer.extent;
      final filter = job.filter;
      for (final feature in layer.features) {
        if (filter != null && !filter.matches(feature, zoom: job.zoom)) {
          continue;
        }
        final weight = _weightOf(job, feature);
        if (weight <= 0) continue;
        for (final path in feature.decodeGeometry()) {
          for (var i = 0; i + 1 < path.length; i += 2) {
            final x = path[i], y = path[i + 1];
            // A point in the margin of a tile belongs to its neighbor.
            if (x < 0 || y < 0 || x >= extent || y >= extent) continue;
            // In pixels of the grid; a pixel's value sits in its middle.
            final gx = (x / extent + column - 1) * size + margin - 0.5;
            final gy = (y / extent + row - 1) * size + margin - 0.5;
            final x0 = gx.floor(), y0 = gy.floor();
            if (x0 < 0 || y0 < 0 || x0 + 1 >= side || y0 + 1 >= side) continue;
            final fx = gx - x0, fy = gy - y0;
            final at = y0 * side + x0;
            grid[at] += weight * (1 - fx) * (1 - fy);
            grid[at + 1] += weight * fx * (1 - fy);
            grid[at + side] += weight * (1 - fx) * fy;
            grid[at + side + 1] += weight * fx * fy;
            any = true;
          }
        }
      }
    }
  }
  if (!any) return null;

  // The bell is the product of one along x and one along y: spread the
  // weights along the rows first, then along the columns.
  final kernel = Float32List(2 * margin + 1);
  for (var i = -margin; i <= margin; i++) {
    final d = i / reach;
    kernel[i + margin] = d.abs() > 1 ? 0 : math.exp(-4.5 * d * d);
  }
  final rows = Float32List(side * size);
  for (var y = 0; y < side; y++) {
    final from = y * side;
    // Rows without a point stay empty.
    var empty = true;
    for (var x = 0; x < side; x++) {
      if (grid[from + x] != 0) {
        empty = false;
        break;
      }
    }
    if (empty) continue;
    for (var x = 0; x < size; x++) {
      var sum = 0.0;
      final start = from + x;
      for (var k = 0; k <= 2 * margin; k++) {
        sum += grid[start + k] * kernel[k];
      }
      rows[y * size + x] = sum;
    }
  }
  // 1 / sqrt(2 pi): the height of the bell MapLibre uses.
  final scale = 0.3989422804014327 * job.intensity;
  final out = Float32List(size * size);
  var heat = false;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      var sum = 0.0;
      for (var k = 0; k <= 2 * margin; k++) {
        sum += rows[(y + k) * size + x] * kernel[k];
      }
      final value = sum * scale;
      if (value > 0) heat = true;
      out[y * size + x] = value;
    }
  }
  return heat ? out : null;
}

/// Paints the heatmap of the middle tile of [job]: `size * size` sRGB
/// pixels with straight alpha, or null when the tile shows nothing.
Uint8List? buildHeatmapPixels(HeatmapJob job) {
  final density = heatmapDensity(job);
  if (density == null) return null;
  final ramp = job.ramp;
  final opacity = job.opacity.clamp(0.0, 1.0);
  final pixels = Uint8List(density.length * 4);
  var visible = false;
  for (var i = 0; i < density.length; i++) {
    final color = (density[i].clamp(0.0, 1.0) * 255).round() * 4;
    final alpha = (ramp[color + 3] * opacity).round();
    if (alpha == 0) continue;
    visible = true;
    pixels[i * 4] = ramp[color];
    pixels[i * 4 + 1] = ramp[color + 1];
    pixels[i * 4 + 2] = ramp[color + 2];
    pixels[i * 4 + 3] = alpha;
  }
  return visible ? pixels : null;
}
