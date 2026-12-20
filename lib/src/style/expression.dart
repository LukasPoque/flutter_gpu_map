import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../mvt/vector_tile.dart';
import 'equality.dart';
import 'expression_eval.dart';

/// A value worked out for each feature from its properties, its geometry
/// type, its feature state and the zoom: the width of a road from its
/// number of lanes, the color of a building from its height, a label made
/// of a name and a number.
///
/// Expressions are those of MapLibre's style specification, with its rules
/// for types, conversions and missing values: `["get", "lanes"]` of a
/// feature without lanes is null, and `["*", null, 2]` is an error, which
/// makes the value of a style layer its fallback for that feature (see
/// [ZoomDouble.expression]).
///
/// ```dart
/// LineStyle(
///   id: 'roads',
///   color: const ZoomColor(Color(0xFF888888)),
///   width: ZoomDouble.expression(
///     Expression.coalesce([Expression.get('lanes'), 1]) * 2,
///   ),
/// )
/// SymbolStyle(
///   id: 'road-names',
///   placement: SymbolPlacement.line,
///   text: Expression.concat([
///     Expression.get('name'), ' (', Expression.get('ref'), ')',
///   ]),
/// )
/// ```
///
/// [Expression.fromJson] reads the JSON form of MapLibre styles:
/// `Expression.fromJson(['*', ['get', 'lanes'], 2])` is
/// `Expression.get('lanes') * 2`.
///
/// Arguments are expressions or plain values: numbers, texts, booleans,
/// null, [Color]s, and lists or maps as literal values.
///
/// Expressions are plain immutable data that compare by value: a style
/// built again with equal expressions keeps its tiles, and a style can be
/// sent to the isolate that builds the tiles.
@immutable
sealed class Expression {
  const Expression._();

  /// The operator [name] of MapLibre's style specification applied to
  /// [arguments]: `Expression('sqrt', [Expression.get('area')])`,
  /// `Expression('==', [Expression.get('class'), 'park'])`.
  ///
  /// Throws an [ArgumentError] for an operator that is not known or that
  /// does not take that many arguments. See the README of the package for
  /// the operators that are read.
  factory Expression(String name, [List<Object?> arguments = const []]) {
    final expression = _Call(name, List.unmodifiable(arguments));
    compiledExpression(expression);
    return expression;
  }

  /// A literal value: a number, a text, a boolean, null, a [Color], or a
  /// list or map that is used as a value, not read as an expression.
  const factory Expression.literal(Object? value) = _Literal;

  /// The value of the feature's property [key], or null when the feature
  /// does not have it.
  const factory Expression.get(String key) = _Get;

  /// Whether the feature has the property [key].
  const factory Expression.has(String key) = _Has;

  /// The value of [key] in the feature state of the feature (see
  /// `MapController.setFeatureState`), or null. A style layer whose values
  /// read it is built again when a state changes.
  const factory Expression.featureState(String key) = _State;

  /// The zoom level the feature is drawn at.
  static const Expression zoom = _Nullary('zoom');

  /// The id of the feature, or null.
  static const Expression id = _Nullary('id');

  /// The geometry type of the feature: `Point`, `LineString` or `Polygon`.
  static const Expression geometryType = _Nullary('geometry-type');

  /// All properties of the feature, as a map.
  static const Expression properties = _Nullary('properties');

  /// The texts of [parts] joined into one: numbers are written as numbers,
  /// null as nothing.
  const factory Expression.concat(List<Object?> parts) = _Concat;

  /// The first of [values] that is not null, or null.
  const factory Expression.coalesce(List<Object?> values) = _Coalesce;

  /// The output of the first branch whose label equals [input], or
  /// [fallback]. Each branch is `(label, output)`; a label is a number, a
  /// text, or a list of them:
  ///
  /// ```dart
  /// Expression.match(Expression.get('class'), [
  ///   ('motorway', Color(0xFFE892A2)),
  ///   (['primary', 'secondary'], Color(0xFFFCD6A4)),
  /// ], Color(0xFFFFFFFF))
  /// ```
  const factory Expression.match(
    Object? input,
    List<(Object, Object?)> branches,
    Object? fallback,
  ) = _Match;

  /// The output of the first branch whose condition is true, or
  /// [fallback]. Each branch is `(condition, output)`; MapLibre calls it
  /// `case`.
  const factory Expression.cases(
    List<(Object?, Object?)> branches,
    Object? fallback,
  ) = _Cases;

  /// [first] while the number [input] is below the first stop, then the
  /// output of the last stop it has reached. Each stop is
  /// `(input, output)`, in rising order.
  const factory Expression.step(
    Object? input,
    Object? first,
    List<(num, Object?)> stops,
  ) = _Step;

  /// A number, color or list of numbers that changes smoothly with the
  /// number [input] between [stops], each `(input, output)` in rising
  /// order; before the first stop and after the last, their outputs.
  /// [curve] shapes the change between two stops.
  ///
  /// ```dart
  /// Expression.interpolate(Expression.get('height'), [
  ///   (0, Color(0xFFDDDDDD)),
  ///   (100, Color(0xFFCC3333)),
  /// ])
  /// ```
  const factory Expression.interpolate(
    Object? input,
    List<(num, Object?)> stops, {
    Interpolation curve,
  }) = _Interpolate;

  /// Whether every one of [conditions] is true.
  const factory Expression.all(List<Object?> conditions) = _All;

  /// Whether at least one of [conditions] is true.
  const factory Expression.any(List<Object?> conditions) = _Any;

  /// Whether [condition] is false.
  const factory Expression.not(Object? condition) = _Not;

  /// Reads an expression in the JSON form of MapLibre styles, as decoded
  /// by `jsonDecode`: `['get', 'name']`, `['*', ['get', 'lanes'], 2]`.
  /// A number, text, boolean or null is a literal.
  ///
  /// Throws an [ArgumentError] that says what is wrong for an operator
  /// that is not known (`collator`, `within` and `distance` are not read),
  /// a wrong number of arguments, or JSON that is not an expression.
  factory Expression.fromJson(Object? json) {
    final expression = _parse(json);
    compiledExpression(expression);
    return expression;
  }

  /// The name of the operator: `get`, `+`, `match`, `literal`.
  String get name;

  /// The arguments of the operator, as in the JSON form after its name:
  /// expressions, or plain values.
  List<Object?> get arguments;

  /// Whether the value differs from feature to feature: the expression
  /// reads properties, the id, the geometry type or the feature state.
  bool get dependsOnFeature => compiledExpression(this).readsFeature;

  /// Whether the expression reads the feature state of the feature.
  bool get readsState => compiledExpression(this).readsState;

  /// Whether the expression reads the zoom.
  bool get readsZoom => compiledExpression(this).readsZoom;

  /// Works the value out for a feature: [feature] of a vector tile, or one
  /// described by [properties], [id], [geometryType] and [state], drawn at
  /// [zoom]. [availableImages] are the names of the images there are: a
  /// `coalesce` passes over an `image` that is not among them, as MapLibre
  /// does for the images of its sprite sheet; without it every image counts
  /// as there.
  ///
  /// Numbers are JavaScript's: `["%", 5, 0]` is NaN, and whole numbers do
  /// not wrap around.
  ///
  /// Throws an [ExpressionException], and nothing else, where the value
  /// cannot be worked out: where MapLibre reports an error (a text where a
  /// number is needed, a list index out of range). Where a style layer
  /// works a value out for a feature, such a failure gives that feature the
  /// value's fallback.
  Object? evaluate({
    MvtFeature? feature,
    Map<String, Object?> properties = const {},
    Object? id,
    GeometryType geometryType = GeometryType.unknown,
    Map<String, Object?> state = const {},
    double zoom = 0,
    Set<String>? availableImages,
  }) => compiledExpression(this).evaluate(
    feature: feature,
    properties: properties,
    id: id,
    geometryType: geometryType,
    state: state,
    zoom: zoom,
    availableImages: availableImages,
  );

  /// The JSON form of MapLibre styles, which [Expression.fromJson] reads
  /// back. Colors are written as `["rgba", r, g, b, a]`.
  Object? toJson() {
    final self = this;
    if (self is _Literal && self.value is! Color) {
      return _valueJson(self.value);
    }
    final args = arguments;
    return [name, for (var i = 0; i < args.length; i++) _argumentJson(i, args)];
  }

  /// The sum of this and [other].
  Expression operator +(Object? other) => _Call('+', [this, other]);

  /// This less [other].
  Expression operator -(Object? other) => _Call('-', [this, other]);

  /// This times [other].
  Expression operator *(Object? other) => _Call('*', [this, other]);

  /// This divided by [other].
  Expression operator /(Object? other) => _Call('/', [this, other]);

  /// The remainder of this divided by [other].
  Expression operator %(Object? other) => _Call('%', [this, other]);

  /// This, negated.
  Expression operator -() => _Call('-', [this]);

  /// Whether this equals [other]: of the same type and the same value.
  Expression equalTo(Object? other) => _Call('==', [this, other]);

  /// Whether this differs from [other].
  Expression notEqualTo(Object? other) => _Call('!=', [this, other]);

  /// Whether this is below [other]: two numbers or two texts.
  Expression lessThan(Object? other) => _Call('<', [this, other]);

  /// Whether this is at most [other]: two numbers or two texts.
  Expression lessThanOrEqual(Object? other) => _Call('<=', [this, other]);

  /// Whether this is above [other]: two numbers or two texts.
  Expression greaterThan(Object? other) => _Call('>', [this, other]);

  /// Whether this is at least [other]: two numbers or two texts.
  Expression greaterThanOrEqual(Object? other) => _Call('>=', [this, other]);

  @override
  bool operator ==(Object other) =>
      other is Expression &&
      other.name == name &&
      deepEquals(_canonical(other.arguments), _canonical(arguments));

  @override
  int get hashCode => Object.hash(name, deepHash(_canonical(arguments)));

  @override
  String toString() {
    try {
      return 'Expression(${jsonEncode(toJson())})';
    } on JsonUnsupportedObjectError {
      return 'Expression($name, $arguments)';
    }
  }

  /// The JSON of the argument at [index] of [args].
  Object? _argumentJson(int index, List<Object?> args) {
    final argument = args[index];
    final last = index == args.length - 1;
    switch (name) {
      // Labels, stops and names are written as they are.
      case 'match' when index.isOdd && !last:
        return argument;
      case 'step' || 'interpolate' || 'interpolate-hcl' || 'interpolate-lab'
          when index >= 2 && index.isEven:
        return argument;
      case 'let' when index.isEven && !last:
        return argument;
      case 'format' || 'number-format' when argument is Map:
        return {
          for (final entry in argument.entries)
            '${entry.key}': _valueJson(entry.value),
        };
    }
    return _valueJson(argument);
  }
}

/// The JSON of a value inside an expression.
Object? _valueJson(Object? value) => switch (value) {
  final Expression expression => expression.toJson(),
  final Interpolation curve => curve.toJson(),
  final Color color => _Literal(color).toJson(),
  final List list => ['literal', _plainJson(list)],
  final Map map => ['literal', _plainJson(map)],
  _ => value,
};

/// [value] as plain JSON, colors as CSS colors.
Object? _plainJson(Object? value) => switch (value) {
  final List list => [for (final item in list) _plainJson(item)],
  final Map map => {
    for (final entry in map.entries) '${entry.key}': _plainJson(entry.value),
  },
  final Color color => colorToString(color),
  _ => value,
};

/// [arguments] with literals written one way: a literal expression of a
/// plain value as that value, and a color as an `rgba` expression.
List<Object?> _canonical(List<Object?> arguments) => [
  for (final argument in arguments)
    switch (argument) {
      _Literal(:final value) when value is! Color => value,
      final Color color => _Literal(color),
      _ => argument,
    },
];

/// An error MapLibre reports while it works out the value of an
/// expression: a text where a number is needed, a list index out of range.
class ExpressionException implements Exception {
  /// Creates an exception with [message].
  const ExpressionException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'ExpressionException: $message';
}

/// How [Expression.interpolate] changes between two stops.
@immutable
final class Interpolation {
  /// In proportion to the input.
  const Interpolation.linear()
    : kind = 'linear',
      base = 1,
      x1 = 0,
      y1 = 0,
      x2 = 1,
      y2 = 1;

  /// Faster and faster toward the higher stop: [base] is how much the
  /// output grows for each step of the input (2 doubles it); 1 is linear.
  const Interpolation.exponential(this.base)
    : kind = 'exponential',
      x1 = 0,
      y1 = 0,
      x2 = 1,
      y2 = 1;

  /// Along the cubic Bézier curve with the control points ([x1], [y1]) and
  /// ([x2], [y2]), as in CSS.
  const Interpolation.cubicBezier(this.x1, this.y1, this.x2, this.y2)
    : kind = 'cubic-bezier',
      base = 1;

  /// Reads `["linear"]`, `["exponential", base]` or
  /// `["cubic-bezier", x1, y1, x2, y2]`. Throws an [ArgumentError] for
  /// anything else.
  factory Interpolation.fromJson(Object? json) => switch (json) {
    ['linear'] => const Interpolation.linear(),
    ['exponential', final num base] => Interpolation.exponential(
      base.toDouble(),
    ),
    ['cubic-bezier', final num x1, final num y1, final num x2, final num y2] =>
      Interpolation.cubicBezier(
        x1.toDouble(),
        y1.toDouble(),
        x2.toDouble(),
        y2.toDouble(),
      ),
    _ => throw ArgumentError.value(
      json,
      'interpolation',
      'is not ["linear"], ["exponential", base] or '
          '["cubic-bezier", x1, y1, x2, y2]',
    ),
  };

  /// `linear`, `exponential` or `cubic-bezier`.
  final String kind;

  /// The base of an exponential interpolation.
  final double base;

  /// The control points of a cubic Bézier curve.
  final double x1, y1, x2, y2;

  /// The JSON form: `["exponential", 2]`.
  List<Object> toJson() => switch (kind) {
    'exponential' => ['exponential', base],
    'cubic-bezier' => ['cubic-bezier', x1, y1, x2, y2],
    _ => ['linear'],
  };

  @override
  bool operator ==(Object other) =>
      other is Interpolation &&
      other.kind == kind &&
      other.base == base &&
      other.x1 == x1 &&
      other.y1 == y1 &&
      other.x2 == x2 &&
      other.y2 == y2;

  @override
  int get hashCode => Object.hash(kind, base, x1, y1, x2, y2);

  @override
  String toString() => 'Interpolation(${toJson()})';
}

// ------------------------------------------------------------------ kinds

/// An operator with any arguments.
final class _Call extends Expression {
  const _Call(this.name, this.arguments) : super._();

  @override
  final String name;

  @override
  final List<Object?> arguments;
}

final class _Literal extends Expression {
  const _Literal(this.value) : super._();

  final Object? value;

  // A color is the rgba expression of its components.
  @override
  String get name => value is Color ? 'rgba' : 'literal';

  @override
  List<Object?> get arguments => switch (value) {
    final Color color => [color.r * 255, color.g * 255, color.b * 255, color.a],
    _ => [value],
  };
}

final class _Nullary extends Expression {
  const _Nullary(this.name) : super._();

  @override
  final String name;

  @override
  List<Object?> get arguments => const [];
}

final class _Get extends Expression {
  const _Get(this.key) : super._();

  final String key;

  @override
  String get name => 'get';

  @override
  List<Object?> get arguments => [key];
}

final class _Has extends Expression {
  const _Has(this.key) : super._();

  final String key;

  @override
  String get name => 'has';

  @override
  List<Object?> get arguments => [key];
}

final class _State extends Expression {
  const _State(this.key) : super._();

  final String key;

  @override
  String get name => 'feature-state';

  @override
  List<Object?> get arguments => [key];
}

final class _Concat extends Expression {
  const _Concat(this.arguments) : super._();

  @override
  String get name => 'concat';

  @override
  final List<Object?> arguments;
}

final class _Coalesce extends Expression {
  const _Coalesce(this.arguments) : super._();

  @override
  String get name => 'coalesce';

  @override
  final List<Object?> arguments;
}

final class _All extends Expression {
  const _All(this.arguments) : super._();

  @override
  String get name => 'all';

  @override
  final List<Object?> arguments;
}

final class _Any extends Expression {
  const _Any(this.arguments) : super._();

  @override
  String get name => 'any';

  @override
  final List<Object?> arguments;
}

final class _Not extends Expression {
  const _Not(this.condition) : super._();

  final Object? condition;

  @override
  String get name => '!';

  @override
  List<Object?> get arguments => [condition];
}

final class _Match extends Expression {
  const _Match(this.input, this.branches, this.fallback) : super._();

  final Object? input;
  final List<(Object, Object?)> branches;
  final Object? fallback;

  @override
  String get name => 'match';

  @override
  List<Object?> get arguments => [
    input,
    for (final (label, output) in branches) ...[label, output],
    fallback,
  ];
}

final class _Cases extends Expression {
  const _Cases(this.branches, this.fallback) : super._();

  final List<(Object?, Object?)> branches;
  final Object? fallback;

  @override
  String get name => 'case';

  @override
  List<Object?> get arguments => [
    for (final (condition, output) in branches) ...[condition, output],
    fallback,
  ];
}

final class _Step extends Expression {
  const _Step(this.input, this.first, this.stops) : super._();

  final Object? input;
  final Object? first;
  final List<(num, Object?)> stops;

  @override
  String get name => 'step';

  @override
  List<Object?> get arguments => [
    input,
    first,
    for (final (at, output) in stops) ...[at, output],
  ];
}

final class _Interpolate extends Expression {
  const _Interpolate(
    this.input,
    this.stops, {
    this.curve = const Interpolation.linear(),
  }) : super._();

  final Object? input;
  final List<(num, Object?)> stops;
  final Interpolation curve;

  @override
  String get name => 'interpolate';

  @override
  List<Object?> get arguments => [
    curve,
    input,
    for (final (at, output) in stops) ...[at, output],
  ];
}

// ---------------------------------------------------------------- reading

Expression _parse(Object? json) {
  if (json is Map) {
    throw ArgumentError.value(
      json,
      'expression',
      'is an object; a literal object is written ["literal", {...}]',
    );
  }
  if (json is! List) return _Literal(json);
  if (json.isEmpty) {
    throw ArgumentError.value(json, 'expression', 'is an empty list');
  }
  final name = json.first;
  if (name is! String) {
    throw ArgumentError.value(
      json,
      'expression',
      'does not start with the name of an operator; a literal list is '
          'written ["literal", [...]]',
    );
  }
  final args = json.sublist(1);
  if (name == 'literal') {
    if (args.length != 1) {
      throw ArgumentError.value(
        json,
        'expression',
        '"literal" takes one value',
      );
    }
    return _Literal(_frozen(args.single));
  }
  return _Call(name, List.unmodifiable(_parseArguments(name, args)));
}

/// The arguments of the operator [name] from their JSON [args].
List<Object?> _parseArguments(String name, List<Object?> args) {
  Object? stop(Object? value) => value is num
      ? value
      : throw ArgumentError.value(
          value,
          name,
          'is not a number where a stop is needed',
        );
  switch (name) {
    case 'match':
      return [
        for (var i = 0; i < args.length; i++)
          i.isOdd && i < args.length - 1
              ? _label(args[i])
              : _parseArgument(args[i]),
      ];
    case 'interpolate' || 'interpolate-hcl' || 'interpolate-lab':
      return [
        for (var i = 0; i < args.length; i++)
          i == 0
              ? Interpolation.fromJson(args[i])
              : i >= 2 && i.isEven
              ? stop(args[i])
              : _parseArgument(args[i]),
      ];
    case 'step':
      return [
        for (var i = 0; i < args.length; i++)
          i >= 2 && i.isEven ? stop(args[i]) : _parseArgument(args[i]),
      ];
    case 'let':
      return [
        for (var i = 0; i < args.length; i++)
          i.isEven && i < args.length - 1
              ? (args[i] is String
                    ? args[i]
                    : throw ArgumentError.value(
                        args[i],
                        'let',
                        'is not the name of a variable',
                      ))
              : _parseArgument(args[i]),
      ];
    case 'var' || 'get' || 'has' || 'feature-state' when args.isNotEmpty:
      return [
        if (args.first is String) args.first else _parseArgument(args.first),
        for (final arg in args.skip(1)) _parseArgument(arg),
      ];
    case 'format' || 'number-format':
      return [
        for (final arg in args)
          if (arg is Map)
            Map<String, Object?>.unmodifiable({
              for (final entry in arg.entries)
                '${entry.key}': _parseArgument(entry.value),
            })
          else
            _parseArgument(arg),
      ];
  }
  return [for (final arg in args) _parseArgument(arg)];
}

/// A label of a `match`: a number, a text, or a list of them.
Object _label(Object? label) {
  bool valid(Object? value) => value is num || value is String;
  if (valid(label)) return label!;
  if (label is List && label.isNotEmpty && label.every(valid)) {
    return List<Object>.unmodifiable(label);
  }
  throw ArgumentError.value(
    label,
    'match',
    'is not a number, a text or a list of them',
  );
}

/// An argument: a plain value, or an expression.
Object? _parseArgument(Object? json) {
  if (json is Map) {
    throw ArgumentError.value(
      json,
      'expression',
      'has an object as an argument; a literal object is written '
          '["literal", {...}]',
    );
  }
  if (json is! List) return json;
  if (json.length == 2 && json.first == 'literal') return _frozen(json[1]);
  return _parse(json);
}

/// [value] with its lists and maps made unmodifiable.
Object? _frozen(Object? value) => switch (value) {
  final List list => List<Object?>.unmodifiable(list.map(_frozen)),
  final Map map => Map<String, Object?>.unmodifiable({
    for (final entry in map.entries) '${entry.key}': _frozen(entry.value),
  }),
  _ => value,
};
