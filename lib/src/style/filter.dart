import 'package:flutter/foundation.dart';
import 'equality.dart';

import '../mvt/vector_tile.dart';
import 'expression.dart';
import 'expression_eval.dart';
import 'levels.dart';

/// Selects which features of a source layer a style layer draws.
///
/// Filters are plain immutable data, so a style can be sent to a background
/// isolate.
///
/// ```dart
/// Filter.all([
///   Filter.isIn('class', ['primary', 'secondary']),
///   Filter.notEq('brunnel', 'tunnel'),
/// ])
/// ```
@immutable
sealed class Filter {
  const Filter();

  /// Matches features whose property [key] equals [value].
  const factory Filter.eq(String key, Object value) = _Equals;

  /// Matches features whose property [key] is absent or differs from [value].
  const factory Filter.notEq(String key, Object value) = _NotEquals;

  /// Matches features whose property [key] is one of [values].
  const factory Filter.isIn(String key, List<Object> values) = _In;

  /// Matches features whose property [key] is absent or not in [values].
  const factory Filter.notIn(String key, List<Object> values) = _NotIn;

  /// Matches features that have property [key].
  const factory Filter.has(String key) = _Has;

  /// Matches features that lack property [key].
  const factory Filter.notHas(String key) = _NotHas;

  /// Matches features whose numeric property [key] is below [value].
  const factory Filter.lt(String key, num value) = _LessThan;

  /// Matches features whose numeric property [key] is at most [value].
  const factory Filter.lte(String key, num value) = _LessOrEqual;

  /// Matches features whose numeric property [key] is above [value].
  const factory Filter.gt(String key, num value) = _GreaterThan;

  /// Matches features whose numeric property [key] is at least [value].
  const factory Filter.gte(String key, num value) = _GreaterOrEqual;

  /// Matches features with the given geometry [type].
  const factory Filter.geometry(GeometryType type) = _Geometry;

  /// Matches features that pass every one of [filters].
  const factory Filter.all(List<Filter> filters) = _All;

  /// Matches features that pass at least one of [filters].
  const factory Filter.any(List<Filter> filters) = _Any;

  /// Matches features that do not pass [filter].
  const factory Filter.not(Filter filter) = _Not;

  /// Matches features on [level] of a building: those whose property [key]
  /// names that level, as OpenStreetMap writes levels. A feature on several
  /// levels (`0;1`, or the range `-1-2`) matches each of them; levels are
  /// compared as numbers, so `1`, `1.0` and the number 1 are one level.
  /// Features without a level match no level.
  ///
  /// ```dart
  /// FillStyle(id: 'rooms', filter: Filter.onLevel('1'))
  /// ```
  ///
  /// A `MapFloorController` holds the level a floor switcher shows.
  const factory Filter.onLevel(String level, {String key}) = _OnLevel;

  /// Matches features whose feature state (see
  /// `MapController.setFeatureState`) has [key] set to [value]: by default
  /// `true`, for a flag such as `hover` or `selected`.
  ///
  /// ```dart
  /// FillStyle(id: 'selected', filter: Filter.state('selected'), ...)
  /// ```
  const factory Filter.state(String key, [Object value]) = _State;

  /// Matches features for which [expression] is true, as a filter of a
  /// MapLibre style does: features for which it is false, not a boolean,
  /// or an error are left out.
  ///
  /// ```dart
  /// Filter.expression(
  ///   (Expression.get('height') - Expression.get('min_height'))
  ///       .greaterThan(20),
  /// )
  /// ```
  const factory Filter.expression(Expression expression) = _ExpressionFilter;

  /// Whether [feature] passes this filter, on a tile drawn at [zoom] (for
  /// a [Filter.expression] that reads the zoom).
  bool matches(MvtFeature feature, {double zoom = 0});

  /// Whether this filter looks at the feature state of a feature: tiles of
  /// a layer with such a filter are built again when a state changes.
  bool get readsState => _parts.any(
    (part) =>
        part is Filter && part.readsState ||
        part is List && part.any((p) => p is Filter && p.readsState),
  );

  /// What the filter is made of: two filters of the same kind made of equal
  /// parts are equal.
  List<Object?> get _parts;

  @override
  bool operator ==(Object other) =>
      other is Filter &&
      other.runtimeType == runtimeType &&
      deepEquals(other._parts, _parts);

  @override
  int get hashCode => Object.hash(runtimeType, deepHash(_parts));
}

bool _looseEquals(Object? a, Object b) {
  if (a == null) return false;
  if (a is num && b is num) return a == b;
  return a == b;
}

class _Equals extends Filter {
  const _Equals(this.key, this.value);
  final String key;
  final Object value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) =>
      _looseEquals(feature[key], value);
}

class _NotEquals extends Filter {
  const _NotEquals(this.key, this.value);
  final String key;
  final Object value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) =>
      !_looseEquals(feature[key], value);
}

class _In extends Filter {
  const _In(this.key, this.values);
  final String key;
  final List<Object> values;
  @override
  List<Object?> get _parts => [key, values];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final v = feature[key];
    if (v == null) return false;
    for (final candidate in values) {
      if (_looseEquals(v, candidate)) return true;
    }
    return false;
  }
}

class _NotIn extends Filter {
  const _NotIn(this.key, this.values);
  final String key;
  final List<Object> values;
  @override
  List<Object?> get _parts => [key, values];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final v = feature[key];
    if (v == null) return true;
    for (final candidate in values) {
      if (_looseEquals(v, candidate)) return false;
    }
    return true;
  }
}

class _Has extends Filter {
  const _Has(this.key);
  final String key;
  @override
  List<Object?> get _parts => [key];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) => feature[key] != null;
}

class _NotHas extends Filter {
  const _NotHas(this.key);
  final String key;
  @override
  List<Object?> get _parts => [key];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) => feature[key] == null;
}

num? _number(Object? value) => value is num ? value : null;

class _LessThan extends Filter {
  const _LessThan(this.key, this.value);
  final String key;
  final num value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final v = _number(feature[key]);
    return v != null && v < value;
  }
}

class _LessOrEqual extends Filter {
  const _LessOrEqual(this.key, this.value);
  final String key;
  final num value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final v = _number(feature[key]);
    return v != null && v <= value;
  }
}

class _GreaterThan extends Filter {
  const _GreaterThan(this.key, this.value);
  final String key;
  final num value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final v = _number(feature[key]);
    return v != null && v > value;
  }
}

class _GreaterOrEqual extends Filter {
  const _GreaterOrEqual(this.key, this.value);
  final String key;
  final num value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final v = _number(feature[key]);
    return v != null && v >= value;
  }
}

class _Geometry extends Filter {
  const _Geometry(this.type);
  final GeometryType type;
  @override
  List<Object?> get _parts => [type];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) => feature.type == type;
}

class _All extends Filter {
  const _All(this.filters);
  final List<Filter> filters;
  @override
  List<Object?> get _parts => [filters];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    for (final f in filters) {
      if (!f.matches(feature, zoom: zoom)) return false;
    }
    return true;
  }
}

class _Any extends Filter {
  const _Any(this.filters);
  final List<Filter> filters;
  @override
  List<Object?> get _parts => [filters];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    for (final f in filters) {
      if (f.matches(feature, zoom: zoom)) return true;
    }
    return false;
  }
}

class _Not extends Filter {
  const _Not(this.filter);
  final Filter filter;
  @override
  List<Object?> get _parts => [filter];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) =>
      !filter.matches(feature, zoom: zoom);
}

class _OnLevel extends Filter {
  const _OnLevel(this.level, {this.key = 'level'});
  final String level;
  final String key;
  @override
  List<Object?> get _parts => [canonicalLevel(level), key];

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) {
    final value = feature[key];
    if (value == null) return false;
    // Most data has one level per feature, written as the level is asked.
    if (value == level) return true;
    return levelsOf(value).contains(canonicalLevel(level));
  }
}

class _State extends Filter {
  const _State(this.key, [this.value = true]);
  final String key;
  final Object value;
  @override
  List<Object?> get _parts => [key, value];

  @override
  bool get readsState => true;

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) =>
      _looseEquals(feature.state[key], value);
}

class _ExpressionFilter extends Filter {
  const _ExpressionFilter(this.expression);
  final Expression expression;
  @override
  List<Object?> get _parts => [expression];

  @override
  bool get readsState => expression.readsState;

  @override
  bool matches(MvtFeature feature, {double zoom = 0}) =>
      compiledExpression(expression).test(feature, zoom);
}
