import 'dart:math' as math;
import 'dart:ui' show Color;

import 'equality.dart';
import 'expression.dart';
import 'expression_eval.dart';
import '../mvt/vector_tile.dart';

import 'package:flutter/foundation.dart';

double _interpolationFactor(double zoom, double z0, double z1, double base) {
  final span = z1 - z0;
  if (span <= 0) return 0;
  final progress = zoom - z0;
  if (base == 1) return progress / span;
  return (math.pow(base, progress) - 1) / (math.pow(base, span) - 1);
}

/// A number that may change with the map's zoom level, such as a line width,
/// or that is worked out for each feature by an [Expression].
///
/// ```dart
/// const ZoomDouble(2)                                   // always 2
/// const ZoomDouble.stops([(5, 0.5), (14, 4), (18, 20)], base: 1.4)
/// ZoomDouble.expression(Expression.get('lanes') * 2, fallback: 1)
/// ```
@immutable
class ZoomDouble {
  /// A value that is the same at every zoom.
  const ZoomDouble(double value)
    : _value = value,
      _stops = null,
      base = 1,
      expression = null;

  /// A value interpolated between zoom [stops], each a `(zoom, value)` pair,
  /// in ascending zoom order. Below the first stop and above the last, the
  /// nearest stop's value applies.
  ///
  /// [base] shapes the curve between stops: 1 is linear, larger values grow
  /// faster toward the higher zoom (2 doubles per zoom level, which keeps a
  /// width constant in meters).
  const ZoomDouble.stops(List<(double, double)> stops, {this.base = 1})
    : _stops = stops,
      _value = 0,
      expression = null;

  /// A value worked out by [expression] for every feature, at the zoom
  /// it is drawn at: from the feature's properties, its feature state, or
  /// the zoom alone. Where the expression gives no number (a property is
  /// missing, a text is not a number), the value is [fallback].
  ///
  /// Values that depend on the zoom are worked out at the zoom of a tile
  /// and one level closer, and change smoothly in between, as stops do.
  const ZoomDouble.expression(Expression this.expression, {double fallback = 0})
    : _value = fallback,
      _stops = null,
      base = 1;

  final double _value;
  final List<(double, double)>? _stops;

  /// The exponential base of the interpolation between stops.
  final double base;

  /// The expression the value is worked out by, or null for a value of
  /// the zoom alone.
  final Expression? expression;

  /// The value of an [expression] where it gives no number.
  double get fallback => _value;

  /// Whether the value is the same at every zoom and for every feature.
  bool get isConstant =>
      expression == null && (_stops == null || _stops.length < 2);

  /// Whether the value differs from feature to feature: an [expression]
  /// that reads the feature.
  bool get dependsOnFeature => expression?.dependsOnFeature ?? false;

  /// Evaluates the value at [zoom]. An [expression] that depends on the
  /// feature is worked out for a feature without properties; see
  /// [valueFor].
  double at(double zoom) {
    final expression = this.expression;
    if (expression != null) {
      return compiledExpression(expression).number(null, zoom, _value);
    }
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

  /// Evaluates the value for [feature] at [zoom].
  double valueFor(MvtFeature feature, double zoom) {
    final expression = this.expression;
    if (expression == null) return at(zoom);
    return compiledExpression(expression).number(feature, zoom, _value);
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
  String toString() => expression != null
      ? 'ZoomDouble.expression($expression, fallback: $_value)'
      : _stops == null
      ? 'ZoomDouble($_value)'
      : 'ZoomDouble.stops($_stops)';

  @override
  bool operator ==(Object other) =>
      other is ZoomDouble &&
      other._value == _value &&
      other.base == base &&
      other.expression == expression &&
      deepEquals(other._stops, _stops);

  @override
  int get hashCode => Object.hash(_value, base, expression, deepHash(_stops));
}

/// A color that may change with the map's zoom level, or that is worked
/// out for each feature by an [Expression].
///
/// ```dart
/// const ZoomColor(Color(0xFF3388FF))
/// ZoomColor.expression(Expression.interpolate(Expression.get('height'), [
///   (0, Color(0xFFDDDDDD)),
///   (100, Color(0xFFCC3333)),
/// ]))
/// ```
@immutable
class ZoomColor {
  /// A color that is the same at every zoom.
  const ZoomColor(Color value)
    : _value = value,
      _stops = null,
      expression = null;

  /// A color interpolated linearly between zoom [stops], each a
  /// `(zoom, color)` pair, in ascending zoom order.
  const ZoomColor.stops(List<(double, Color)> stops)
    : _stops = stops,
      _value = const Color(0x00000000),
      expression = null;

  /// A color worked out by [expression] for every feature, at the zoom it
  /// is drawn at. The expression gives a color, or a CSS color as a text
  /// (`#ff8800`, `hsl(30, 100%, 50%)`); where it gives neither, the color
  /// is [fallback].
  const ZoomColor.expression(
    Expression this.expression, {
    Color fallback = const Color(0xFF000000),
  }) : _value = fallback,
       _stops = null;

  final Color _value;
  final List<(double, Color)>? _stops;

  /// The expression the color is worked out by, or null for a color of
  /// the zoom alone.
  final Expression? expression;

  /// The color of an [expression] where it gives no color.
  Color get fallback => _value;

  /// Whether the color differs from feature to feature: an [expression]
  /// that reads the feature.
  bool get dependsOnFeature => expression?.dependsOnFeature ?? false;

  /// Evaluates the color at [zoom]. An [expression] that depends on the
  /// feature is worked out for a feature without properties; see
  /// [valueFor].
  Color at(double zoom) {
    final expression = this.expression;
    if (expression != null) {
      return compiledColorExpression(expression).color(null, zoom, _value);
    }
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

  /// Evaluates the color for [feature] at [zoom].
  Color valueFor(MvtFeature feature, double zoom) {
    final expression = this.expression;
    if (expression == null) return at(zoom);
    return compiledColorExpression(expression).color(feature, zoom, _value);
  }

  @override
  String toString() => expression != null
      ? 'ZoomColor.expression($expression, fallback: $_value)'
      : _stops == null
      ? 'ZoomColor($_value)'
      : 'ZoomColor.stops($_stops)';

  @override
  bool operator ==(Object other) =>
      other is ZoomColor &&
      other._value == _value &&
      other.expression == expression &&
      deepEquals(other._stops, _stops);

  @override
  int get hashCode => Object.hash(_value, expression, deepHash(_stops));
}
