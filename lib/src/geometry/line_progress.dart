import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import '../render/color_space.dart';

/// The property of a piece of a line in a tile that says how far along the
/// whole line the piece starts, from 0 to 1. Only lines whose whole length
/// is known have it: those of data of your own.
const lineStartProperty = r'$start';

/// The property of a piece of a line in a tile that says how far along the
/// whole line the piece ends.
const lineEndProperty = r'$end';

/// The property of a piece of a line in a tile that holds the colors given
/// for the points of the line, as [encodeColorStops] writes them.
const lineColorsProperty = r'$colors';

/// The property of a piece of a line in a tile that says how far along the
/// whole line the places of the piece are, as [encodeProgress] writes it:
/// only of a piece whose own length does not tell well enough.
const lineAlongProperty = r'$along';

/// Colors by how far along a line they are: stops in ascending order of
/// progress, with the colors (in their own space, sRGB) mixed in between.
/// Two stops at the same progress make a sudden change; the later one
/// holds from there on.
class ColorStops {
  /// Creates stops from their progress and their `r, g, b, a` (0 to 1,
  /// four numbers per stop).
  ColorStops(this.progress, this.rgba)
    : assert(rgba.length == progress.length * 4);

  /// Creates stops from `(progress, color)` pairs.
  factory ColorStops.of(List<(double, Color)> stops) {
    final progress = Float64List(stops.length);
    final rgba = Float32List(stops.length * 4);
    for (var i = 0; i < stops.length; i++) {
      final (at, color) = stops[i];
      progress[i] = at;
      rgba
        ..[i * 4] = color.r
        ..[i * 4 + 1] = color.g
        ..[i * 4 + 2] = color.b
        ..[i * 4 + 3] = color.a;
    }
    return ColorStops(progress, rgba);
  }

  /// Where the stops are.
  final Float64List progress;

  /// Their colors, `r, g, b, a` from 0 to 1.
  final Float32List rgba;

  /// Writes the color at [at] into [out] (`r, g, b, a`): the first color
  /// before the first stop, the last one after the last.
  void sample(double at, List<double> out) {
    final n = progress.length;
    if (n == 0) {
      out.setAll(0, const [0.0, 0.0, 0.0, 0.0]);
      return;
    }
    // The first stop beyond [at].
    var low = 0, high = n;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (progress[middle] > at) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    if (low == 0 || low == n) {
      final i = low == 0 ? 0 : n - 1;
      for (var c = 0; c < 4; c++) {
        out[c] = rgba[i * 4 + c];
      }
      return;
    }
    final i = low - 1;
    final span = progress[low] - progress[i];
    final t = span > 0 ? (at - progress[i]) / span : 1.0;
    for (var c = 0; c < 4; c++) {
      out[c] = rgba[i * 4 + c] + (rgba[low * 4 + c] - rgba[i * 4 + c]) * t;
    }
  }

  /// The color at [at].
  Color colorAt(double at) {
    final out = List<double>.filled(4, 0);
    sample(at, out);
    return Color.from(alpha: out[3], red: out[0], green: out[1], blue: out[2]);
  }

  /// Where a line colored by these stops needs corners of its own: at
  /// every stop, and in between where the color changes so much that
  /// mixing it as light (which the vertex colors do) would look other than
  /// mixing it as the style does, at most [step] of a channel apart.
  Float64List breaks({double step = 0.125}) {
    final out = <double>[];
    for (var i = 0; i < progress.length; i++) {
      out.add(progress[i]);
      if (i + 1 == progress.length) break;
      final span = progress[i + 1] - progress[i];
      if (!(span > 0)) continue;
      var change = 0.0;
      for (var c = 0; c < 4; c++) {
        change = math.max(
          change,
          (rgba[(i + 1) * 4 + c] - rgba[i * 4 + c]).abs(),
        );
      }
      final pieces = (change / step).ceil();
      for (var k = 1; k < pieces; k++) {
        out.add(progress[i] + span * k / pieces);
      }
    }
    return Float64List.fromList(out);
  }
}

/// [progress] and [colors] of the stops of a line, in the few characters
/// a property of a tile can hold: for each stop its progress (32-bit
/// float) and its color (ARGB), in base64.
String encodeColorStops(List<double> progress, List<Color> colors) {
  final bytes = ByteData(progress.length * 8);
  for (var i = 0; i < progress.length; i++) {
    bytes
      ..setFloat32(i * 8, progress[i], Endian.little)
      ..setUint32(i * 8 + 4, colors[i].toARGB32(), Endian.little);
  }
  return base64.encode(bytes.buffer.asUint8List());
}

/// The stops [encodeColorStops] wrote, or null when [code] is not such.
ColorStops? decodeColorStops(String code) {
  final Uint8List raw;
  try {
    raw = base64.decode(code);
  } on FormatException {
    return null;
  }
  if (raw.isEmpty || raw.length % 8 != 0) return null;
  final bytes = ByteData.sublistView(raw);
  final n = raw.length ~/ 8;
  final progress = Float64List(n);
  final rgba = Float32List(n * 4);
  for (var i = 0; i < n; i++) {
    progress[i] = bytes.getFloat32(i * 8, Endian.little);
    final argb = bytes.getUint32(i * 8 + 4, Endian.little);
    rgba
      ..[i * 4] = ((argb >> 16) & 0xFF) / 255
      ..[i * 4 + 1] = ((argb >> 8) & 0xFF) / 255
      ..[i * 4 + 2] = (argb & 0xFF) / 255
      ..[i * 4 + 3] = ((argb >> 24) & 0xFF) / 255;
  }
  return ColorStops(progress, rgba);
}

/// How far along the whole line the points of a piece of it are, for a
/// property of a tile: pairs of the share of the length of the piece and the
/// progress there (32-bit floats), in base64. [points] are the piece
/// (interleaved `x, y`), [values] the progress of each.
///
/// Null when going by the distance along the piece from its first to its
/// last value is no more than [slack] units off anywhere. It is where the
/// line was simplified or snapped to the grid of the tile, and a part of it
/// was more tangled than the rest.
String? encodeProgress(
  List<double> points,
  List<double> values, {
  double slack = 4,
}) {
  final n = values.length;
  if (n < 3) return null;
  final lengths = Float64List(n);
  for (var i = 1; i < n; i++) {
    final dx = points[i * 2] - points[i * 2 - 2];
    final dy = points[i * 2 + 1] - points[i * 2 - 1];
    lengths[i] = lengths[i - 1] + math.sqrt(dx * dx + dy * dy);
  }
  final total = lengths[n - 1], span = values[n - 1] - values[0];
  if (!(total > 0) || span == 0) return null;
  bool strays(int from, int to) {
    final share = (values[to] - values[from]) / span * total;
    return (lengths[to] - lengths[from] - share).abs() > slack;
  }

  var any = false;
  for (var i = 1; !any && i < n - 1; i++) {
    any = strays(0, i);
  }
  if (!any) return null;
  // A pair wherever the two have come apart by half of that.
  final at = <int>[0];
  slack /= 2;
  for (var i = 1; i < n - 1; i++) {
    if (!strays(at.last, i)) continue;
    if (at.last != i - 1) at.add(i - 1);
    at.add(i);
  }
  at.add(n - 1);
  final bytes = ByteData(at.length * 8);
  for (var i = 0; i < at.length; i++) {
    bytes
      ..setFloat32(i * 8, lengths[at[i]] / total, Endian.little)
      ..setFloat32(i * 8 + 4, values[at[i]], Endian.little);
  }
  return base64.encode(bytes.buffer.asUint8List());
}

/// The pairs [encodeProgress] wrote: the shares of the length and the
/// progress there. Null when [code] is not such.
({Float64List shares, Float64List values})? decodeProgress(String code) {
  final Uint8List raw;
  try {
    raw = base64.decode(code);
  } on FormatException {
    return null;
  }
  if (raw.length < 16 || raw.length % 8 != 0) return null;
  final bytes = ByteData.sublistView(raw);
  final n = raw.length ~/ 8;
  final shares = Float64List(n), values = Float64List(n);
  for (var i = 0; i < n; i++) {
    shares[i] = bytes.getFloat32(i * 8, Endian.little);
    values[i] = bytes.getFloat32(i * 8 + 4, Endian.little);
  }
  return (shares: shares, values: values);
}

/// For every point of [line] (interleaved `x, z`) how far along the whole
/// line it is, for a piece of line that runs from progress [start] to
/// [end]: in proportion to the distance along the piece, or between the
/// pairs of [known] where there are any.
Float64List progressAlong(
  Float64List line,
  double start,
  double end, {
  ({Float64List shares, Float64List values})? known,
}) {
  final n = line.length ~/ 2;
  final out = Float64List(n);
  var total = 0.0;
  for (var i = 1; i < n; i++) {
    final dx = line[i * 2] - line[i * 2 - 2];
    final dz = line[i * 2 + 1] - line[i * 2 - 1];
    total += math.sqrt(dx * dx + dz * dz);
    out[i] = total;
  }
  var k = 1;
  for (var i = 0; i < n; i++) {
    final share = total > 0 ? out[i] / total : 0.0;
    if (known == null || i == 0 || i == n - 1) {
      out[i] = start + (end - start) * share;
      continue;
    }
    final (:shares, :values) = known;
    while (k < shares.length - 1 && shares[k] < share) {
      k++;
    }
    final span = shares[k] - shares[k - 1];
    final t = span > 0 ? ((share - shares[k - 1]) / span).clamp(0.0, 1.0) : 1.0;
    out[i] = values[k - 1] + (values[k] - values[k - 1]) * t;
  }
  return out;
}

/// The index of the first of [at] (ascending) beyond [value].
int _firstBeyond(Float64List at, double value) {
  var first = 0, last = at.length;
  while (first < last) {
    final middle = (first + last) >> 1;
    if (at[middle] > value) {
      last = middle;
    } else {
      first = middle + 1;
    }
  }
  return first;
}

/// How close to a break a point of a line counts as being at it.
const _atBreak = 1e-9;

/// [line] (interleaved `x, z`) with a point of its own wherever one of
/// [at] (ascending) lies between two of its points by [progress], and the
/// progress of every point of the result.
///
/// A value that is twice in [at] is a sudden change of color: the line gets
/// a point just before it too, also where the change is at a point the line
/// already has.
({Float64List line, Float64List progress}) splitAt(
  Float64List line,
  Float64List progress,
  Float64List at,
) {
  final n = progress.length;
  if (at.isNotEmpty) {
    // A point that is at a break but for rounding is at it: a piece of line
    // between the two would have no direction to speak of.
    progress = Float64List.fromList(progress);
    for (var i = 0; i < n; i++) {
      final k = _firstBeyond(at, progress[i] - _atBreak);
      if (k < at.length && at[k] <= progress[i] + _atBreak) {
        progress[i] = at[k];
      }
    }
  }
  final points = <double>[];
  final values = <double>[];
  for (var i = 0; i < n; i++) {
    points
      ..add(line[i * 2])
      ..add(line[i * 2 + 1]);
    values.add(progress[i]);
    if (i + 1 == n || at.isEmpty) continue;
    final p0 = progress[i], p1 = progress[i + 1];
    if (p0 == p1) continue;
    final low = math.min(p0, p1), high = math.max(p0, p1);
    final first = _firstBeyond(at, low);
    final inside = <double>[
      for (var k = first; k < at.length && at[k] < high; k++) at[k],
    ];
    if (p0 > p1) inside.setAll(0, inside.reversed.toList());
    final dx = line[i * 2 + 2] - line[i * 2];
    final dz = line[i * 2 + 3] - line[i * 2 + 1];
    final length = math.sqrt(dx * dx + dz * dz);
    var before = 0.0;
    for (var k = 0; k < inside.length; k++) {
      final value = inside[k];
      var t = (value - p0) / (p1 - p0);
      var at = value;
      if (k + 1 < inside.length && inside[k + 1] == value) {
        // Two stops at one place: a sudden change. The first point stands
        // a millimeter before it with the color of the side it comes from;
        // two points at one place would be one.
        t -= math.min(1e-3 / length, (t - before) / 2);
        at = p0 < p1 ? value - 1e-9 : value + 1e-9;
      }
      before = t;
      points
        ..add(line[i * 2] + dx * t)
        ..add(line[i * 2 + 1] + dz * t);
      values.add(at);
    }
    // A sudden change at the end of this piece: the piece keeps the color
    // of its own side up to there.
    final beyond = _firstBeyond(at, p1);
    if (p0 < p1 && beyond > 1 && at[beyond - 2] == p1) {
      final t = 1 - math.min(1e-3 / length, (1 - before) / 2);
      points
        ..add(line[i * 2] + dx * t)
        ..add(line[i * 2 + 1] + dz * t);
      values.add(p1 - _atBreak);
    }
  }
  return (
    line: Float64List.fromList(points),
    progress: Float64List.fromList(values),
  );
}

/// The linear `r, g, b, a` of [stops] at every point of [progress], with
/// the alpha times [opacity]: the vertex colors of a line.
Float32List linearColorsAt(
  ColorStops stops,
  Float64List progress,
  double opacity,
) {
  final out = Float32List(progress.length * 4);
  final color = List<double>.filled(4, 0);
  for (var i = 0; i < progress.length; i++) {
    stops.sample(progress[i], color);
    out
      ..[i * 4] = srgbToLinear(color[0])
      ..[i * 4 + 1] = srgbToLinear(color[1])
      ..[i * 4 + 2] = srgbToLinear(color[2])
      ..[i * 4 + 3] = color[3] * opacity;
  }
  return out;
}
