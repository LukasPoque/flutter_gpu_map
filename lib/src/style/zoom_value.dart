import 'dart:math' as math;
import 'dart:ui' show Color;

import 'equality.dart';

import 'package:flutter/foundation.dart';

double _interpolationFactor(double zoom, double z0, double z1, double base) {
  final span = z1 - z0;
  if (span <= 0) return 0;
  final progress = zoom - z0;
  if (base == 1) return progress / span;
  return (math.pow(base, progress) - 1) / (math.pow(base, span) - 1);
}

/// A number that may change with the map's zoom level, such as a line width.
///
/// ```dart
/// const ZoomDouble(2)                                   // always 2
/// const ZoomDouble.stops([(5, 0.5), (14, 4), (18, 20)], base: 1.4)
/// ```
@immutable
class ZoomDouble {
  /// A value that is the same at every zoom.
  const ZoomDouble(double value) : _value = value, _stops = null, base = 1;

  /// A value interpolated between zoom [stops], each a `(zoom, value)` pair,
  /// in ascending zoom order. Below the first stop and above the last, the
  /// nearest stop's value applies.
  ///
  /// [base] shapes the curve between stops: 1 is linear, larger values grow
  /// faster toward the higher zoom (2 doubles per zoom level, which keeps a
  /// width constant in meters).
  const ZoomDouble.stops(List<(double, double)> stops, {this.base = 1})
    : _stops = stops,
      _value = 0;

  final double _value;
  final List<(double, double)>? _stops;

  /// The exponential base of the interpolation between stops.
  final double base;

  /// Whether the value is the same at every zoom.
  bool get isConstant => _stops == null || _stops.length < 2;

  /// Evaluates the value at [zoom].
  double at(double zoom) {
    final stops = _stops;
    if (stops == null) return _value;
    if (stops.isEmpty) return 0;
    double? z0, v0;
    for (final (z, v) in stops) {
      if (zoom <= z) {
        if (z0 == null) return v;
        final t = _interpolationFactor(zoom, z0, z, base);
        return v0! + (v - v0) * t;
      }
      z0 = z;
      v0 = v;
    }
    return v0!;
  }

  /// The largest value over the zoom range [from]..[to].
  double maxOver(double from, double to) {
    var m = math.max(at(from), at(to));
    final stops = _stops;
    if (stops != null) {
      for (final (z, v) in stops) {
        if (z > from && z < to) m = math.max(m, v);
      }
    }
    return m;
  }

  @override
  String toString() =>
      _stops == null ? 'ZoomDouble($_value)' : 'ZoomDouble.stops($_stops)';

  @override
  bool operator ==(Object other) =>
      other is ZoomDouble &&
      other._value == _value &&
      other.base == base &&
      deepEquals(other._stops, _stops);

  @override
  int get hashCode => Object.hash(_value, base, deepHash(_stops));
}

/// A color that may change with the map's zoom level.
@immutable
class ZoomColor {
  /// A color that is the same at every zoom.
  const ZoomColor(Color value) : _value = value, _stops = null;

  /// A color interpolated linearly between zoom [stops], each a
  /// `(zoom, color)` pair, in ascending zoom order.
  const ZoomColor.stops(List<(double, Color)> stops)
    : _stops = stops,
      _value = const Color(0x00000000);

  final Color _value;
  final List<(double, Color)>? _stops;

  /// Evaluates the color at [zoom].
  Color at(double zoom) {
    final stops = _stops;
    if (stops == null) return _value;
    if (stops.isEmpty) return _value;
    double? z0;
    Color? c0;
    for (final (z, c) in stops) {
      if (zoom <= z) {
        if (z0 == null) return c;
        final t = _interpolationFactor(zoom, z0, z, 1);
        return Color.lerp(c0, c, t)!;
      }
      z0 = z;
      c0 = c;
    }
    return c0!;
  }

  @override
  String toString() =>
      _stops == null ? 'ZoomColor($_value)' : 'ZoomColor.stops($_stops)';

  @override
  bool operator ==(Object other) =>
      other is ZoomColor &&
      other._value == _value &&
      deepEquals(other._stops, _stops);

  @override
  int get hashCode => Object.hash(_value, deepHash(_stops));
}
