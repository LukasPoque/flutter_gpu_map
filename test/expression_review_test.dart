// Expressions as MapLibre works them out, and values that fail for one
// feature without breaking anything else.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_gpu_map/src/style/sprite_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

const _tile = TileId(14, 8802, 5373);
const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');

Object? eval(Object? json, {Map<String, Object?> properties = const {}}) =>
    Expression.fromJson(json).evaluate(properties: properties);

/// One feature of [type] at [x], [y] with [properties], in the layer
/// `things`.
MvtFeature feature(
  Map<String, Object?> properties, {
  GeometryType type = GeometryType.point,
}) {
  final bytes = encodeVectorTile([
    TileFeature(
      type,
      [
        type == GeometryType.point
            ? Int32List.fromList([2048, 2048])
            : Int32List.fromList([0, 2048, 4096, 2048]),
      ],
      properties: properties,
      id: 1,
    ),
  ], layer: 'things')!;
  return MvtTile.decode(bytes).layers['things']!.features.single;
}

/// A style document with one vector source and [layers].
Map<String, Object?> document(List<Map<String, Object?>> layers) => {
  'version': 8,
  'sources': <String, Object?>{
    'omt': <String, Object?>{
      'type': 'vector',
      'tiles': ['https://tiles.example.com/{z}/{x}/{y}.pbf'],
    },
  },
  'layers': layers,
};

/// The filter a style document's line layer with [filter] is read into.
Filter readFilter(Object filter) {
  final style = MapStyleJson.parse(
    document([
      {
        'id': 'lines',
        'type': 'line',
        'source': 'omt',
        'source-layer': 'things',
        'filter': filter,
      },
    ]),
  );
  return style.layers.single.filter!;
}

void main() {
  group('arithmetic of whole numbers, as in JavaScript', () {
    // MapLibre's "%" is JavaScript's: 5 % 0 is NaN, which makes a value
    // its default. Dart's ints would throw for a division by zero.
    test('"%" by a whole zero is NaN, not an exception', () {
      expect(eval(['%', 5, 0]), isNaN);
      expect(
        eval(
          [
            '%',
            ['get', 'a'],
            ['get', 'b'],
          ],
          properties: {'a': 5, 'b': 0},
        ),
        isNaN,
      );
    });

    test('a feature whose "%" divides by zero gets only its own fallback', () {
      final bytes = encodeVectorTile([
        for (final (i, lanes) in [2, 0, 3].indexed)
          TileFeature(
            GeometryType.lineString,
            [
              Int32List.fromList([0, (i + 1) * 1000, 4096, (i + 1) * 1000]),
            ],
            properties: {'lanes': lanes},
            id: i + 1,
          ),
      ], layer: 'roads')!;
      TileMeshData build() => buildTileMesh(
        TileBuildJob(
          bytes: bytes,
          tile: _tile,
          styleZoom: 14,
          style: MapStyle(
            source: _source,
            layers: [
              LineStyle(
                id: 'roads',
                sourceLayer: 'roads',
                color: const ZoomColor(ui.Color(0xFF000000)),
                width: ZoomDouble.expression(
                  Expression.fromJson([
                    '+',
                    1,
                    [
                      '%',
                      10,
                      ['get', 'lanes'],
                    ],
                  ]),
                  fallback: 5,
                ),
              ),
            ],
          ),
        ),
      );
      expect(build, returnsNormally);
      // 10 % 2 + 1, the fallback, 10 % 3 + 1.
      expect(build().flat.widths.toSet(), {1, 5, 2});
    });

    test('a style document with "%" by zero is read', () {
      expect(
        () => MapStyleJson.parse(
          document([
            {
              'id': 'lines',
              'type': 'line',
              'source': 'omt',
              'source-layer': 'things',
              'paint': {
                'line-width': ['%', 10, 0],
              },
            },
          ]),
        ),
        returnsNormally,
      );
    });

    test('to-number and to-color of NaN fail as expressions do', () {
      // MapLibre: "Could not convert null to number." (JSON.stringify of
      // NaN), an error that makes the value its default. jsonEncode would
      // throw for NaN.
      final nan = [
        '/',
        ['get', 'a'],
        ['get', 'b'],
      ];
      const zeros = {'a': 0, 'b': 0};
      expect(
        () => eval(['to-number', nan], properties: zeros),
        throwsA(isA<ExpressionException>()),
      );
      expect(
        () => eval(['to-color', nan], properties: zeros),
        throwsA(isA<ExpressionException>()),
      );
      expect(
        ZoomDouble.expression(
          Expression.fromJson(['to-number', nan]),
          fallback: 1,
        ).valueFor(feature(zeros), 14),
        1,
      );
    });

    test('a constant that fails is read, and fails when worked out', () {
      // Parts that are the same for every feature are worked out while
      // the expression is read; a failure there is no Dart error.
      final expression = Expression.fromJson([
        'number-format',
        1.5,
        {
          'min-fraction-digits': ['/', 0, 0],
        },
      ]);
      expect(expression.evaluate, throwsA(isA<ExpressionException>()));
    });

    test('a style document warns about a constant value that fails', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document([
          {
            'id': 'lines',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'things',
            'paint': {
              'line-width': ['number', 'abc'],
            },
          },
        ]),
        onWarning: warnings.add,
      );
      expect((style.layers.single as LineStyle).width.at(10), 1);
      expect(warnings, [allOf(contains('"lines"'), contains('"line-width"'))]);
    });

    test('whole and fractional numbers give the same results', () {
      for (final (a, b) in [
        (['^', 10, 20], ['^', 10.0, 20.0]),
        (['%', 7, 0], ['%', 7.0, 0.0]),
        (['*', 3037000500, 3037000500], ['*', 3037000500.0, 3037000500.0]),
      ]) {
        final whole = eval(a)! as num, fraction = eval(b)! as num;
        expect(
          whole.isNaN ? fraction.isNaN : whole == fraction,
          isTrue,
          reason: '$a',
        );
      }
    });

    test('large products and powers do not wrap around', () {
      // JavaScript: 1e20 and 2^64. Dart's ints would wrap at 2^63 on
      // native platforms (the web gives these numbers anyway).
      expect((eval(['^', 10, 20])! as num).toDouble(), 1e20);
      expect(
        (eval(['*', 4294967296, 4294967296])! as num).toDouble(),
        18446744073709551616.0,
      );
    });
  });

  group('filters read into the filters of the package', () {
    // Expression filters become filters of the package only where those
    // decide as MapLibre does; Filter.expression of the same JSON gives
    // MapLibre's answer.
    test('to-number converts the property before comparing', () {
      final json = [
        '>',
        [
          'to-number',
          ['get', 'ele'],
        ],
        1000,
      ];
      final ele = feature({'ele': '1500'});
      expect(Filter.expression(Expression.fromJson(json)).matches(ele), isTrue);
      expect(readFilter(json).matches(ele), isTrue);
    });

    test('to-string converts the property before comparing', () {
      final json = [
        '==',
        [
          'to-string',
          ['get', 'ref'],
        ],
        '5',
      ];
      final ref = feature({'ref': 5});
      expect(Filter.expression(Expression.fromJson(json)).matches(ref), isTrue);
      expect(readFilter(json).matches(ref), isTrue);
    });

    test('typeof compares the type, not only whether there is a value', () {
      final json = [
        '==',
        [
          'typeof',
          ['get', 'x'],
        ],
        'string',
      ];
      final number = feature({'x': 5});
      expect(
        Filter.expression(Expression.fromJson(json)).matches(number),
        isFalse,
      );
      expect(readFilter(json).matches(number), isFalse);
    });

    test('in with a text to look in is an expression, not the old syntax', () {
      // MapLibre's isExpressionFilter: a list as the third element makes
      // it an expression; "park" is looked for in the text of "tags".
      final json = [
        'in',
        'park',
        ['get', 'tags'],
      ];
      final tagged = feature({'tags': 'park;garden'});
      expect(
        Filter.expression(Expression.fromJson(json)).matches(tagged),
        isTrue,
      );
      expect(readFilter(json).matches(tagged), isTrue);
    });
  });

  group('expression filters that may fail', () {
    // A part that fails makes the whole filter leave the feature out, also
    // under "any" and "!", where a false part would not.
    final notANumber = {'x': 'abc', 'y': 1};

    test('any with a part that fails leaves the feature out', () {
      final json = [
        'any',
        [
          '<',
          ['get', 'x'],
          5,
        ],
        [
          '==',
          ['get', 'y'],
          1,
        ],
      ];
      expect(
        Filter.expression(
          Expression.fromJson(json),
        ).matches(feature(notANumber)),
        isFalse,
      );
      expect(readFilter(json).matches(feature(notANumber)), isFalse);
    });

    test('! of a comparison that fails leaves the feature out', () {
      final json = [
        '!',
        [
          '<',
          ['get', 'x'],
          5,
        ],
      ];
      expect(readFilter(json).matches(feature(notANumber)), isFalse);
      expect(readFilter(json).matches(feature({'x': 7})), isTrue);
    });

    test('the geometry type of a vector tile is never Multi...', () {
      final polygon = feature({}, type: GeometryType.polygon);
      expect(
        readFilter([
          '==',
          ['geometry-type'],
          'MultiPolygon',
        ]).matches(polygon),
        isFalse,
      );
      expect(
        readFilter([
          'match',
          ['geometry-type'],
          ['Polygon', 'MultiPolygon'],
          true,
          false,
        ]).matches(polygon),
        isTrue,
      );
    });

    test('exact forms stay filters of the package', () {
      expect(
        readFilter([
          'all',
          [
            '==',
            ['get', 'class'],
            'park',
          ],
          [
            '<',
            ['get', 'rank'],
            5,
          ],
          [
            '!',
            ['has', 'hide'],
          ],
        ]),
        const Filter.all([
          Filter.eq('class', 'park'),
          Filter.lt('rank', 5),
          Filter.not(Filter.has('hide')),
        ]),
      );
      expect(
        readFilter([
          'boolean',
          ['feature-state', 'hover'],
          false,
        ]),
        const Filter.state('hover'),
      );
      expect(
        readFilter([
          'in',
          ['get', 'class'],
          [
            'literal',
            ['a', 'b'],
          ],
        ]),
        const Filter.isIn('class', ['a', 'b']),
      );
    });

    test('filters of the old syntax are read as before', () {
      expect(
        readFilter([r'==', r'$type', 'Polygon']),
        const Filter.geometry(GeometryType.polygon),
      );
      expect(
        readFilter(['in', 'class', 'a', 'b']),
        const Filter.isIn('class', ['a', 'b']),
      );
      expect(readFilter(['!has', 'name']), const Filter.notHas('name'));
    });
  });

  group('images in coalesce', () {
    // MapLibre's coalesce skips an image that the sprite sheet does not
    // have and takes the next one: the usual fallback icon.
    test('a missing image gives way to the next one', () {
      final bytes = encodeVectorTile([
        TileFeature(
          GeometryType.point,
          [
            Int32List.fromList([2048, 2048]),
          ],
          properties: {'maki': 'unknown-shop'},
          id: 1,
        ),
      ], layer: 'poi')!;
      final mesh = buildTileMesh(
        TileBuildJob(
          bytes: bytes,
          tile: _tile,
          styleZoom: 14,
          sprites: parseSpriteIndex({
            'marker': {'x': 0, 'y': 0, 'width': 16, 'height': 16},
          }),
          spriteWidth: 16,
          spriteHeight: 16,
          style: MapStyle(
            source: _source,
            layers: [
              SymbolStyle(
                id: 'poi',
                sourceLayer: 'poi',
                icon: Expression.fromJson([
                  'coalesce',
                  [
                    'image',
                    ['get', 'maki'],
                  ],
                  ['image', 'marker'],
                ]),
              ),
            ],
          ),
        ),
      );
      expect(mesh.labels.single.icon, 'marker');
    });
  });

  group('images', () {
    test('an empty image name is no image', () {
      expect(eval(['image', '']), isNull);
    });

    test('evaluate knows which images there are', () {
      final json = [
        'coalesce',
        ['image', 'a'],
        ['image', 'b'],
      ];
      expect(Expression.fromJson(json).evaluate(availableImages: {'b'}), 'b');
      // None there: the first one asked for, as MapLibre gives it.
      expect(
        Expression.fromJson(json).evaluate(availableImages: const {}),
        'a',
      );
      // Not told: every image counts as there.
      expect(Expression.fromJson(json).evaluate(), 'a');
    });
  });

  group('texts', () {
    test('number-format keeps an explicit maximum below the currency '
        'digits', () {
      // Intl.NumberFormat: minimumFractionDigits defaults to
      // min(2, maximumFractionDigits) for a currency.
      expect(
        eval([
          'number-format',
          1234.5,
          {'currency': 'EUR', 'max-fraction-digits': 0},
        ]),
        '€1,235',
      );
    });

    test('in: null is not found in a text', () {
      // JavaScript: "abc".indexOf(null) looks for "null".
      expect(
        eval([
          'in',
          ['get', 'missing'],
          'abc',
        ]),
        isFalse,
      );
    });

    test('a text field read as properties writes numbers as to-string '
        'does', () {
      final style = MapStyleJson.parse(
        document([
          {
            'id': 'peaks',
            'type': 'symbol',
            'source': 'omt',
            'source-layer': 'things',
            'layout': {
              'text-field': [
                'to-string',
                ['get', 'ele'],
              ],
            },
          },
        ]),
      );
      final bytes = encodeVectorTile([
        TileFeature(
          GeometryType.point,
          [
            Int32List.fromList([2048, 2048]),
          ],
          properties: {'ele': 2962.0},
          id: 1,
        ),
      ], layer: 'things')!;
      final mesh = buildTileMesh(
        TileBuildJob(bytes: bytes, tile: _tile, styleZoom: 14, style: style),
      );
      expect(mesh.labels.single.text, '2962');
    });
  });

  group('more texts', () {
    test('number-format chooses its digits as Intl.NumberFormat', () {
      expect(
        eval([
          'number-format',
          1234.5,
          {'currency': 'EUR'},
        ]),
        '€1,234.50',
      );
      expect(
        eval([
          'number-format',
          1234.56,
          {'max-fraction-digits': 1},
        ]),
        '1,234.6',
      );
      expect(
        eval([
          'number-format',
          1,
          {'min-fraction-digits': 4},
        ]),
        '1.0000',
      );
      // A minimum above the maximum is an error, as Intl's RangeError.
      expect(
        () => eval([
          'number-format',
          1,
          {'min-fraction-digits': 2, 'max-fraction-digits': 1},
        ]),
        throwsA(isA<ExpressionException>()),
      );
    });

    test('index-of looks for null as JavaScript writes it', () {
      expect(eval(['index-of', null, 'is null']), 3);
    });

    test('text properties of a Dart style write numbers as to-string', () {
      const layer = SymbolStyle(id: 'peaks', textProperties: ['ele']);
      expect(labelTextOf(layer, feature({'ele': 2962.0})), '2962');
      expect(labelTextOf(layer, feature({'ele': 2962.5})), '2962.5');
    });

    test('a color text stays a text where it is no color', () {
      final json = [
        'case',
        ['has', 'x'],
        'hsl(0, 100%, 50%)',
        'blue',
      ];
      expect(Expression.fromJson(json).evaluate(), 'blue');
      final color = ZoomColor.expression(Expression.fromJson(json));
      expect(color.valueFor(feature({}), 0), const ui.Color(0xFF0000FF));
      expect(color.valueFor(feature({'x': 1}), 0), const ui.Color(0xFFFF0000));
      expect(
        labelTextOf(
          SymbolStyle(id: 'names', text: Expression.fromJson(json)),
          feature({}),
        ),
        'blue',
      );
    });
  });

  group('functions of the old syntax', () {
    test('an interval function of the zoom steps', () {
      // MapLibre: "interval" holds the output of a stop up to the next one.
      final style = MapStyleJson.parse(
        document([
          {
            'id': 'lines',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'things',
            'paint': {
              'line-width': {
                'type': 'interval',
                'stops': [
                  [10, 1],
                  [14, 4],
                ],
              },
            },
          },
        ]),
      );
      final line = style.layers.single as LineStyle;
      expect(line.width.at(12), 1);
    });

    test('an interval function of the zoom steps colors too', () {
      final style = MapStyleJson.parse(
        document([
          {
            'id': 'lines',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'things',
            'paint': {
              'line-color': {
                'type': 'interval',
                'stops': [
                  [10, '#000000'],
                  [14, '#ffffff'],
                ],
              },
            },
          },
        ]),
      );
      final line = style.layers.single as LineStyle;
      expect(line.color.at(12), const ui.Color(0xFF000000));
      expect(line.color.at(14), const ui.Color(0xFFFFFFFF));
      expect(line.color.at(9), const ui.Color(0xFF000000));
    });
  });

  group('small differences', () {
    test('interpolate with one stop does not need its input', () {
      // MapLibre returns the only output without working out the input.
      expect(
        eval([
          'interpolate',
          ['linear'],
          ['get', 'x'],
          0,
          5,
        ]),
        5,
      );
    });

    test('interpolate with one stop does not depend on its input', () {
      final expression = Expression.fromJson([
        'interpolate',
        ['linear'],
        ['get', 'x'],
        0,
        5,
      ]);
      expect(expression.dependsOnFeature, isFalse);
    });

    test('typeof of an empty list', () {
      expect(
        eval([
          'typeof',
          ['literal', []],
        ]),
        'array<value, 0>',
      );
    });
  });
}
