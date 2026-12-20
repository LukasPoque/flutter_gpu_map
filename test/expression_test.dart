import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

/// [json] read and worked out for a feature with [properties].
Object? eval(
  Object? json, {
  Map<String, Object?> properties = const {},
  Map<String, Object?> state = const {},
  Object? id,
  GeometryType type = GeometryType.unknown,
  double zoom = 0,
}) => Expression.fromJson(json).evaluate(
  properties: properties,
  state: state,
  id: id,
  geometryType: type,
  zoom: zoom,
);

/// Expects [json] to fail for [properties] with a message that contains
/// [message].
void fails(
  Object? json, [
  String message = '',
  Map<String, Object?> properties = const {},
]) {
  expect(
    () => eval(json, properties: properties),
    throwsA(
      isA<ExpressionException>().having(
        (e) => e.message,
        'message',
        contains(message),
      ),
    ),
  );
}

void main() {
  group('feature data', () {
    test('get, has, properties, id, geometry type', () {
      const properties = {'name': 'Gate', 'height': 12, 'empty': ''};
      expect(eval(['get', 'name'], properties: properties), 'Gate');
      expect(eval(['get', 'missing'], properties: properties), isNull);
      expect(eval(['has', 'height'], properties: properties), isTrue);
      expect(eval(['has', 'missing'], properties: properties), isFalse);
      expect(eval(['properties'], properties: properties), properties);
      expect(eval(['id'], id: 7), 7);
      expect(eval(['id']), isNull);
      expect(eval(['geometry-type'], type: GeometryType.polygon), 'Polygon');
      expect(eval(['geometry-type'], type: GeometryType.point), 'Point');
      expect(
        eval(['geometry-type'], type: GeometryType.lineString),
        'LineString',
      );
    });

    test('get and has from an object, and a computed key', () {
      final object = [
        'literal',
        {'a': 1, 'b': null},
      ];
      expect(eval(['get', 'a', object]), 1);
      expect(eval(['has', 'b', object]), isTrue);
      expect(eval(['has', 'c', object]), isFalse);
      fails(['get', 'a', 'text'], 'object');
      expect(
        eval(
          [
            'get',
            [
              'concat',
              'na',
              ['literal', 'me'],
            ],
          ],
          properties: {'name': 'X'},
        ),
        'X',
      );
    });

    test('feature-state and zoom', () {
      expect(eval(['feature-state', 'hover'], state: {'hover': true}), isTrue);
      expect(eval(['feature-state', 'hover']), isNull);
      expect(eval(['zoom'], zoom: 13.5), 13.5);
    });
  });

  group('decisions', () {
    test('coalesce takes the first value that is not null', () {
      expect(
        eval(
          [
            'coalesce',
            ['get', 'a'],
            ['get', 'b'],
            'none',
          ],
          properties: {'b': 0},
        ),
        0,
      );
      expect(
        eval([
          'coalesce',
          ['get', 'a'],
        ]),
        isNull,
      );
    });

    test('case takes the first true condition, and needs booleans', () {
      final json = [
        'case',
        [
          '>',
          ['get', 'h'],
          100,
        ],
        'tall',
        [
          '>',
          ['get', 'h'],
          10,
        ],
        'medium',
        'low',
      ];
      expect(eval(json, properties: {'h': 150}), 'tall');
      expect(eval(json, properties: {'h': 50}), 'medium');
      expect(eval(json, properties: {'h': 5}), 'low');
      fails(['case', 'yes', 1, 2], 'boolean');
    });

    test('match compares labels of one type, lists of labels too', () {
      final json = [
        'match',
        ['get', 'class'],
        'motorway',
        1,
        ['primary', 'secondary'],
        2,
        3,
      ];
      expect(eval(json, properties: {'class': 'motorway'}), 1);
      expect(eval(json, properties: {'class': 'secondary'}), 2);
      expect(eval(json, properties: {'class': 'path'}), 3);
      expect(eval(json), 3, reason: 'null matches no label');
      final numbers = [
        'match',
        ['get', 'n'],
        1,
        'one',
        'other',
      ];
      expect(eval(numbers, properties: {'n': 1.0}), 'one');
      expect(
        eval(numbers, properties: {'n': '1'}),
        'other',
        reason: 'a text is no number',
      );
    });

    test('step jumps at its stops', () {
      final json = [
        'step',
        ['get', 'n'],
        'a',
        10,
        'b',
        20,
        'c',
      ];
      expect(eval(json, properties: {'n': 5}), 'a');
      expect(eval(json, properties: {'n': 10}), 'b');
      expect(eval(json, properties: {'n': 19.9}), 'b');
      expect(eval(json, properties: {'n': 25}), 'c');
      fails(json, 'number');
    });

    test('interpolate: linear, exponential, cubic-bezier', () {
      List<Object?> over(List<Object> curve) => [
        'interpolate',
        curve,
        ['get', 'x'],
        0,
        0,
        10,
        100,
      ];
      expect(eval(over(['linear']), properties: {'x': 2.5}), 25);
      expect(eval(over(['linear']), properties: {'x': -5}), 0);
      expect(eval(over(['linear']), properties: {'x': 50}), 100);
      // Base 2: a third of the way at half the input, (2^5 - 1)/(2^10 - 1).
      expect(
        eval(over(['exponential', 2]), properties: {'x': 5}) as num,
        closeTo(100 * 31 / 1023, 1e-9),
      );
      // ease-in-out is symmetric: half way at half the input.
      final bezier = over(['cubic-bezier', 0.42, 0, 0.58, 1]);
      expect(eval(bezier, properties: {'x': 5}) as num, closeTo(50, 1e-4));
      expect(eval(bezier, properties: {'x': 2}) as num, lessThan(20));
    });

    test('interpolate mixes colors and lists of numbers', () {
      final color =
          eval(
                [
                  'interpolate',
                  ['linear'],
                  ['get', 'h'],
                  0,
                  '#000000',
                  100,
                  ['rgb', 255, 255, 255],
                ],
                properties: {'h': 50},
              )
              as Color;
      expect(color.r, closeTo(0.5, 0.01));
      expect(
        eval([
          'interpolate',
          ['linear'],
          ['zoom'],
          0,
          [
            'literal',
            [0, 10],
          ],
          10,
          [
            'literal',
            [10, 20],
          ],
        ], zoom: 5),
        [5, 15],
      );
      fails([
        'interpolate',
        ['linear'],
        ['zoom'],
        0,
        'a',
        10,
        'b',
      ], '');
    });
  });

  group('comparisons and logic', () {
    test('== and != compare type and value', () {
      expect(eval(['==', 1, 1.0]), isTrue);
      expect(eval(['==', '1', 1]), isFalse);
      expect(eval(['!=', '1', 1]), isTrue);
      expect(
        eval([
          '==',
          ['get', 'missing'],
          null,
        ]),
        isTrue,
      );
      expect(eval(['==', true, true]), isTrue);
    });

    test('< <= > >= need two numbers or two texts', () {
      expect(eval(['<', 1, 2]), isTrue);
      expect(eval(['<=', 2, 2]), isTrue);
      expect(eval(['>', 'b', 'a']), isTrue);
      expect(eval(['>=', 1, 2]), isFalse);
      fails([
        '<',
        ['get', 'missing'],
        1,
      ], '(null, number)');
      fails(['<', '1', 2], '(string, number)');
    });

    test('all, any and ! need booleans', () {
      expect(eval(['all']), isTrue);
      expect(eval(['any']), isFalse);
      expect(eval(['all', true, false]), isFalse);
      expect(eval(['any', false, true]), isTrue);
      expect(eval(['!', false]), isTrue);
      fails(['!', 1], 'boolean');
      // all stops at the first false: what follows is never worked out.
      expect(eval(['all', false, 'not a boolean']), isFalse);
    });
  });

  group('lists and texts', () {
    test('in looks in lists and texts', () {
      final list = [
        'literal',
        ['a', 'b', 1],
      ];
      expect(eval(['in', 'a', list]), isTrue);
      expect(eval(['in', 1, list]), isTrue);
      expect(eval(['in', '1', list]), isFalse);
      expect(eval(['in', 'ell', 'hello']), isTrue);
      expect(
        eval([
          'in',
          'x',
          ['get', 'missing'],
        ]),
        isFalse,
      );
      fails([
        'in',
        [
          'literal',
          [1],
        ],
        list,
      ], 'first argument');
    });

    test('index-of, slice, at, length', () {
      final list = [
        'literal',
        ['a', 'b', 'c', 'b'],
      ];
      expect(eval(['index-of', 'b', list]), 1);
      expect(eval(['index-of', 'b', list, 2]), 3);
      expect(eval(['index-of', 'z', list]), -1);
      expect(eval(['index-of', 'lo', 'hello']), 3);
      expect(eval(['slice', 'hello', 1, 3]), 'el');
      expect(eval(['slice', 'hello', -3]), 'llo');
      expect(eval(['slice', list, 2]), ['c', 'b']);
      expect(eval(['at', 1, list]), 'b');
      fails(['at', 4, list], 'out of bounds');
      fails(['at', -1, list], 'out of bounds');
      fails(['at', 1.5, list], 'integer');
      expect(eval(['length', 'héllo']), 5);
      expect(eval(['length', list]), 4);
      fails(['length', 3], 'string or array');
    });

    test('concat, upcase, downcase, format, image', () {
      expect(
        eval(
          [
            'concat',
            ['get', 'name'],
            ' (',
            ['get', 'ref'],
            ')',
          ],
          properties: {'name': 'Main Street', 'ref': 'B 1'},
        ),
        'Main Street (B 1)',
      );
      expect(
        eval([
          'concat',
          'a',
          ['get', 'missing'],
          3,
          1.5,
          true,
        ]),
        'a31.5true',
      );
      expect(eval(['upcase', 'abc']), 'ABC');
      expect(eval(['downcase', 'ABC']), 'abc');
      fails(['upcase', 1], 'string');
      expect(
        eval(
          [
            'format',
            ['get', 'name'],
            {'font-scale': 1.2},
            '\n',
            {},
            [
              'image',
              ['get', 'icon'],
            ],
            {},
            ['get', 'ref'],
            {
              'text-color': ['rgb', 255, 0, 0],
            },
          ],
          properties: {'name': 'A', 'ref': 'B', 'icon': 'bus'},
        ),
        'A\nB',
      );
      expect(
        eval(
          [
            'image',
            [
              'concat',
              ['get', 'class'],
              '_11',
            ],
          ],
          properties: {'class': 'bus'},
        ),
        'bus_11',
      );
    });

    test('number-format', () {
      Object? format(num value, [Map<String, Object?> options = const {}]) =>
          eval(['number-format', value, options]);
      expect(format(1234.5678), '1,234.568');
      expect(format(3), '3');
      expect(format(3.14159, {'max-fraction-digits': 2}), '3.14');
      expect(format(3, {'min-fraction-digits': 2}), '3.00');
      expect(format(-1234567.891, {'max-fraction-digits': 0}), '-1,234,568');
      expect(format(12.5, {'currency': 'EUR'}), '€12.50');
      expect(format(0.5, {'max-fraction-digits': 0}), '1');
      fails(['number-format', 'x', {}], 'number');
    });
  });

  group('math', () {
    test('arithmetic', () {
      expect(eval(['+', 1, 2, 3]), 6);
      expect(eval(['-', 5, 2]), 3);
      expect(eval(['-', 5]), -5);
      expect(eval(['*', 2, 3, 4]), 24);
      expect(eval(['/', 7, 2]), 3.5);
      expect(eval(['%', 7, 3]), 1);
      expect(eval(['%', -7, 3]), -1, reason: 'the sign of the dividend');
      expect(eval(['^', 2, 10]), 1024);
      expect(eval(['min', 3, 1, 2]), 1);
      expect(eval(['max', 3, 1, 2]), 3);
      fails([
        '*',
        ['get', 'lanes'],
        2,
      ], 'Expected value to be of type number, but found null');
      fails(['+', '1', 2], 'number');
    });

    test('functions and constants', () {
      expect(eval(['sqrt', 16]), 4);
      expect(eval(['abs', -3]), 3);
      expect(eval(['ceil', 1.2]), 2);
      expect(eval(['floor', -1.2]), -2);
      expect(eval(['round', 2.5]), 3);
      expect(eval(['round', -1.5]), -2, reason: 'away from zero');
      expect(eval(['ln', math.e]), closeTo(1, 1e-12));
      expect(eval(['log10', 1000]), closeTo(3, 1e-12));
      expect(eval(['log2', 8]), closeTo(3, 1e-12));
      expect(eval(['sin', 0]), 0);
      expect(eval(['cos', 0]), 1);
      expect(eval(['tan', 0]), 0);
      expect(eval(['asin', 1]), closeTo(math.pi / 2, 1e-12));
      expect(eval(['acos', 1]), 0);
      expect(eval(['atan', 1]), closeTo(math.pi / 4, 1e-12));
      expect(eval(['e']), math.e);
      expect(eval(['pi']), math.pi);
      expect(eval(['ln2']), math.ln2);
    });
  });

  group('types and conversions', () {
    test('to-number', () {
      expect(eval(['to-number', '12.5']), 12.5);
      expect(eval(['to-number', ' 7 ']), 7);
      expect(eval(['to-number', '0x10']), 16);
      expect(eval(['to-number', '']), 0);
      expect(eval(['to-number', true]), 1);
      expect(eval(['to-number', false]), 0);
      expect(
        eval([
          'to-number',
          ['get', 'missing'],
        ]),
        0,
      );
      expect(eval(['to-number', 'abc', '5']), 5, reason: 'the next one');
      fails(['to-number', 'abc'], 'Could not convert "abc" to number');
    });

    test('to-string', () {
      expect(eval(['to-string', 3]), '3');
      expect(eval(['to-string', 3.0]), '3');
      expect(eval(['to-string', 0.25]), '0.25');
      expect(eval(['to-string', true]), 'true');
      expect(
        eval([
          'to-string',
          ['get', 'missing'],
        ]),
        '',
      );
      expect(
        eval([
          'to-string',
          ['rgb', 255, 0, 0],
        ]),
        'rgba(255,0,0,1)',
      );
      expect(
        eval([
          'to-string',
          [
            'literal',
            [1, 'a'],
          ],
        ]),
        '[1,"a"]',
      );
    });

    test('to-boolean', () {
      for (final (value, truth) in [
        (0, false),
        (1, true),
        ('', false),
        ('x', true),
        (null, false),
        (false, false),
      ]) {
        expect(eval(['to-boolean', value]), truth, reason: '$value');
      }
    });

    test('to-color, rgb, rgba, to-rgba', () {
      expect(eval(['to-color', '#ff0000']), const Color(0xFFFF0000));
      expect(eval(['to-color', 'nonsense', 'blue']), const Color(0xFF0000FF));
      fails(['to-color', 'nonsense'], 'Could not parse color');
      expect(eval(['rgb', 0, 128, 255]), const Color(0xFF0080FF));
      final half = eval(['rgba', 255, 0, 0, 0.5]) as Color;
      expect(half.a, 0.5);
      fails(['rgb', 300, 0, 0], 'between 0 and 255');
      fails(['rgba', 0, 0, 0, 2], 'between 0 and 1');
      expect(eval(['to-rgba', '#ff8000']), [255, 128, 0, 1]);
    });

    test('number, string, boolean, object and array assert types', () {
      expect(eval(['number', 'a', 3]), 3);
      fails(['number', 'a'], 'Expected value to be of type number');
      expect(eval(['string', 'a']), 'a');
      expect(eval(['boolean', false]), isFalse);
      fails([
        'object',
        [
          'literal',
          [1],
        ],
      ], 'object');
      expect(
        eval([
          'array',
          'number',
          2,
          [
            'literal',
            [1, 2],
          ],
        ]),
        [1, 2],
      );
      fails([
        'array',
        'string',
        [
          'literal',
          [1],
        ],
      ], 'array<string>');
    });

    test('typeof', () {
      expect(eval(['typeof', 1]), 'number');
      expect(eval(['typeof', 'a']), 'string');
      expect(eval(['typeof', true]), 'boolean');
      expect(
        eval([
          'typeof',
          ['get', 'x'],
        ]),
        'null',
      );
      expect(
        eval([
          'typeof',
          ['rgb', 0, 0, 0],
        ]),
        'color',
      );
      expect(
        eval([
          'typeof',
          [
            'literal',
            [1, 2],
          ],
        ]),
        'array<number, 2>',
      );
      expect(
        eval([
          'typeof',
          [
            'literal',
            {'a': 1},
          ],
        ]),
        'object',
      );
    });
  });

  group('variables', () {
    test('let and var', () {
      expect(
        eval(
          [
            'let',
            'double',
            [
              '*',
              ['get', 'n'],
              2,
            ],
            [
              '+',
              ['var', 'double'],
              ['var', 'double'],
            ],
          ],
          properties: {'n': 3},
        ),
        12,
      );
      expect(
        () => Expression.fromJson(['var', 'nowhere']),
        throwsArgumentError,
      );
    });
  });

  group('reading', () {
    test('unknown operators and wrong arities are argument errors', () {
      expect(
        () => Expression.fromJson(['frobnicate', 1]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => '${e.message}',
            'message',
            contains('"frobnicate"'),
          ),
        ),
      );
      expect(
        () => Expression.fromJson([
          'collator',
          {'case-sensitive': true},
        ]),
        throwsArgumentError,
      );
      expect(() => Expression.fromJson(['get']), throwsArgumentError);
      expect(() => Expression.fromJson(['/', 1]), throwsArgumentError);
      expect(
        () => Expression.fromJson([
          'match',
          ['get', 'a'],
          'x',
        ]),
        throwsArgumentError,
      );
      expect(
        () => Expression.fromJson([
          'interpolate',
          ['linear'],
          ['zoom'],
          10,
          1,
          5,
          2,
        ]),
        throwsArgumentError,
        reason: 'stops in falling order',
      );
      expect(() => Expression.fromJson([1, 2]), throwsArgumentError);
      expect(() => Expression.fromJson({'a': 1}), throwsArgumentError);
      expect(() => Expression('nonsense'), throwsArgumentError);
    });

    test('fromJson and the constructors make equal expressions', () {
      expect(
        Expression.fromJson(['get', 'name']),
        const Expression.get('name'),
      );
      expect(Expression.fromJson(['zoom']), Expression.zoom);
      expect(
        Expression.fromJson([
          '*',
          ['get', 'lanes'],
          2,
        ]),
        const Expression.get('lanes') * 2,
      );
      expect(
        Expression.fromJson([
          'concat',
          ['get', 'name'],
          ['literal', ' ('],
          ['get', 'ref'],
          ')',
        ]),
        const Expression.concat([
          Expression.get('name'),
          ' (',
          Expression.get('ref'),
          ')',
        ]),
      );
      expect(
        Expression.fromJson([
          'match',
          ['get', 'class'],
          'motorway',
          '#ff0000',
          ['primary', 'secondary'],
          '#00ff00',
          '#0000ff',
        ]),
        const Expression.match(Expression.get('class'), [
          ('motorway', '#ff0000'),
          (['primary', 'secondary'], '#00ff00'),
        ], '#0000ff'),
      );
      expect(
        Expression.fromJson([
          'interpolate',
          ['exponential', 2],
          ['get', 'h'],
          0,
          1,
          10,
          2,
        ]),
        const Expression.interpolate(Expression.get('h'), [
          (0, 1),
          (10, 2),
        ], curve: Interpolation.exponential(2)),
      );
      expect(
        Expression.fromJson([
          'step',
          ['zoom'],
          0,
          10,
          1,
        ]),
        const Expression.step(Expression.zoom, 0, [(10, 1)]),
      );
      expect(
        Expression.fromJson([
          'case',
          ['has', 'a'],
          1,
          2,
        ]),
        const Expression.cases([(Expression.has('a'), 1)], 2),
      );
      expect(
        Expression.fromJson([
          'all',
          [
            '!',
            ['has', 'a'],
          ],
          true,
        ]),
        const Expression.all([Expression.not(Expression.has('a')), true]),
      );
      expect(
        Expression.fromJson(['feature-state', 'hover']),
        const Expression.featureState('hover'),
      );
      expect(Expression.fromJson(3), const Expression.literal(3));
      expect(Expression.fromJson(['literal', 3]), const Expression.literal(3));
      expect(
        Expression.fromJson(['rgba', 255, 0, 0, 1]),
        const Expression.literal(Color(0xFFFF0000)),
      );
      expect(
        Expression.fromJson([
          'concat',
          ['rgba', 255, 0, 0, 1],
        ]),
        const Expression.concat([Color(0xFFFF0000)]),
      );
      // Equal expressions hash alike, and differ where they differ.
      expect(
        Expression.fromJson([
          '*',
          ['get', 'lanes'],
          2,
        ]).hashCode,
        (const Expression.get('lanes') * 2).hashCode,
      );
      expect(
        const Expression.get('lanes') * 2,
        isNot(const Expression.get('lanes') * 3),
      );
      expect(const Expression.get('a'), isNot(const Expression.has('a')));
    });

    test('toJson reads back as the same expression', () {
      final documents = <Object?>[
        [
          'match',
          ['get', 'class'],
          ['primary', 'secondary'],
          1,
          'motorway',
          2,
          0,
        ],
        [
          'interpolate',
          ['cubic-bezier', 0.4, 0, 0.6, 1],
          ['zoom'],
          10,
          ['rgba', 255, 0, 0, 1],
          14,
          '#00f',
        ],
        [
          'step',
          ['get', 'n'],
          'a',
          5,
          'b',
        ],
        [
          'let',
          'x',
          ['get', 'a'],
          [
            '+',
            ['var', 'x'],
            1,
          ],
        ],
        [
          'in',
          ['get', 'class'],
          [
            'literal',
            ['a', 'b'],
          ],
        ],
        [
          'format',
          ['get', 'name'],
          {
            'font-scale': 0.8,
            'text-font': [
              'literal',
              ['Noto Sans'],
            ],
          },
        ],
        [
          'number-format',
          ['get', 'n'],
          {'max-fraction-digits': 1},
        ],
        'text',
        null,
        [
          'literal',
          {'a': 1},
        ],
      ];
      for (final document in documents) {
        final expression = Expression.fromJson(document);
        final json = jsonDecode(jsonEncode(expression.toJson()));
        expect(Expression.fromJson(json), expression, reason: '$document');
        expect(json, document, reason: 'written as read');
      }
      final built =
          Expression.coalesce([Expression.get('a'), const Color(0xFF00FF00)]) +
          1;
      expect(Expression.fromJson(built.toJson()), built);
      expect('$built', contains('coalesce'));
    });

    test('says what it reads', () {
      final height = Expression.fromJson(['get', 'height']);
      expect(height.dependsOnFeature, isTrue);
      expect(height.readsState, isFalse);
      expect(height.readsZoom, isFalse);
      final zoom = Expression.fromJson([
        'interpolate',
        ['linear'],
        ['zoom'],
        0,
        1,
        10,
        2,
      ]);
      expect(zoom.dependsOnFeature, isFalse);
      expect(zoom.readsZoom, isTrue);
      final state = Expression.fromJson([
        'case',
        [
          'boolean',
          ['feature-state', 'hover'],
          false,
        ],
        1,
        0,
      ]);
      expect(state.readsState, isTrue);
      expect(state.dependsOnFeature, isTrue);
      final variable = Expression.fromJson([
        'let',
        'h',
        ['get', 'height'],
        ['var', 'h'],
      ]);
      expect(variable.dependsOnFeature, isTrue);
      expect(Expression.fromJson(['+', 1, 2]).dependsOnFeature, isFalse);
    });
  });

  group('style values', () {
    test('ZoomDouble.expression: per feature, with a fallback', () {
      final width = ZoomDouble.expression(
        const Expression.get('lanes') * 2,
        fallback: 1,
      );
      expect(width.dependsOnFeature, isTrue);
      expect(width.isConstant, isFalse);
      expect(width.at(14), 1, reason: 'a feature without properties');
      expect(
        width,
        ZoomDouble.expression(const Expression.get('lanes') * 2, fallback: 1),
      );
      expect(
        width,
        isNot(
          ZoomDouble.expression(const Expression.get('lanes') * 2, fallback: 2),
        ),
      );
      final byZoom = ZoomDouble.expression(
        Expression.fromJson([
          'interpolate',
          ['linear'],
          ['zoom'],
          10,
          1,
          20,
          11,
        ]),
      );
      expect(byZoom.dependsOnFeature, isFalse);
      expect(byZoom.at(15), 6);
    });

    test('ZoomColor.expression reads colors and CSS texts', () {
      final color = ZoomColor.expression(
        Expression.fromJson([
          'match',
          ['get', 'kind'],
          'park',
          '#00ff00',
          'nonsense',
        ]),
        fallback: const Color(0xFF123456),
      );
      expect(color.at(12), const Color(0xFF123456));
      expect(color.dependsOnFeature, isTrue);
    });

    test('Filter.expression compares by value and reads states', () {
      final tall = Filter.expression(const Expression.get('h').greaterThan(10));
      expect(
        tall,
        Filter.expression(const Expression.get('h').greaterThan(10)),
      );
      expect(tall.readsState, isFalse);
      expect(
        const Filter.expression(Expression.featureState('hover')).readsState,
        isTrue,
      );
    });

    test('style layers whose values read a state say so', () {
      final layer = FillStyle(
        id: 'parks',
        color: ZoomColor.expression(
          Expression.fromJson([
            'case',
            [
              'boolean',
              ['feature-state', 'hover'],
              false,
            ],
            '#ff0000',
            '#00ff00',
          ]),
        ),
      );
      expect(layer.readsState, isTrue);
      expect(
        const FillStyle(
          id: 'plain',
          color: ZoomColor(Color(0xFF000000)),
        ).readsState,
        isFalse,
      );
      expect(
        SymbolStyle(
          id: 'names',
          text: Expression.fromJson([
            'to-string',
            ['feature-state', 'count'],
          ]),
        ).readsState,
        isTrue,
      );
    });
  });
}
