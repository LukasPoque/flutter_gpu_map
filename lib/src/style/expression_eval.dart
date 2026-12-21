import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Color;

import '../mvt/vector_tile.dart';
import 'css_color.dart';
import 'equality.dart';
import 'expression.dart';
import 'zoom_value.dart';

// The one evaluator of expressions, for styles written in Dart and for
// style documents alike. An expression is compiled once into closures,
// which the tile builder calls for every feature. Errors do not throw (a
// tile can have thousands of features without the property a value
// reads): a closure that fails returns [_failed] and notes why in its
// scope. Numbers are JavaScript's: whole numbers are computed as doubles,
// so they neither wrap around nor divide by zero with an exception.

typedef _Eval = Object? Function(ExpressionScope scope);

final class _Failed {
  const _Failed();
}

/// What a failed evaluation returns.
const Object _failed = _Failed();

/// What an expression is evaluated for: a feature and a zoom.
final class ExpressionScope {
  /// The feature of a vector tile, or null for one described by
  /// [properties].
  MvtFeature? feature;

  /// The properties of a feature that is not one of a vector tile.
  Map<String, Object?> properties = const {};

  /// The id of the feature.
  Object? id;

  /// The geometry type of the feature.
  GeometryType type = GeometryType.unknown;

  /// The feature state of the feature.
  Map<String, Object?> state = const {};

  /// The zoom the feature is drawn at.
  double zoom = 0;

  /// Whether the image of a name is there (in the sprite sheet), or null
  /// when every image counts as there: a `coalesce` passes over images that
  /// are not.
  bool Function(String name)? hasImage;

  /// Why the evaluation failed, if it did.
  String? error;

  Object? property(String key) {
    final feature = this.feature;
    return feature != null ? feature[key] : properties[key];
  }

  bool hasProperty(String key) {
    final feature = this.feature;
    // A vector tile has no properties without a value.
    return feature != null ? feature[key] != null : properties.containsKey(key);
  }

  Map<String, Object?> get allProperties {
    final all = feature?.properties ?? properties;
    // The properties the package adds to data of the app are its own.
    if (!all.keys.any((key) => key.startsWith(r'$'))) return all;
    return {
      for (final entry in all.entries)
        if (!entry.key.startsWith(r'$')) entry.key: entry.value,
    };
  }

  Object fail(String message) {
    error ??= message;
    return _failed;
  }

  /// Whether the image [name] is there.
  bool imageThere(String name) => hasImage?.call(name) ?? true;
}

/// [eval] for [scope], with anything it throws turned into a failure: one
/// feature must not break the tile it is built in.
Object? _guarded(_Eval eval, ExpressionScope scope) {
  try {
    return eval(scope);
  } catch (error) {
    return scope.fail('$error');
  }
}

final _compiled = Expando<CompiledExpression>('compiled expressions');
final _compiledForColors = Expando<CompiledExpression>(
  'compiled expressions of colors',
);

/// [expression] compiled, once per expression object. Throws an
/// [ArgumentError] for an operator that is not known or a wrong number of
/// arguments.
CompiledExpression compiledExpression(Expression expression) =>
    _compiled[expression] ??= _Compiler().compile(expression);

/// [expression] compiled for a color: CSS color texts among its outputs
/// are read once, here, rather than for every feature. Otherwise as
/// [compiledExpression].
CompiledExpression compiledColorExpression(Expression expression) =>
    _compiledForColors[expression] ??= _Compiler(
      colors: true,
    ).compile(expression);

/// An expression ready to be evaluated.
final class CompiledExpression {
  CompiledExpression._(
    this._eval, {
    required this.readsFeature,
    required this.readsState,
    required this.readsZoom,
  });

  final _Eval _eval;

  /// Whether the value differs from feature to feature.
  final bool readsFeature;

  /// Whether the expression reads the feature state.
  final bool readsState;

  /// Whether the expression reads the zoom.
  final bool readsZoom;

  final _scope = ExpressionScope();

  /// The value for [feature] (or for no feature) at [zoom], or [_failed].
  Object? _run(
    MvtFeature? feature,
    double zoom, [
    bool Function(String name)? hasImage,
  ]) {
    final scope = _scope
      ..feature = feature
      ..properties = const {}
      ..id = feature?.id
      ..type = feature?.type ?? GeometryType.unknown
      ..state = feature?.state ?? const {}
      ..zoom = zoom
      ..hasImage = hasImage
      ..error = null;
    return _guarded(_eval, scope);
  }

  /// See [Expression.evaluate].
  Object? evaluate({
    MvtFeature? feature,
    Map<String, Object?> properties = const {},
    Object? id,
    GeometryType geometryType = GeometryType.unknown,
    Map<String, Object?> state = const {},
    double zoom = 0,
    Set<String>? availableImages,
  }) {
    final scope = ExpressionScope()
      ..feature = feature
      ..properties = properties
      ..id = feature != null ? feature.id : id
      ..type = feature?.type ?? geometryType
      ..state = feature != null ? feature.state : state
      ..zoom = zoom
      ..hasImage = availableImages?.contains;
    final value = _guarded(_eval, scope);
    if (identical(value, _failed)) {
      throw ExpressionException(scope.error ?? 'The expression failed.');
    }
    return value;
  }

  /// The number for [feature] at [zoom]; [fallback] where there is none.
  double number(MvtFeature? feature, double zoom, double fallback) {
    final value = _run(feature, zoom);
    return value is num && value.isFinite ? value.toDouble() : fallback;
  }

  /// The color for [feature] at [zoom]; [fallback] where there is none.
  Color color(MvtFeature? feature, double zoom, Color fallback) =>
      colorOf(_run(feature, zoom)) ?? fallback;

  /// Whether the expression is true for [feature] at [zoom].
  bool test(MvtFeature feature, double zoom) => _run(feature, zoom) == true;

  /// The text for [feature] at [zoom], or null when it is empty.
  /// [hasImage] says which images are there, for an icon name.
  String? text(
    MvtFeature? feature,
    double zoom, {
    bool Function(String name)? hasImage,
  }) {
    final value = _run(feature, zoom, hasImage);
    if (identical(value, _failed) || value == null) return null;
    final text = stringOf(value).trim();
    return text.isEmpty ? null : text;
  }
}

// ------------------------------------------------------------ conversions

/// The type of [value] as MapLibre's `typeof` names it.
String typeNameOf(Object? value) => switch (value) {
  null => 'null',
  bool() => 'boolean',
  num() => 'number',
  String() => 'string',
  Color() => 'color',
  Map() => 'object',
  final List list => _arrayTypeName(list),
  _ => 'value',
};

String _arrayTypeName(List list) {
  String? item;
  for (final element in list) {
    final type = typeNameOf(element);
    if (item == null) {
      item = type;
    } else if (item != type) {
      item = 'value';
      break;
    }
  }
  // An empty list is an array of values, of length 0.
  item ??= 'value';
  return 'array<$item, ${list.length}>';
}

/// [value] written as JavaScript writes a number: `3`, not `3.0`.
String numberToString(num value) {
  if (value is int) return '$value';
  if (value.isNaN) return 'NaN';
  if (value.isInfinite) return value > 0 ? 'Infinity' : '-Infinity';
  if (value == value.truncateToDouble() && value.abs() < 1e21) {
    return '${value.toInt()}';
  }
  return '$value';
}

/// [color] as MapLibre writes a color: `rgba(255,0,0,1)`.
String colorToString(Color color) {
  int channel(double c) => (c * 255).round().clamp(0, 255);
  return 'rgba(${channel(color.r)},${channel(color.g)},${channel(color.b)},'
      '${numberToString(color.a)})';
}

/// [value] as a text, as MapLibre's `to-string` makes it.
String stringOf(Object? value) => switch (value) {
  null => '',
  final String text => text,
  final num number => numberToString(number),
  final Color color => colorToString(color),
  final List list => _jsonText(list),
  final Map map => _jsonText(map),
  _ => '$value',
};

/// [value] as JavaScript's `JSON.stringify` writes it: numbers that are not
/// finite as `null`, whole numbers without a point.
String _jsonText(Object? value) =>
    jsonEncode(_jsonValue(value), toEncodable: (object) => '$object');

Object? _jsonValue(Object? value) => switch (value) {
  final List list => [for (final item in list) _jsonValue(item)],
  final Map map => {
    for (final entry in map.entries) '${entry.key}': _jsonValue(entry.value),
  },
  final Color color => colorToString(color),
  final double number when !number.isFinite => null,
  final double number when number == number.truncateToDouble() =>
    number.abs() < 1e21 ? number.toInt() : number,
  _ => value,
};

/// [value] as JavaScript's `String` makes it, for looking for it in a text:
/// null is `null`.
String _jsString(Object? value) => value == null ? 'null' : stringOf(value);

/// [value] as a color: a color, a CSS color text, or a list of `r, g, b`
/// (0 to 255) and an alpha (0 to 1). Null for anything else.
Color? colorOf(Object? value) {
  switch (value) {
    case final Color color:
      return color;
    case final String text:
      return parseCssColor(text);
    case [final num r, final num g, final num b] ||
        [final num r, final num g, final num b, _]:
      final a = value.length == 4 ? value[3] : 1;
      if (a is! num) return null;
      if (!_validRgba(r, g, b, a)) return null;
      return Color.from(
        alpha: a.toDouble(),
        red: r / 255,
        green: g / 255,
        blue: b / 255,
      );
  }
  return null;
}

bool _validRgba(num r, num g, num b, num a) =>
    r >= 0 &&
    r <= 255 &&
    g >= 0 &&
    g <= 255 &&
    b >= 0 &&
    b <= 255 && //
    a >= 0 &&
    a <= 1;

/// Whether [value] is true, as JavaScript decides it.
bool _truthy(Object? value) => switch (value) {
  null => false,
  final bool flag => flag,
  final num number => number != 0 && !number.isNaN,
  final String text => text.isNotEmpty,
  _ => true,
};

/// [value] as a number, as JavaScript's `Number` makes it; null for not a
/// number.
num? _jsNumber(Object? value) {
  switch (value) {
    case final num number:
      return number.isNaN ? null : number;
    case final bool flag:
      return flag ? 1 : 0;
    case final String text:
      final trimmed = text.trim();
      if (trimmed.isEmpty) return 0;
      final lower = trimmed.toLowerCase();
      for (final (prefix, radix) in [('0x', 16), ('0o', 8), ('0b', 2)]) {
        if (lower.startsWith(prefix)) {
          return int.tryParse(trimmed.substring(2), radix: radix);
        }
      }
      if (trimmed.contains(RegExp(r'[^0-9eE.+\-Infity]'))) return null;
      final number = double.tryParse(trimmed);
      return number == null || number.isNaN ? null : number;
  }
  return null;
}

/// Whether [a] and [b] are equal as MapLibre's `==` has it: of one type
/// and one value.
bool _equal(Object? a, Object? b) => switch ((a, b)) {
  (final num x, final num y) => x == y,
  (final String x, final String y) => x == y,
  (final bool x, final bool y) => x == y,
  (null, null) => true,
  (final Color x, final Color y) => x == y,
  (final List x, final List y) =>
    x.length == y.length &&
        Iterable<int>.generate(x.length).every((i) => _equal(x[i], y[i])),
  (final Map x, final Map y) => deepEquals(x, y),
  _ => false,
};

String _expected(String type, Object? value) =>
    'Expected value to be of type $type, but found ${typeNameOf(value)} '
    'instead.';

/// How far [input] is between [lower] and [upper], 0 to 1, along a curve
/// that grows by [base] with every unit; 1 is a straight line.
double exponentialFactor(
  double input,
  double lower,
  double upper,
  double base,
) {
  final span = upper - lower;
  if (span <= 0) return 0;
  final progress = input - lower;
  if (base == 1) return progress / span;
  return (math.pow(base, progress) - 1) / (math.pow(base, span) - 1);
}

/// How far [input] is between [lower] and [upper] along [curve], 0 to 1.
double interpolationFactor(
  Interpolation curve,
  double input,
  double lower,
  double upper,
) {
  final span = upper - lower;
  if (span <= 0) return 0;
  final progress = (input - lower) / span;
  switch (curve.kind) {
    case 'exponential':
      return exponentialFactor(input, lower, upper, curve.base);
    case 'cubic-bezier':
      return _UnitBezier(
        curve.x1,
        curve.y1,
        curve.x2,
        curve.y2,
      ).solve(progress);
  }
  return progress;
}

/// A cubic Bézier curve from (0, 0) to (1, 1), solved for its height at a
/// point along the way, as browsers do for CSS.
class _UnitBezier {
  _UnitBezier(double x1, double y1, double x2, double y2)
    : cx = 3 * x1,
      bx = 3 * (x2 - x1) - 3 * x1,
      ax = 1 - 3 * x1 - (3 * (x2 - x1) - 3 * x1),
      cy = 3 * y1,
      by = 3 * (y2 - y1) - 3 * y1,
      ay = 1 - 3 * y1 - (3 * (y2 - y1) - 3 * y1);

  final double ax, bx, cx, ay, by, cy;

  double _x(double t) => ((ax * t + bx) * t + cx) * t;
  double _y(double t) => ((ay * t + by) * t + cy) * t;
  double _dx(double t) => (3 * ax * t + 2 * bx) * t + cx;

  double solve(double x) {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    // Newton's method, then halving where it does not converge.
    var t = x;
    for (var i = 0; i < 8; i++) {
      final error = _x(t) - x;
      if (error.abs() < 1e-7) return _y(t);
      final slope = _dx(t);
      if (slope.abs() < 1e-7) break;
      t -= error / slope;
    }
    var low = 0.0, high = 1.0;
    t = x;
    for (var i = 0; i < 60 && low < high; i++) {
      final value = _x(t);
      if ((value - x).abs() < 1e-7) break;
      if (x > value) {
        low = t;
      } else {
        high = t;
      }
      t = (high - low) / 2 + low;
    }
    return _y(t);
  }
}

/// [value] formatted as MapLibre's `number-format` does: [min] to [max]
/// digits after the point, groups of thousands, and a [currency]. Written
/// as in English whatever the locale.
String formatNumber(num value, {int? min, int? max, String? currency}) {
  final code = currency?.toUpperCase();
  final digits = switch (code) {
    null => 3,
    'JPY' || 'KRW' || 'VND' || 'CLP' || 'ISK' => 0,
    _ => 2,
  };
  // The digits after the point as Intl.NumberFormat chooses them: a
  // maximum below the default minimum lowers the minimum, a minimum above
  // the default maximum raises the maximum.
  final lowDefault = code == null ? 0 : digits;
  final highDefault = math.max(digits, lowDefault);
  final low = (min ?? math.min(lowDefault, max ?? lowDefault)).clamp(0, 20);
  final high = math.max(max ?? math.max(highDefault, low), low).clamp(0, 20);
  // Beyond 1e21 a fixed point text is no longer exact; JavaScript's own.
  if (!value.isFinite || value.abs() >= 1e21) return numberToString(value);
  // Half way rounds away from zero.
  final scale = math.pow(10, high);
  final rounded = (value.abs() * scale).roundToDouble() / scale;
  var text = rounded.toStringAsFixed(high);
  var point = text.indexOf('.');
  if (point >= 0) {
    var end = text.length;
    while (end > point + 1 + low && text[end - 1] == '0') {
      end--;
    }
    if (end == point + 1) end = point;
    text = text.substring(0, end);
  }
  point = text.indexOf('.');
  final whole = point < 0 ? text : text.substring(0, point);
  final fraction = point < 0 ? '' : text.substring(point);
  final grouped = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) grouped.write(',');
    grouped.write(whole[i]);
  }
  final sign = value < 0 && rounded != 0 ? '-' : '';
  final symbol = switch (code) {
    null => '',
    'USD' => r'$',
    'EUR' => '€',
    'GBP' => '£',
    'JPY' => '¥',
    _ => '$code ',
  };
  return '$sign$symbol$grouped$fraction';
}

// --------------------------------------------------------------- compiler

/// A variable of a `let`, and whether it reads the feature, the zoom, the
/// state or which images there are.
typedef _Binding = ({
  _Eval eval,
  bool feature,
  bool zoom,
  bool state,
  bool images,
});

final class _Compiler {
  _Compiler({bool colors = false}) : _colors = colors;

  /// Whether the part being compiled gives the color the expression is for:
  /// CSS color texts among its outputs are then read here, once. Not in
  /// conditions and inputs, where a text is a text.
  bool _colors;

  // What the expression compiled so far reads; [_images]: which images
  // there are, in a `coalesce` of images.
  bool _feature = false, _zoom = false, _state = false, _images = false;

  // Whether the argument compiled last is a constant, and its value.
  bool _wasConstant = false;
  Object? _constantValue;

  final _variables = <Map<String, _Binding>>[];

  CompiledExpression compile(Expression expression) {
    final eval = _output(expression);
    return CompiledExpression._(
      eval,
      readsFeature: _feature,
      readsState: _state,
      readsZoom: _zoom,
    );
  }

  /// Compiles an argument: an expression, or a plain value.
  _Eval _compile(Object? argument) => _compileFor(argument, colors: false);

  /// Compiles [argument]; [colors] says whether it gives a color.
  _Eval _compileFor(Object? argument, {required bool colors}) {
    final outer = _colors;
    _colors = colors;
    final eval = _argument(argument);
    _colors = outer;
    return eval;
  }

  _Eval _argument(Object? argument) {
    _wasConstant = false;
    if (argument is! Expression) {
      _wasConstant = true;
      _constantValue = argument;
      return (_) => argument;
    }
    // Parts that read neither the feature nor the zoom are worked out
    // once, here.
    final feature = _feature, zoom = _zoom, state = _state, images = _images;
    _feature = _zoom = _state = _images = false;
    final eval = _node(argument);
    final constant = !_feature && !_zoom && !_images;
    _feature |= feature;
    _zoom |= zoom;
    _state |= state;
    _images |= images;
    _wasConstant = false;
    if (!constant) return eval;
    // A part that fails stays as it is and fails for every feature.
    final value = _guarded(eval, ExpressionScope());
    if (identical(value, _failed)) return eval;
    _wasConstant = true;
    _constantValue = value;
    return (_) => value;
  }

  /// Compiles an argument whose value can be the value of the whole
  /// expression: an output of `case`, `match`, `step`, `interpolate`,
  /// `coalesce` or `let`. Where the expression gives a color, or [color]
  /// says the output is one, a CSS color text is read here.
  _Eval _output(Object? argument, {bool color = false}) {
    final colors = _colors || color;
    final eval = _compileFor(argument, colors: colors);
    if (!colors || !_wasConstant) return eval;
    final value = _constantValue;
    if (value is! String) return eval;
    final parsed = parseCssColor(value);
    if (parsed == null) return eval;
    _constantValue = parsed;
    return (_) => parsed;
  }

  static void _arity(String name, List<Object?> args, int min, [int? max]) {
    if (args.length < min || (max != null && args.length > max)) {
      final takes = max == null
          ? 'at least $min'
          : min == max
          ? '$min'
          : '$min to $max';
      throw ArgumentError(
        'The expression "$name" takes $takes arguments, not ${args.length}.',
      );
    }
  }

  _Eval _node(Expression expression) {
    final name = expression.name;
    final args = expression.arguments;
    switch (name) {
      case 'literal':
        _arity(name, args, 1, 1);
        final value = args.single;
        return (_) => value;
      case 'zoom':
        _arity(name, args, 0, 0);
        _zoom = true;
        return (scope) => scope.zoom;
      case 'id':
        _arity(name, args, 0, 0);
        _feature = true;
        return (scope) => scope.id;
      case 'geometry-type':
        _arity(name, args, 0, 0);
        _feature = true;
        return (scope) => switch (scope.type) {
          GeometryType.point => 'Point',
          GeometryType.lineString => 'LineString',
          GeometryType.polygon => 'Polygon',
          GeometryType.unknown => 'Unknown',
        };
      case 'properties':
        _arity(name, args, 0, 0);
        _feature = true;
        return (scope) => scope.allProperties;
      case 'feature-state':
        _arity(name, args, 1, 1);
        _feature = _state = true;
        final key = _compile(args[0]);
        return (scope) {
          final k = key(scope);
          if (identical(k, _failed)) return k;
          if (k is! String) return scope.fail(_expected('string', k));
          return scope.state[k];
        };
      case 'get' || 'has':
        return _property(name, args);
      case 'e':
        _arity(name, args, 0, 0);
        return (_) => math.e;
      case 'pi':
        _arity(name, args, 0, 0);
        return (_) => math.pi;
      case 'ln2':
        _arity(name, args, 0, 0);
        return (_) => math.ln2;
      case 'coalesce':
        _arity(name, args, 1);
        final values = [for (final arg in args) _output(arg)];
        // An image that is not there gives way to the next value, as in
        // MapLibre; when the last one is such an image, the first one
        // asked for is the value.
        final images = [
          for (final arg in args) arg is Expression && arg.name == 'image',
        ];
        if (images.contains(true)) _images = true;
        return (scope) {
          String? asked;
          Object? v;
          for (var i = 0; i < values.length; i++) {
            v = values[i](scope);
            if (identical(v, _failed)) return v;
            if (images[i] && v is String && !scope.imageThere(v)) {
              asked ??= v;
              v = i == values.length - 1 ? asked : null;
            }
            if (v != null) return v;
          }
          return v;
        };
      case 'case':
        return _case(args);
      case 'match':
        return _match(args);
      case 'step':
        return _step(args);
      case 'interpolate' || 'interpolate-hcl' || 'interpolate-lab':
        return _interpolate(name, args);
      case '==' || '!=':
        _arity(name, args, 2, 2);
        final a = _compile(args[0]), b = _compile(args[1]);
        final equal = name == '==';
        return (scope) {
          final x = a(scope);
          if (identical(x, _failed)) return x;
          final y = b(scope);
          if (identical(y, _failed)) return y;
          return _equal(x, y) == equal;
        };
      case '<' || '<=' || '>' || '>=':
        return _order(name, args);
      case 'all' || 'any':
        final conditions = args.map(_compile).toList();
        final all = name == 'all';
        return (scope) {
          for (final condition in conditions) {
            final v = condition(scope);
            if (identical(v, _failed)) return v;
            if (v is! bool) return scope.fail(_expected('boolean', v));
            if (v != all) return v;
          }
          return all;
        };
      case '!':
        _arity(name, args, 1, 1);
        final condition = _compile(args[0]);
        return (scope) {
          final v = condition(scope);
          if (identical(v, _failed)) return v;
          if (v is! bool) return scope.fail(_expected('boolean', v));
          return !v;
        };
      case 'in':
        return _in(args);
      case 'index-of':
        return _indexOf(args);
      case 'slice':
        return _slice(args);
      case 'at':
        _arity(name, args, 2, 2);
        final index = _compile(args[0]), array = _compile(args[1]);
        return (scope) {
          final i = index(scope);
          if (identical(i, _failed)) return i;
          final list = array(scope);
          if (identical(list, _failed)) return list;
          if (i is! num) return scope.fail(_expected('number', i));
          if (list is! List) return scope.fail(_expected('array', list));
          if (i < 0) {
            return scope.fail('Array index out of bounds: $i < 0.');
          }
          if (i >= list.length) {
            return scope.fail(
              'Array index out of bounds: $i > ${list.length - 1}.',
            );
          }
          if (i != i.floorToDouble()) {
            return scope.fail(
              'Array index must be an integer, but found $i instead.',
            );
          }
          return list[i.toInt()];
        };
      case 'length':
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        return (scope) => switch (value(scope)) {
          final String text => text.runes.length,
          final List list => list.length,
          final v when identical(v, _failed) => v,
          final v => scope.fail(
            'Expected value to be of type string or array, but found '
            '${typeNameOf(v)} instead.',
          ),
        };
      case '+' || '*' || 'min' || 'max':
        _arity(name, args, 1);
        return _numbers(args, switch (name) {
          '+' => (a, b) => a + b,
          '*' => (a, b) => a * b,
          'min' => (a, b) => math.min(a, b),
          _ => (a, b) => math.max(a, b),
        });
      case '-':
        _arity(name, args, 1, 2);
        if (args.length == 1) return _unary(name, args, (a) => -a);
        return _numbers(args, (a, b) => a - b);
      case '/':
        _arity(name, args, 2, 2);
        return _numbers(args, (a, b) => a / b);
      case '%':
        _arity(name, args, 2, 2);
        // JavaScript's remainder: NaN for a division by zero.
        return _numbers(args, (a, b) => a.remainder(b));
      case '^':
        _arity(name, args, 2, 2);
        return _numbers(args, (a, b) => math.pow(a, b).toDouble());
      case 'sqrt':
        return _unary(name, args, (a) => math.sqrt(a));
      case 'abs':
        return _unary(name, args, (a) => a.abs());
      case 'ceil':
        return _unary(name, args, (a) => a.ceilToDouble());
      case 'floor':
        return _unary(name, args, (a) => a.floorToDouble());
      case 'round':
        // Half way rounds away from zero, as in MapLibre.
        return _unary(name, args, (a) => a.roundToDouble());
      case 'ln':
        return _unary(name, args, (a) => math.log(a));
      case 'log10':
        return _unary(name, args, (a) => math.log(a) / math.ln10);
      case 'log2':
        return _unary(name, args, (a) => math.log(a) / math.ln2);
      case 'sin':
        return _unary(name, args, (a) => math.sin(a));
      case 'cos':
        return _unary(name, args, (a) => math.cos(a));
      case 'tan':
        return _unary(name, args, (a) => math.tan(a));
      case 'asin':
        return _unary(name, args, (a) => math.asin(a));
      case 'acos':
        return _unary(name, args, (a) => math.acos(a));
      case 'atan':
        return _unary(name, args, (a) => math.atan(a));
      case 'to-number':
        _arity(name, args, 1);
        final values = args.map(_compile).toList();
        return (scope) {
          Object? last;
          for (final value in values) {
            final v = value(scope);
            if (identical(v, _failed)) return v;
            if (v == null) return 0;
            final number = _jsNumber(v);
            if (number != null) return number;
            last = v;
          }
          return scope.fail('Could not convert ${_jsonText(last)} to number.');
        };
      case 'to-string':
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        return (scope) {
          final v = value(scope);
          return identical(v, _failed) ? v : stringOf(v);
        };
      case 'to-boolean':
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        return (scope) {
          final v = value(scope);
          return identical(v, _failed) ? v : _truthy(v);
        };
      case 'to-color':
        _arity(name, args, 1);
        final values = args.map(_compile).toList();
        return (scope) {
          Object? last;
          for (final value in values) {
            final v = value(scope);
            if (identical(v, _failed)) return v;
            final color = colorOf(v);
            if (color != null) return color;
            last = v;
          }
          return scope.fail(
            'Could not parse color from value '
            "'${last is String ? last : _jsonText(last)}'",
          );
        };
      case 'number' || 'string' || 'boolean' || 'object':
        _arity(name, args, 1);
        final values = args.map(_compile).toList();
        bool fits(Object? v) => switch (name) {
          'number' => v is num,
          'string' => v is String,
          'boolean' => v is bool,
          _ => v is Map,
        };
        return (scope) {
          Object? last;
          for (final value in values) {
            final v = value(scope);
            if (identical(v, _failed)) return v;
            if (fits(v)) return v;
            last = v;
          }
          return scope.fail(_expected(name, last));
        };
      case 'array':
        return _array(args);
      case 'typeof':
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        return (scope) {
          final v = value(scope);
          return identical(v, _failed) ? v : typeNameOf(v);
        };
      case 'concat':
        final parts = args.map(_compile).toList();
        return (scope) {
          final text = StringBuffer();
          for (final part in parts) {
            final v = part(scope);
            if (identical(v, _failed)) return v;
            text.write(stringOf(v));
          }
          return text.toString();
        };
      case 'upcase' || 'downcase':
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        final up = name == 'upcase';
        return (scope) {
          final v = value(scope);
          if (identical(v, _failed)) return v;
          if (v is! String) return scope.fail(_expected('string', v));
          return up ? v.toUpperCase() : v.toLowerCase();
        };
      case 'number-format':
        return _numberFormat(args);
      case 'rgb' || 'rgba':
        final count = name == 'rgb' ? 3 : 4;
        _arity(name, args, count, count);
        final parts = args.map(_compile).toList();
        return (scope) {
          final values = <num>[];
          for (final part in parts) {
            final v = part(scope);
            if (identical(v, _failed)) return v;
            if (v is! num) return scope.fail(_expected('number', v));
            values.add(v);
          }
          final a = values.length > 3 ? values[3] : 1;
          final [r, g, b, ...] = values;
          if (!(r >= 0 && r <= 255 && g >= 0 && g <= 255) ||
              !(b >= 0 && b <= 255)) {
            return scope.fail(
              'Invalid rgba value [${values.join(', ')}]: \'r\', \'g\', and '
              '\'b\' must be between 0 and 255.',
            );
          }
          if (!(a >= 0 && a <= 1)) {
            return scope.fail(
              'Invalid rgba value [${values.join(', ')}]: \'a\' must be '
              'between 0 and 1.',
            );
          }
          return Color.from(
            alpha: a.toDouble(),
            red: r / 255,
            green: g / 255,
            blue: b / 255,
          );
        };
      case 'to-rgba':
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        return (scope) {
          final v = value(scope);
          if (identical(v, _failed)) return v;
          final color = colorOf(v);
          if (color == null) return scope.fail(_expected('color', v));
          return List<num>.unmodifiable([
            color.r * 255,
            color.g * 255,
            color.b * 255,
            color.a,
          ]);
        };
      case 'let':
        return _let(args);
      case 'var':
        _arity(name, args, 1, 1);
        final variable = args[0];
        for (final scope in _variables.reversed) {
          final binding = scope[variable];
          if (binding == null) continue;
          _feature |= binding.feature;
          _zoom |= binding.zoom;
          _state |= binding.state;
          _images |= binding.images;
          return binding.eval;
        }
        throw ArgumentError('The variable "$variable" is not defined.');
      case 'format':
        _arity(name, args, 1);
        // Plain text: the sections joined, without their fonts, colors and
        // pictures.
        final sections = [
          for (final arg in args)
            if (arg is! Map && !(arg is Expression && arg.name == 'image'))
              _compile(arg),
        ];
        return (scope) {
          final text = StringBuffer();
          for (final section in sections) {
            final v = section(scope);
            if (identical(v, _failed)) return v;
            text.write(stringOf(v));
          }
          return text.toString();
        };
      case 'image':
        // The name of the image; none for an empty name.
        _arity(name, args, 1, 1);
        final value = _compile(args[0]);
        return (scope) {
          final v = value(scope);
          if (identical(v, _failed) || v == null) return v;
          final text = stringOf(v);
          return text.isEmpty ? null : text;
        };
    }
    throw ArgumentError('The expression operator "$name" is not known.');
  }

  _Eval _property(String name, List<Object?> args) {
    _arity(name, args, 1, 2);
    final has = name == 'has';
    if (args.length == 1) {
      _feature = true;
      final key = args[0];
      if (key is String) {
        return has
            ? (scope) => scope.hasProperty(key)
            : (scope) => scope.property(key);
      }
    }
    final key = _compile(args[0]);
    final object = args.length == 2 ? _compile(args[1]) : null;
    return (scope) {
      final k = key(scope);
      if (identical(k, _failed)) return k;
      if (k is! String) return scope.fail(_expected('string', k));
      if (object == null) {
        return has ? scope.hasProperty(k) : scope.property(k);
      }
      final o = object(scope);
      if (identical(o, _failed)) return o;
      if (o is! Map) return scope.fail(_expected('object', o));
      return has ? o.containsKey(k) : o[k];
    };
  }

  _Eval _case(List<Object?> args) {
    if (args.length < 3 || args.length.isEven) {
      throw ArgumentError(
        'The expression "case" takes conditions with their outputs and a '
        'fallback, not ${args.length} arguments.',
      );
    }
    final conditions = <_Eval>[], outputs = <_Eval>[];
    for (var i = 0; i + 1 < args.length; i += 2) {
      conditions.add(_compile(args[i]));
      outputs.add(_output(args[i + 1]));
    }
    final fallback = _output(args.last);
    return (scope) {
      for (var i = 0; i < conditions.length; i++) {
        final v = conditions[i](scope);
        if (identical(v, _failed)) return v;
        if (v is! bool) return scope.fail(_expected('boolean', v));
        if (v) return outputs[i](scope);
      }
      return fallback(scope);
    };
  }

  _Eval _match(List<Object?> args) {
    if (args.length < 4 || args.length.isOdd) {
      throw ArgumentError(
        'The expression "match" takes an input, labels with their outputs '
        'and a fallback, not ${args.length} arguments.',
      );
    }
    final input = _compile(args[0]);
    final numbers = <num, int>{}, texts = <String, int>{};
    final outputs = <_Eval>[];
    for (var i = 1; i + 1 < args.length; i += 2) {
      final labels = args[i] is List ? args[i] as List : [args[i]];
      for (final label in labels) {
        switch (label) {
          case final num number:
            numbers.putIfAbsent(number, () => outputs.length);
          case final String text:
            texts.putIfAbsent(text, () => outputs.length);
          default:
            throw ArgumentError(
              'A label of "match" is not a number or a text: $label.',
            );
        }
      }
      outputs.add(_output(args[i + 1]));
    }
    final fallback = _output(args.last);
    return (scope) {
      final v = input(scope);
      if (identical(v, _failed)) return v;
      final index = switch (v) {
        final num number => numbers[number],
        final String text => texts[text],
        _ => null,
      };
      return index == null ? fallback(scope) : outputs[index](scope);
    };
  }

  /// The stops and outputs of a `step` or `interpolate` from [from] on.
  /// The outputs of an interpolation are numbers or colors: [colors] reads
  /// CSS color texts among them here.
  (List<double>, List<_Eval>) _stops(
    String name,
    List<Object?> args,
    int from, {
    bool colors = false,
  }) {
    final stops = <double>[];
    final outputs = <_Eval>[];
    for (var i = from; i + 1 < args.length; i += 2) {
      final stop = args[i];
      if (stop is! num) {
        throw ArgumentError('A stop of "$name" is not a number: $stop.');
      }
      if (stops.isNotEmpty && stop <= stops.last) {
        throw ArgumentError(
          'The stops of "$name" are not in rising order: $stop after '
          '${stops.last}.',
        );
      }
      stops.add(stop.toDouble());
      outputs.add(_output(args[i + 1], color: colors));
    }
    return (stops, outputs);
  }

  /// The index of the last of [stops] at most [input], or -1.
  static int _below(List<double> stops, double input) {
    var low = 0, high = stops.length - 1, found = -1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      if (stops[middle] <= input) {
        found = middle;
        low = middle + 1;
      } else {
        high = middle - 1;
      }
    }
    return found;
  }

  _Eval _step(List<Object?> args) {
    if (args.length < 2 || args.length.isOdd) {
      throw ArgumentError(
        'The expression "step" takes an input, a first output and stops '
        'with their outputs, not ${args.length} arguments.',
      );
    }
    final first = _output(args[1]);
    final (stops, outputs) = _stops('step', args, 2);
    // Without stops the first output, whatever the input; MapLibre needs
    // at least one.
    if (stops.isEmpty) {
      _unread(args[0]);
      return first;
    }
    final input = _compile(args[0]);
    return (scope) {
      final v = input(scope);
      if (identical(v, _failed)) return v;
      if (v is! num) return scope.fail(_expected('number', v));
      final index = _below(stops, v.toDouble());
      return index < 0 ? first(scope) : outputs[index](scope);
    };
  }

  _Eval _interpolate(String name, List<Object?> args) {
    if (args.length < 4 || args.length.isOdd) {
      throw ArgumentError(
        'The expression "$name" takes a curve, an input and stops with '
        'their outputs, not ${args.length} arguments.',
      );
    }
    final curve = args[0];
    if (curve is! Interpolation) {
      throw ArgumentError(
        'The expression "$name" needs ["linear"], ["exponential", base] or '
        '["cubic-bezier", x1, y1, x2, y2] first, not $curve.',
      );
    }
    final (stops, outputs) = _stops(name, args, 2, colors: true);
    // One stop is its output, whatever the input, as in MapLibre.
    if (stops.length == 1) {
      _unread(args[1]);
      return outputs.single;
    }
    final input = _compile(args[1]);
    return (scope) {
      final v = input(scope);
      if (identical(v, _failed)) return v;
      if (v is! num) return scope.fail(_expected('number', v));
      final x = v.toDouble();
      final index = _below(stops, x);
      if (index < 0) return outputs.first(scope);
      if (index == stops.length - 1) return outputs.last(scope);
      final t = interpolationFactor(curve, x, stops[index], stops[index + 1]);
      final a = outputs[index](scope);
      if (identical(a, _failed)) return a;
      final b = outputs[index + 1](scope);
      if (identical(b, _failed)) return b;
      return _mix(scope, a, b, t);
    };
  }

  /// Compiles [argument], which is never worked out, for its errors alone:
  /// what it reads does not count.
  void _unread(Object? argument) {
    final feature = _feature, zoom = _zoom, state = _state, images = _images;
    _compile(argument);
    _feature = feature;
    _zoom = zoom;
    _state = state;
    _images = images;
  }

  static Object? _mix(ExpressionScope scope, Object? a, Object? b, double t) {
    if (a is num && b is num) return a + (b - a) * t;
    if ((a is Color || a is String) && (b is Color || b is String)) {
      final from = colorOf(a), to = colorOf(b);
      if (from != null && to != null) return Color.lerp(from, to, t);
    }
    if (a is List && b is List && a.length == b.length) {
      final out = <num>[];
      for (var i = 0; i < a.length; i++) {
        final x = a[i], y = b[i];
        if (x is! num || y is! num) break;
        out.add(x + (y - x) * t);
      }
      if (out.length == a.length) return List<num>.unmodifiable(out);
    }
    return scope.fail(
      'Cannot interpolate between ${typeNameOf(a)} and ${typeNameOf(b)}.',
    );
  }

  _Eval _order(String name, List<Object?> args) {
    _arity(name, args, 2, 2);
    final a = _compile(args[0]), b = _compile(args[1]);
    bool compare(int order) => switch (name) {
      '<' => order < 0,
      '<=' => order <= 0,
      '>' => order > 0,
      _ => order >= 0,
    };
    return (scope) {
      final x = a(scope);
      if (identical(x, _failed)) return x;
      final y = b(scope);
      if (identical(y, _failed)) return y;
      if (x is num && y is num) {
        if (x.isNaN || y.isNaN) return false;
        return compare(x.compareTo(y));
      }
      if (x is String && y is String) return compare(x.compareTo(y));
      return scope.fail(
        'Expected arguments for "$name" to be (string, string) or (number, '
        'number), but found (${typeNameOf(x)}, ${typeNameOf(y)}) instead.',
      );
    };
  }

  /// Checks the needle of `in` and `index-of`.
  static String? _needleError(Object? needle) =>
      needle == null || needle is bool || needle is num || needle is String
      ? null
      : 'Expected first argument to be of type boolean, string, number or '
            'null, but found ${typeNameOf(needle)} instead';

  _Eval _in(List<Object?> args) {
    _arity('in', args, 2, 2);
    final needle = _compile(args[0]), haystack = _compile(args[1]);
    return (scope) {
      final n = needle(scope);
      if (identical(n, _failed)) return n;
      final h = haystack(scope);
      if (identical(h, _failed)) return h;
      if (!_truthy(h)) return false;
      final error = _needleError(n);
      if (error != null) return scope.fail(error);
      if (h is String) return h.contains(_jsString(n));
      if (h is List) return h.any((item) => _equal(item, n));
      return scope.fail(
        'Expected second argument to be of type array or string, but found '
        '${typeNameOf(h)} instead',
      );
    };
  }

  _Eval _indexOf(List<Object?> args) {
    _arity('index-of', args, 2, 3);
    final needle = _compile(args[0]), haystack = _compile(args[1]);
    final from = args.length > 2 ? _compile(args[2]) : null;
    return (scope) {
      final n = needle(scope);
      if (identical(n, _failed)) return n;
      final h = haystack(scope);
      if (identical(h, _failed)) return h;
      final error = _needleError(n);
      if (error != null) return scope.fail(error);
      var start = 0;
      if (from != null) {
        final f = from(scope);
        if (identical(f, _failed)) return f;
        if (f is! num) return scope.fail(_expected('number', f));
        start = f.isFinite ? math.max(0, f.truncate()) : 0;
      }
      if (h is String) {
        final runes = h.runes.toList();
        final wanted = _jsString(n).runes.toList();
        for (var i = start; i + wanted.length <= runes.length; i++) {
          var same = true;
          for (var k = 0; k < wanted.length && same; k++) {
            same = runes[i + k] == wanted[k];
          }
          if (same) return i;
        }
        return -1;
      }
      if (h is List) {
        for (var i = start; i < h.length; i++) {
          if (_equal(h[i], n)) return i;
        }
        return -1;
      }
      return scope.fail(
        'Expected second argument to be of type array or string, but found '
        '${typeNameOf(h)} instead.',
      );
    };
  }

  _Eval _slice(List<Object?> args) {
    _arity('slice', args, 2, 3);
    final input = _compile(args[0]), start = _compile(args[1]);
    final end = args.length > 2 ? _compile(args[2]) : null;
    return (scope) {
      final v = input(scope);
      if (identical(v, _failed)) return v;
      final s = start(scope);
      if (identical(s, _failed)) return s;
      if (s is! num) return scope.fail(_expected('number', s));
      Object? e;
      if (end != null) {
        e = end(scope);
        if (identical(e, _failed)) return e;
        if (e is! num) return scope.fail(_expected('number', e));
      }
      final List items;
      if (v is String) {
        items = v.runes.toList();
      } else if (v is List) {
        items = v;
      } else {
        return scope.fail(
          'Expected first argument to be of type array or string, but '
          'found ${typeNameOf(v)} instead',
        );
      }
      int index(num at) {
        if (at.isNaN) return 0;
        if (at.isInfinite) return at > 0 ? items.length : 0;
        final i = at.truncate();
        return (i < 0 ? items.length + i : i).clamp(0, items.length);
      }

      final from = index(s);
      final to = e is num ? index(e) : items.length;
      final part = from >= to ? const [] : items.sublist(from, to);
      return v is String
          ? String.fromCharCodes(part.cast<int>())
          : List<Object?>.unmodifiable(part);
    };
  }

  _Eval _array(List<Object?> args) {
    _arity('array', args, 1, 3);
    String? itemType;
    int? length;
    if (args.length >= 2) {
      final type = args[0];
      if (type is! String ||
          !const {'string', 'number', 'boolean'}.contains(type)) {
        throw ArgumentError(
          'The item type of "array" must be "string", "number" or '
          '"boolean", not $type.',
        );
      }
      itemType = type;
    }
    if (args.length == 3) {
      final n = args[1];
      if (n is! int || n < 0) {
        throw ArgumentError(
          'The length of "array" must be a whole number, not $n.',
        );
      }
      length = n;
    }
    final value = _compile(args.last);
    final expected = itemType == null
        ? 'array'
        : length == null
        ? 'array<$itemType>'
        : 'array<$itemType, $length>';
    return (scope) {
      final v = value(scope);
      if (identical(v, _failed)) return v;
      if (v is List &&
          (length == null || v.length == length) &&
          (itemType == null || v.every((x) => typeNameOf(x) == itemType))) {
        return v;
      }
      return scope.fail(_expected(expected, v));
    };
  }

  _Eval _numberFormat(List<Object?> args) {
    _arity('number-format', args, 2, 2);
    final options = args[1];
    if (options is! Map) {
      throw ArgumentError('The options of "number-format" are not an object.');
    }
    final input = _compile(args[0]);
    final min = options.containsKey('min-fraction-digits')
        ? _compile(options['min-fraction-digits'])
        : null;
    final max = options.containsKey('max-fraction-digits')
        ? _compile(options['max-fraction-digits'])
        : null;
    final currency = options.containsKey('currency')
        ? _compile(options['currency'])
        : null;
    return (scope) {
      final v = input(scope);
      if (identical(v, _failed)) return v;
      if (v is! num) return scope.fail(_expected('number', v));
      final low = min?.call(scope), high = max?.call(scope);
      final code = currency?.call(scope);
      for (final option in [low, high, code]) {
        if (identical(option, _failed)) return option;
      }
      // Intl.NumberFormat refuses digits that are not finite, and a
      // minimum above the maximum.
      for (final digits in [low, high]) {
        if (digits is num && !digits.isFinite) {
          return scope.fail(
            'The fraction digits of "number-format" are out of range: '
            '${numberToString(digits)}.',
          );
        }
      }
      if (low is num && high is num && low > high) {
        return scope.fail(
          'The minimum fraction digits of "number-format" are above its '
          'maximum: ${numberToString(low)} > ${numberToString(high)}.',
        );
      }
      return formatNumber(
        v,
        min: low is num ? low.toInt() : null,
        max: high is num ? high.toInt() : null,
        currency: code is String ? code : null,
      );
    };
  }

  _Eval _let(List<Object?> args) {
    if (args.length < 3 || args.length.isEven) {
      throw ArgumentError(
        'The expression "let" takes names with their values and a result, '
        'not ${args.length} arguments.',
      );
    }
    final bindings = <String, _Binding>{};
    for (var i = 0; i + 1 < args.length; i += 2) {
      final name = args[i];
      if (name is! String) {
        throw ArgumentError('A name of "let" is not a text: $name.');
      }
      // A value sees the variables around the let, not its siblings.
      final feature = _feature, zoom = _zoom, state = _state, images = _images;
      _feature = _zoom = _state = _images = false;
      final eval = _compile(args[i + 1]);
      bindings[name] = (
        eval: eval,
        feature: _feature,
        zoom: _zoom,
        state: _state,
        images: _images,
      );
      _feature |= feature;
      _zoom |= zoom;
      _state |= state;
      _images |= images;
    }
    _variables.add(bindings);
    try {
      return _output(args.last);
    } finally {
      _variables.removeLast();
    }
  }

  // Numbers are computed as doubles, as JavaScript computes them: whole
  // numbers do not wrap around, and 10 and 10.0 give the same results.

  _Eval _unary(String name, List<Object?> args, double Function(double) apply) {
    _arity(name, args, 1, 1);
    final value = _compile(args[0]);
    return (scope) {
      final v = value(scope);
      if (identical(v, _failed)) return v;
      if (v is! num) return scope.fail(_expected('number', v));
      return apply(v.toDouble());
    };
  }

  _Eval _numbers(List<Object?> args, double Function(double, double) combine) {
    final values = args.map(_compile).toList();
    return (scope) {
      double? result;
      for (final value in values) {
        final v = value(scope);
        if (identical(v, _failed)) return v;
        if (v is! num) return scope.fail(_expected('number', v));
        final number = v.toDouble();
        result = result == null ? number : combine(result, number);
      }
      return result;
    };
  }
}

// ------------------------------------------------- values of style layers

/// A number of a style layer at the zoom of a tile, for its features: one
/// for all of them, or one worked out for each.
final class FeatureNumber {
  /// [value] at [zoom].
  factory FeatureNumber(ZoomDouble value, double zoom) {
    final expression = value.expression;
    if (expression == null || !expression.dependsOnFeature) {
      return FeatureNumber._(value.at(zoom), null, zoom, 0);
    }
    return FeatureNumber._(
      value.fallback,
      compiledExpression(expression),
      zoom,
      value.fallback,
    );
  }

  FeatureNumber._(this.constant, this._compiled, this.zoom, this._fallback);

  /// The value of every feature, when [perFeature] is false.
  final double constant;

  final CompiledExpression? _compiled;
  final double _fallback;

  /// The zoom the value is worked out for.
  final double zoom;

  /// Whether the value differs from feature to feature.
  bool get perFeature => _compiled != null;

  /// The value of [feature].
  double of(MvtFeature feature) =>
      _compiled?.number(feature, zoom, _fallback) ?? constant;

  /// The value of [feature], which is [same] where the value is worked out
  /// for each feature without the zoom: [same] is then the value of the
  /// feature at another zoom.
  double ofOr(MvtFeature feature, double same) {
    final compiled = _compiled;
    if (compiled == null) return constant;
    return compiled.readsZoom
        ? compiled.number(feature, zoom, _fallback)
        : same;
  }
}

/// A color of a style layer at the zoom of a tile, for its features: one
/// for all of them, or one worked out for each.
final class FeatureColor {
  /// [value] at [zoom].
  factory FeatureColor(ZoomColor value, double zoom) {
    final expression = value.expression;
    if (expression == null || !expression.dependsOnFeature) {
      return FeatureColor._(value.at(zoom), null, zoom);
    }
    return FeatureColor._(
      value.fallback,
      compiledColorExpression(expression),
      zoom,
    );
  }

  FeatureColor._(this.constant, this._compiled, this.zoom);

  /// The color of every feature, when [perFeature] is false.
  final Color constant;

  final CompiledExpression? _compiled;

  /// The zoom the color is worked out for.
  final double zoom;

  /// Whether the color differs from feature to feature.
  bool get perFeature => _compiled != null;

  /// The color of [feature].
  Color of(MvtFeature feature) =>
      _compiled?.color(feature, zoom, constant) ?? constant;
}
