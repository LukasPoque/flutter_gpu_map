import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

/// A style document with one vector source and the given [layers].
Map<String, Object?> document(List<Map<String, Object?>> layers) => {
  'version': 8,
  'name': 'Test',
  'sources': <String, Object?>{
    'omt': <String, Object?>{
      'type': 'vector',
      'url': 'https://tiles.example.com/planet',
    },
  },
  'layers': layers,
};

Map<String, Object?> layer(
  String id,
  String type, {
  Object? filter,
  Map<String, Object?> paint = const {},
  Map<String, Object?> layout = const {},
  num? minzoom,
  num? maxzoom,
}) => {
  'id': id,
  'type': type,
  'source': 'omt',
  'source-layer': 'transportation',
  'filter': ?filter,
  'paint': paint,
  'layout': layout,
  'minzoom': ?minzoom,
  'maxzoom': ?maxzoom,
};

void main() {
  final tile = MvtTile.decode(fixture('openmaptiles_14_8802_5373.pbf'));
  final roads = tile.layers['transportation']!.features;

  /// The features of the test tile that [filter] lets through.
  int count(Filter? filter) =>
      roads.where((f) => filter == null || filter.matches(f)).length;

  group('CSS colors', () {
    test('hex, rgb, hsl and names', () {
      expect(parseCssColor('#f80'), const Color(0xFFFF8800));
      expect(parseCssColor('#FF880080'), const Color(0x80FF8800));
      expect(parseCssColor('rgb(255, 136, 0)'), const Color(0xFFFF8800));
      expect(parseCssColor('rgba(255,136,0,0.5)'), const Color(0x80FF8800));
      expect(parseCssColor('rgb(100%, 0%, 0%)'), const Color(0xFFFF0000));
      expect(parseCssColor('hsl(0, 100%, 50%)'), const Color(0xFFFF0000));
      expect(parseCssColor('hsl(120,100%,25%)'), const Color(0xFF008000));
      expect(
        parseCssColor('hsla(240, 100%, 50%, 0.25)')!.a,
        closeTo(0.25, 0.01),
      );
      expect(parseCssColor('hsl(47, 26%, 88%)'), const Color(0xFFE8E5D8));
      expect(parseCssColor('SteelBlue'), const Color(0xFF4682B4));
      expect(parseCssColor('transparent'), const Color(0x00000000));
      expect(parseCssColor('not a color'), isNull);
      expect(parseCssColor('#12'), isNull);
    });
  });

  group('document', () {
    test('source, name and background are read', () {
      final style = MapStyleJson.parse(
        document([
          {
            'id': 'bg',
            'type': 'background',
            'paint': {'background-color': 'rgb(239,239,239)'},
          },
        ]),
        headers: {'x-key': 'k'},
      );
      expect(style.name, 'Test');
      expect(style.background, const Color(0xFFEFEFEF));
      expect(style.source.tileJsonUrl, 'https://tiles.example.com/planet');
      expect(style.source.headers, {'x-key': 'k'});
      expect(style.layers, isEmpty);
    });

    test('relative source URLs follow the document', () {
      final json = document([]);
      (json['sources'] as Map)['omt'] = {
        'type': 'vector',
        'tiles': ['tiles/{z}/{x}/{y}.pbf'],
        'maxzoom': 12,
        'attribution': '© Example',
      };
      (json['layers'] as List).add(layer('roads', 'line'));
      final style = MapStyleJson.parse(
        json,
        baseUri: Uri.parse('https://example.com/styles/basic/style.json'),
      );
      expect(
        style.source.urlTemplate,
        'https://example.com/styles/basic/tiles/{z}/{x}/{y}.pbf',
      );
      expect(style.source.maxZoom, 12);
      expect(style.source.attribution, '© Example');
    });

    test('the busiest vector source is drawn, others are reported', () {
      final json = document([
        layer('a', 'line'),
        layer('b', 'line'),
        {...layer('c', 'line'), 'source': 'other'},
        {'id': 'r', 'type': 'raster', 'source': 'photos'},
        {
          ...layer('hidden', 'line'),
          'layout': {'visibility': 'none'},
        },
      ]);
      (json['sources'] as Map)['other'] = {
        'type': 'vector',
        'url': 'https://other.example.com',
      };
      final warnings = <String>[];
      final style = MapStyleJson.parse(json, onWarning: warnings.add);
      expect(style.layers.map((l) => l.id), ['a', 'b']);
      expect(warnings.join('\n'), contains('2 vector sources'));
      expect(warnings.join('\n'), contains('"raster"'));

      final other = MapStyleJson.parse(json, sourceId: 'other');
      expect(other.layers.map((l) => l.id), ['c']);
    });

    test('a document without a vector source is refused', () {
      expect(
        () => MapStyleJson.parse({'version': 8, 'sources': {}, 'layers': []}),
        throwsFormatException,
      );
    });
  });

  group('paint values', () {
    test('constants, zoom functions and interpolate expressions', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            minzoom: 5,
            maxzoom: 20,
            paint: {
              'line-color': '#fea',
              'line-width': {
                'base': 1.2,
                'stops': [
                  [6, 0.5],
                  [20, 30],
                ],
              },
              'line-opacity': [
                'interpolate',
                ['linear'],
                ['zoom'],
                10,
                0,
                12,
                1,
              ],
              'line-gap-width': [
                'interpolate',
                ['exponential', 2],
                ['zoom'],
                10,
                1,
                12,
                4,
              ],
              'line-dasharray': [3, 1.5],
            },
            layout: {'line-cap': 'round', 'line-join': 'bevel'},
          ),
        ]),
      );
      final line = style.layers.single as LineStyle;
      expect(line.minZoom, 5);
      expect(line.maxZoom, 20);
      expect(line.color.at(10), const Color(0xFFFFEEAA));
      expect(line.width.at(6), 0.5);
      expect(line.width.at(20), 30);
      expect(line.width.base, 1.2);
      expect(line.width.at(13), lessThan(15.25), reason: 'exponential curve');
      expect(line.opacity.at(11), closeTo(0.5, 1e-9));
      // Exponential base 2 between 1 and 4: a third of the way at half time.
      expect(line.gapWidth!.at(11), closeTo(2, 1e-9));
      expect(line.cap, LineCap.round);
      expect(line.join, LineJoin.bevel);
      expect(line.dash, [3, 1.5]);
    });

    test('step expressions jump', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'fill',
            'fill',
            paint: {
              'fill-color': [
                'step',
                ['zoom'],
                '#ff0000',
                10,
                '#0000ff',
              ],
              'fill-opacity': ['*', 0.5, 0.5],
            },
          ),
        ]),
      );
      final fill = style.layers.single as FillStyle;
      expect(fill.color.at(9.9), const Color(0xFFFF0000));
      expect(fill.color.at(10), const Color(0xFF0000FF));
      expect(fill.color.at(15), const Color(0xFF0000FF));
      expect(fill.opacity.at(3), 0.25);
    });

    test('a zoom function scaled by a constant', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            paint: {
              'line-width': [
                '*',
                2,
                [
                  'interpolate',
                  ['linear'],
                  ['zoom'],
                  10,
                  1,
                  14,
                  5,
                ],
              ],
            },
          ),
        ]),
      );
      final line = style.layers.single as LineStyle;
      expect(line.width.at(10), 2);
      expect(line.width.at(12), closeTo(6, 1e-9));
      expect(line.width.at(14), 10);
    });
  });

  group('filters', () {
    Filter? only(Object? filter) => (MapStyleJson.parse(
      document([layer('l', 'line', filter: filter)]),
    ).layers.single).filter;

    final motorways = roads.where((f) => f['class'] == 'motorway').length;
    final lines = roads.where((f) => f.type == GeometryType.lineString).length;

    test('the test tile has what the tests look for', () {
      expect(roads.length, greaterThan(50));
      expect(lines, greaterThan(0));
      expect(roads.map((f) => f['class']).toSet().length, greaterThan(3));
    });

    test('legacy syntax', () {
      expect(count(only(['==', 'class', 'motorway'])), motorways);
      expect(
        count(only(['!=', 'class', 'motorway'])),
        roads.length - motorways,
      );
      expect(count(only(['==', r'$type', 'LineString'])), lines);
      expect(
        count(only(['in', 'class', 'primary', 'secondary'])),
        roads
            .where((f) => f['class'] == 'primary' || f['class'] == 'secondary')
            .length,
      );
      expect(
        count(only(['!in', 'class', 'primary', 'secondary'])),
        roads
            .where((f) => f['class'] != 'primary' && f['class'] != 'secondary')
            .length,
      );
      expect(
        count(only(['has', 'brunnel'])),
        roads.where((f) => f['brunnel'] != null).length,
      );
      expect(
        count(only(['!has', 'brunnel'])),
        roads.where((f) => f['brunnel'] == null).length,
      );
      expect(
        count(
          only([
            'all',
            ['==', r'$type', 'LineString'],
            [
              'none',
              ['==', 'class', 'motorway'],
              ['has', 'brunnel'],
            ],
          ]),
        ),
        roads
            .where(
              (f) =>
                  f.type == GeometryType.lineString &&
                  f['class'] != 'motorway' &&
                  f['brunnel'] == null,
            )
            .length,
      );
    });

    test('expression syntax', () {
      expect(
        count(
          only([
            '==',
            ['get', 'class'],
            'motorway',
          ]),
        ),
        motorways,
      );
      expect(
        count(
          only([
            '==',
            ['geometry-type'],
            'LineString',
          ]),
        ),
        lines,
      );
      expect(
        count(
          only([
            'in',
            ['get', 'class'],
            [
              'literal',
              ['primary', 'secondary'],
            ],
          ]),
        ),
        roads
            .where((f) => f['class'] == 'primary' || f['class'] == 'secondary')
            .length,
      );
      expect(
        count(
          only([
            'match',
            ['get', 'class'],
            ['primary', 'secondary'],
            true,
            false,
          ]),
        ),
        roads
            .where((f) => f['class'] == 'primary' || f['class'] == 'secondary')
            .length,
      );
      expect(
        count(
          only([
            'match',
            ['get', 'class'],
            'motorway',
            false,
            true,
          ]),
        ),
        roads.length - motorways,
      );
      expect(
        count(
          only([
            '!',
            ['has', 'brunnel'],
          ]),
        ),
        roads.where((f) => f['brunnel'] == null).length,
      );
      // The constant may come first.
      expect(
        count(
          only([
            '<',
            1,
            ['get', 'layer'],
          ]),
        ),
        roads
            .where((f) => f['layer'] is num && (f['layer']! as num) > 1)
            .length,
      );
      expect(count(only(true)), roads.length);
      // A type check passes the features that have the property.
      expect(
        count(
          only([
            'all',
            [
              '==',
              [
                'typeof',
                ['get', 'layer'],
              ],
              'number',
            ],
            [
              '>=',
              ['get', 'layer'],
              1,
            ],
          ]),
        ),
        roads
            .where((f) => f['layer'] is num && (f['layer']! as num) >= 1)
            .length,
      );
    });

    test('a filter that cannot be read drops the layer, loudly', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document([
          layer(
            'odd',
            'line',
            filter: [
              '<',
              [
                'distance',
                [
                  'literal',
                  {
                    'type': 'Point',
                    'coordinates': [0, 0],
                  },
                ],
              ],
              100,
            ],
          ),
          layer('fine', 'line'),
        ]),
        onWarning: warnings.add,
      );
      expect(style.layers.map((l) => l.id), ['fine']);
      expect(warnings.single, contains('"odd"'));
      expect(warnings.single, contains('"distance"'));
    });

    test('a filter that computes is read as an expression', () {
      final warnings = <String>[];
      Filter? read(Object filter) => MapStyleJson.parse(
        document([layer('l', 'line', filter: filter)]),
        onWarning: warnings.add,
      ).layers.single.filter;
      // Two computed values compared.
      expect(
        count(
          read([
            '==',
            ['get', 'class'],
            ['get', 'subclass'],
          ]),
        ),
        roads.where((f) => f['class'] == f['subclass']).length,
      );
      // Arithmetic on a property.
      expect(
        count(
          read([
            '>',
            [
              '*',
              ['get', 'layer'],
              2,
            ],
            1,
          ]),
        ),
        roads
            .where((f) => f['layer'] is num && (f['layer']! as num) * 2 > 1)
            .length,
      );
      // Texts that start with a letter.
      final startsWithA = read([
        '==',
        [
          'slice',
          [
            'to-string',
            ['get', 'class'],
          ],
          0,
          1,
        ],
        'p',
      ]);
      expect(
        count(startsWithA),
        roads.where((f) => '${f['class']}'.startsWith('p')).length,
      );
      expect(warnings, isEmpty);
    });
  });

  group('values that depend on the feature', () {
    test('a match on a color and a width is worked out per feature', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            filter: ['==', r'$type', 'LineString'],
            paint: {
              'line-color': [
                'match',
                ['get', 'class'],
                'motorway',
                '#ff0000',
                ['primary', 'secondary'],
                '#00ff00',
                '#0000ff',
              ],
              'line-width': [
                'interpolate',
                ['linear'],
                ['zoom'],
                10,
                [
                  'match',
                  ['get', 'class'],
                  'motorway',
                  4,
                  1,
                ],
                16,
                [
                  'match',
                  ['get', 'class'],
                  'motorway',
                  20,
                  6,
                ],
              ],
            },
          ),
        ]),
      );
      // One layer, as in MapLibre: drawn in the order of the features,
      // with the color and width of each.
      final line = style.layers.single as LineStyle;
      expect(line.id, 'roads');
      expect(line.color.dependsOnFeature, isTrue);
      expect(line.width.dependsOnFeature, isTrue);
      for (final feature in roads) {
        expect(
          line.filter!.matches(feature),
          feature.type == GeometryType.lineString,
        );
        final (color, at10, at16) = switch (feature['class']) {
          'motorway' => (const Color(0xFFFF0000), 4, 20),
          'primary' || 'secondary' => (const Color(0xFF00FF00), 1, 6),
          _ => (const Color(0xFF0000FF), 1, 6),
        };
        expect(line.color.valueFor(feature, 12), color);
        expect(line.width.valueFor(feature, 10), at10);
        expect(line.width.valueFor(feature, 16), at16);
      }
    });

    test('a case is worked out per feature', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            paint: {
              'line-opacity': [
                'case',
                ['has', 'brunnel'],
                0.3,
                1,
              ],
            },
          ),
        ]),
      );
      final line = style.layers.single as LineStyle;
      for (final feature in roads) {
        expect(
          line.opacity.valueFor(feature, 12),
          feature['brunnel'] != null ? 0.3 : 1,
        );
      }
    });

    test('a legacy property function is read as an expression', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            paint: {
              'line-color': {
                'property': 'class',
                'type': 'categorical',
                'stops': [
                  ['motorway', 'red'],
                  ['primary', 'lime'],
                ],
                'default': 'blue',
              },
            },
          ),
        ]),
      );
      final line = style.layers.single as LineStyle;
      for (final feature in roads) {
        expect(line.color.valueFor(feature, 12), switch (feature['class']) {
          'motorway' => const Color(0xFFFF0000),
          'primary' => const Color(0xFF00FF00),
          _ => const Color(0xFF0000FF),
        });
      }
    });

    test('a dash that depends on the feature still splits the layer', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            paint: {
              'line-dasharray': [
                'match',
                ['get', 'class'],
                'path',
                [
                  'literal',
                  [2, 1],
                ],
                [
                  'literal',
                  [1, 0],
                ],
              ],
              'line-width': [
                '*',
                ['get', 'layer'],
                2,
              ],
            },
          ),
        ]),
      );
      final variants = style.layers.cast<LineStyle>().toList();
      expect(variants, hasLength(2));
      expect(variants.map((l) => l.dash?.first).toSet(), {2, 1});
      // Every line is drawn by one of them, with its own width.
      for (final feature in roads) {
        expect(variants.where((l) => l.filter!.matches(feature)), hasLength(1));
      }
      expect(variants.every((l) => l.width.dependsOnFeature), isTrue);
    });

    test('a layer that does not depend on the feature is not split', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            filter: ['==', 'class', 'motorway'],
            paint: {'line-color': 'red'},
          ),
        ]),
      );
      expect(style.layers, hasLength(1));
      expect(
        count(style.layers.single.filter),
        roads.where((f) => f['class'] == 'motorway').length,
      );
    });
  });

  group('values computed from feature properties', () {
    test('widths, colors and texts read without warnings', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document([
          layer(
            'lanes',
            'line',
            paint: {
              'line-width': [
                '*',
                ['get', 'lanes'],
                2,
              ],
            },
          ),
          {
            ...layer(
              'buildings',
              'fill-extrusion',
              paint: {
                'fill-extrusion-color': [
                  'interpolate',
                  ['linear'],
                  ['get', 'height'],
                  0,
                  '#ccc',
                  100,
                  '#c33',
                ],
                'fill-extrusion-height': [
                  '*',
                  ['get', 'levels'],
                  3,
                ],
              },
            ),
            'source-layer': 'building',
          },
          layer(
            'names',
            'symbol',
            layout: {
              'text-field': [
                'concat',
                ['get', 'name'],
                ' ',
                ['get', 'ref'],
              ],
              'text-size': [
                'interpolate',
                ['linear'],
                ['zoom'],
                10,
                [
                  'match',
                  ['get', 'class'],
                  'motorway',
                  12,
                  10,
                ],
                16,
                [
                  'match',
                  ['get', 'class'],
                  'motorway',
                  18,
                  14,
                ],
              ],
              'symbol-sort-key': [
                '-',
                ['get', 'rank'],
              ],
              'icon-image': [
                'step',
                ['zoom'],
                'dot',
                14,
                [
                  'concat',
                  ['get', 'class'],
                  '_11',
                ],
              ],
              'icon-rotate': ['get', 'bearing'],
            },
            paint: {
              'text-halo-color': [
                'case',
                ['has', 'ref'],
                '#ffffff',
                'rgba(0, 0, 0, 0)',
              ],
              'icon-opacity': 0.5,
            },
          ),
        ]),
        onWarning: warnings.add,
      );
      expect(warnings, isEmpty);
      final [
        line as LineStyle,
        building as ExtrusionStyle,
        names as SymbolStyle,
      ] = style.layers;
      expect(line.width.expression!.evaluate(properties: {'lanes': 3}), 6);
      // A road without lanes has the default width of a line.
      expect(line.width.fallback, 1);

      final middle =
          building.color.expression!.evaluate(properties: {'height': 50})
              as Color;
      expect(middle.r, closeTo((0.8 + 0.8) / 2, 0.01));
      expect(middle.g, closeTo((0.8 + 0.2) / 2, 0.01));
      expect(building.heightProperty, isNull);
      expect(
        building.height!.expression!.evaluate(properties: {'levels': 4}),
        12,
      );

      expect(
        names.text!.evaluate(properties: {'name': 'Ring', 'ref': 'B 1'}),
        'Ring B 1',
      );
      expect(names.size.dependsOnFeature, isTrue);
      expect(
        names.size.expression!.evaluate(
          properties: {'class': 'motorway'},
          zoom: 13,
        ),
        15,
      );
      expect(names.sortProperty, isNull);
      expect(names.sortKey!.expression!.evaluate(properties: {'rank': 4}), -4);
      expect(names.iconImage, isNull);
      expect(names.icon!.evaluate(zoom: 12), 'dot');
      expect(
        names.icon!.evaluate(zoom: 15, properties: {'class': 'bus'}),
        'bus_11',
      );
      expect(names.iconRotate.dependsOnFeature, isTrue);
      expect(names.iconOpacity.at(12), 0.5);
      expect(names.haloColor.dependsOnFeature, isTrue);
    });

    test('a value that cannot be read uses its default, loudly', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            paint: {
              'line-width': [
                'frobnicate',
                ['get', 'lanes'],
              ],
              'line-color': '#123456',
            },
          ),
        ]),
        onWarning: warnings.add,
      );
      final line = style.layers.single as LineStyle;
      expect(line.width, const ZoomDouble(1));
      expect(line.color.at(12), const Color(0xFF123456));
      expect(warnings.single, contains('"roads"'));
      expect(warnings.single, contains('"line-width"'));
      expect(warnings.single, contains('"frobnicate"'));
    });

    test('a computed text prefers the language asked for', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'places',
            'symbol',
            layout: {
              'text-field': [
                'concat',
                ['get', 'name'],
                ' (',
                ['get', 'ref'],
                ')',
              ],
            },
          ),
        ]),
        language: 'de',
      );
      final text = (style.layers.single as SymbolStyle).text!;
      expect(
        text.evaluate(properties: {'name': 'Munich', 'ref': '1'}),
        'Munich (1)',
      );
      expect(
        text.evaluate(
          properties: {'name': 'Munich', 'name:de': 'München', 'ref': '1'},
        ),
        'München',
      );
    });

    test('functions of the old syntax', () {
      Object? value(Object function, Map<String, Object?> properties) {
        final style = MapStyleJson.parse(
          document([
            layer('l', 'line', paint: {'line-width': function}),
          ]),
        );
        return (style.layers.single as LineStyle).width.expression!.evaluate(
          properties: properties,
          zoom: 12,
        );
      }

      final interval = {
        'property': 'n',
        'type': 'interval',
        'stops': [
          [0, 1],
          [10, 2],
        ],
      };
      expect(value(interval, {'n': 5}), 1);
      expect(value(interval, {'n': 10}), 2);
      final exponential = {
        'property': 'n',
        'stops': [
          [0, 0],
          [10, 100],
        ],
      };
      expect(value(exponential, {'n': 5}), 50);
      final withDefault = {...exponential, 'default': 7};
      expect(value(withDefault, {'n': 'many'}), 7);
      final identity = {'property': 'n', 'type': 'identity'};
      expect(value(identity, {'n': 4}), 4);
      final zoomAndProperty = {
        'property': 'n',
        'stops': [
          [
            {'zoom': 10, 'value': 0},
            0,
          ],
          [
            {'zoom': 10, 'value': 10},
            10,
          ],
          [
            {'zoom': 14, 'value': 0},
            0,
          ],
          [
            {'zoom': 14, 'value': 10},
            30,
          ],
        ],
      };
      // Half way between zoom 10 and 14, at n = 10: half way from 10 to 30.
      expect(value(zoomAndProperty, {'n': 10}), 20);
    });

    test('a value of the zoom alone may be any expression', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document([
          layer(
            'roads',
            'line',
            paint: {
              'line-width': [
                '+',
                1,
                [
                  'interpolate',
                  ['linear'],
                  ['zoom'],
                  10,
                  0,
                  20,
                  10,
                ],
              ],
            },
          ),
        ]),
        onWarning: warnings.add,
      );
      final line = style.layers.single as LineStyle;
      expect(line.width.dependsOnFeature, isFalse);
      expect(line.width.at(15), 6);
      expect(warnings, isEmpty);
    });
  });

  group('extrusions and labels', () {
    test('icons turn with the map and lie on it as the style says', () {
      SymbolStyle read(Map<String, Object?> layout) =>
          MapStyleJson.parse(
                document([
                  layer(
                    'arrows',
                    'symbol',
                    layout: {'icon-image': 'arrow', ...layout},
                  ),
                ]),
              ).layers.single
              as SymbolStyle;
      final plain = read({});
      expect(plain.iconRotationAlignment, SymbolAlignment.auto);
      expect(plain.iconPitchAlignment, SymbolAlignment.auto);
      final onMap = read({
        'icon-rotation-alignment': 'map',
        'icon-rotate': ['get', 'heading'],
      });
      expect(onMap.iconRotationAlignment, SymbolAlignment.map);
      expect(onMap.iconPitchAlignment, SymbolAlignment.auto);
      expect(
        onMap.iconRotate.expression!.evaluate(properties: {'heading': 30}),
        30,
      );
      final upright = read({
        'icon-rotation-alignment': 'map',
        'icon-pitch-alignment': 'viewport',
      });
      expect(upright.iconPitchAlignment, SymbolAlignment.viewport);
      final lying = read({
        'icon-rotation-alignment': 'viewport',
        'icon-pitch-alignment': 'map',
      });
      expect(lying.iconRotationAlignment, SymbolAlignment.viewport);
      expect(lying.iconPitchAlignment, SymbolAlignment.map);
      // Alignments that change with the zoom are read as one.
      expect(
        read({
          'icon-pitch-alignment': [
            'step',
            ['zoom'],
            'viewport',
            14,
            'map',
          ],
        }).iconPitchAlignment,
        SymbolAlignment.map,
      );
      expect(onMap, isNot(plain));
    });

    test('building heights come from feature properties', () {
      final style = MapStyleJson.parse(
        document([
          {
            ...layer(
              'buildings',
              'fill-extrusion',
              minzoom: 14,
              paint: {
                'fill-extrusion-color': 'hsl(35, 8%, 85%)',
                'fill-extrusion-opacity': 0.8,
                'fill-extrusion-height': [
                  'interpolate',
                  ['linear'],
                  ['zoom'],
                  15,
                  0,
                  16,
                  ['get', 'render_height'],
                ],
                'fill-extrusion-base': {
                  'property': 'render_min_height',
                  'type': 'identity',
                },
              },
            ),
            'source-layer': 'building',
          },
        ]),
      );
      final extrusion = style.layers.single as ExtrusionStyle;
      expect(extrusion.sourceLayer, 'building');
      expect(extrusion.heightProperty, 'render_height');
      expect(extrusion.baseProperty, 'render_min_height');
      expect(extrusion.opacity.at(15), 0.8);
      expect(extrusion.minZoom, 14);
      expect(extrusion.colorProperty, isNull);
    });

    test('text fields, fonts and placement', () {
      Map<String, Object?> label(
        String id,
        Object field, [
        Map<String, Object?> more = const {},
      ]) => layer(
        id,
        'symbol',
        layout: {'text-field': field, ...more},
        paint: {
          'text-color': '#333',
          'text-halo-color': 'rgba(255,255,255,0.8)',
          'text-halo-width': 1.5,
        },
      );
      final style = MapStyleJson.parse(
        document([
          label('tokens', '{name:latin}\n{name:nonlatin}', {
            'text-font': ['Noto Sans Bold Italic'],
            'text-size': {
              'stops': [
                [10, 11],
                [14, 15],
              ],
            },
            'symbol-placement': 'line',
            'text-transform': 'uppercase',
            'text-letter-spacing': 0.1,
            'text-max-width': 8,
            'symbol-sort-key': ['get', 'rank'],
          }),
          label('coalesce', [
            'coalesce',
            ['get', 'name:en'],
            ['get', 'name'],
          ]),
          label('concat', [
            'concat',
            ['get', 'ref'],
            ' ',
            ['get', 'name'],
          ]),
          layer('icon', 'symbol', layout: {'icon-image': 'bus'}),
        ]),
      );
      final symbols = style.layers.cast<SymbolStyle>();
      expect(symbols.map((s) => s.id), [
        'tokens',
        'coalesce',
        'concat',
        'icon',
      ]);
      expect(symbols[3].iconImage, 'bus');
      expect(symbols[3].textProperties, isEmpty);
      expect(symbols[3].text, isNull);
      final tokens = symbols[0];
      // Both lines, as MapLibre shows them.
      expect(tokens.textProperties, isEmpty);
      expect(
        tokens.text!.evaluate(
          properties: {'name:latin': 'Moskva', 'name:nonlatin': 'Москва'},
        ),
        'Moskva\nМосква',
      );
      expect(tokens.fontWeight, 700);
      expect(tokens.italic, isTrue);
      expect(tokens.size.at(12), closeTo(13, 1e-9));
      expect(tokens.placement, SymbolPlacement.line);
      expect(tokens.uppercase, isTrue);
      expect(tokens.letterSpacing, 0.1);
      expect(tokens.maxWidthEms, 8);
      expect(tokens.sortProperty, 'rank');
      expect(tokens.color.at(12), const Color(0xFF333333));
      expect(tokens.haloWidth.at(12), 1.5);
      expect(tokens.haloColor.at(12).a, closeTo(0.8, 0.01));
      expect(symbols[1].textProperties, ['name:en', 'name']);
      expect(symbols[1].fontWeight, 400);
      expect(symbols[1].placement, SymbolPlacement.point);
      expect(symbols[2].textProperties, isEmpty);
      expect(
        symbols[2].text!.evaluate(properties: {'ref': 'B 2', 'name': 'Main'}),
        'B 2 Main',
      );
    });

    test('a language is preferred for names', () {
      final style = MapStyleJson.parse(
        document([
          layer('l', 'symbol', layout: {'text-field': '{name}'}),
        ]),
        language: 'de',
      );
      expect((style.layers.single as SymbolStyle).textProperties, [
        'name:de',
        'name',
      ]);
    });

    test('overlap and placement: a label is its icon and its text', () {
      SymbolStyle symbol(Map<String, Object?> layout) =>
          MapStyleJson.parse(
                document([layer('l', 'symbol', layout: layout)]),
              ).layers.single
              as SymbolStyle;
      const text = {'text-field': '{name}'};
      const icon = {'icon-image': 'dot'};
      const both = {...text, ...icon};

      final plain = symbol(both);
      expect(plain.allowOverlap, isFalse);
      expect(plain.ignorePlacement, isFalse);

      // Text alone, an icon alone.
      expect(
        symbol({...text, 'text-allow-overlap': true}).allowOverlap,
        isTrue,
      );
      expect(
        symbol({...icon, 'icon-allow-overlap': true}).allowOverlap,
        isTrue,
      );
      expect(
        symbol({...text, 'text-ignore-placement': true}).ignorePlacement,
        isTrue,
      );
      expect(
        symbol({...icon, 'icon-ignore-placement': true}).ignorePlacement,
        isTrue,
      );
      // The part a layer does not have does not count.
      expect(
        symbol({...text, 'icon-allow-overlap': true}).allowOverlap,
        isFalse,
      );

      // Both parts: the label shows over others only when both may, as the
      // place names of OpenFreeMap's styles, whose dots may and names may
      // not, show only where there is room.
      expect(
        symbol({...both, 'icon-allow-overlap': true}).allowOverlap,
        isFalse,
      );
      expect(
        symbol({
          ...both,
          'icon-allow-overlap': true,
          'text-allow-overlap': true,
        }).allowOverlap,
        isTrue,
      );
      // It keeps others away unless both parts ignore placement.
      expect(
        symbol({...both, 'text-ignore-placement': true}).ignorePlacement,
        isFalse,
      );
      expect(
        symbol({
          ...both,
          'text-ignore-placement': true,
          'icon-ignore-placement': true,
        }).ignorePlacement,
        isTrue,
      );

      // The newer "*-overlap" comes first; "cooperative" is read as "never".
      expect(
        symbol({
          ...text,
          'text-overlap': 'always',
          'text-allow-overlap': false,
        }).allowOverlap,
        isTrue,
      );
      expect(
        symbol({
          ...text,
          'text-overlap': 'cooperative',
          'text-allow-overlap': true,
        }).allowOverlap,
        isFalse,
      );
      // A value for the zooms: the one for the closest zooms.
      expect(
        symbol({
          ...text,
          'text-allow-overlap': [
            'step',
            ['zoom'],
            false,
            14,
            true,
          ],
        }).allowOverlap,
        isTrue,
      );

      // A text or an icon worked out for each feature is a part too.
      const computedText = {
        'text-field': [
          'concat',
          ['get', 'name'],
          ' ',
          ['get', 'ref'],
        ],
      };
      const computedIcon = {
        'icon-image': [
          'match',
          ['get', 'class'],
          'rail',
          'railway',
          'bus',
        ],
      };
      final iconOnly = symbol(computedIcon);
      expect(iconOnly.icon, isNotNull);
      expect(iconOnly.allowOverlap, isFalse);
      expect(iconOnly.ignorePlacement, isFalse);
      expect(
        symbol({...computedIcon, 'icon-allow-overlap': true}).allowOverlap,
        isTrue,
      );
      expect(
        symbol({
          ...computedIcon,
          'icon-ignore-placement': true,
        }).ignorePlacement,
        isTrue,
      );
      final textOnly = symbol(computedText);
      expect(textOnly.text, isNotNull);
      expect(textOnly.allowOverlap, isFalse);
      expect(
        symbol({...computedText, 'text-allow-overlap': true}).allowOverlap,
        isTrue,
      );
      // Both parts computed: both must allow it.
      expect(
        symbol({
          ...computedText,
          ...computedIcon,
          'icon-allow-overlap': true,
        }).allowOverlap,
        isFalse,
      );
    });
  });

  group('sprites', () {
    test('the sprite sheet address follows the document', () {
      final json = document([layer('roads', 'line')])
        ..['sprite'] = 'sprites/ofm';
      final style = MapStyleJson.parse(
        json,
        baseUri: Uri.parse('https://example.com/styles/liberty/style.json'),
      );
      expect(style.sprite, 'https://example.com/styles/liberty/sprites/ofm');

      final several = document([layer('roads', 'line')])
        ..['sprite'] = [
          {'id': 'default', 'url': 'https://example.com/a'},
          {'id': 'extra', 'url': 'https://example.com/b'},
        ];
      expect(MapStyleJson.parse(several).sprite, 'https://example.com/a');
      expect(MapStyleJson.parse(document([])).sprite, isNull);
    });

    test('fill patterns', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'wetland',
            'fill',
            paint: {'fill-pattern': 'wetland_bg_11', 'fill-opacity': 0.8},
          ),
        ]),
      );
      final fill = style.layers.single as FillStyle;
      expect(fill.pattern, 'wetland_bg_11');
      expect(fill.opacity.at(12), 0.8);
    });

    test('icons: names from the feature, shields, arrows', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'poi',
            'symbol',
            layout: {
              'text-field': '{name}',
              'icon-image': [
                'concat',
                ['get', 'class'],
                '_11',
              ],
              'icon-size': 1.5,
            },
          ),
          layer(
            'shield',
            'symbol',
            layout: {
              'text-field': '{ref}',
              'icon-image': 'road_{ref_length}',
              'icon-text-fit': 'both',
              'symbol-placement': 'line',
              'text-rotation-alignment': 'viewport',
              'icon-rotation-alignment': 'viewport',
            },
          ),
          layer(
            'oneway',
            'symbol',
            layout: {'icon-image': 'arrow', 'symbol-placement': 'line'},
          ),
          layer(
            'by class',
            'symbol',
            layout: {
              'text-field': '{name}',
              'icon-image': [
                'match',
                ['get', 'class'],
                'rail',
                'railway',
                'bus',
              ],
            },
          ),
        ]),
      );
      final symbols = style.layers.cast<SymbolStyle>();
      final poi = symbols.singleWhere((s) => s.id == 'poi');
      expect(poi.iconImage, '{class}_11');
      expect(poi.iconSize.at(14), 1.5);
      expect(poi.iconTextFit, isFalse);
      expect(poi.upright, isFalse);

      final shield = symbols.singleWhere((s) => s.id == 'shield');
      expect(shield.iconImage, 'road_{ref_length}');
      expect(shield.iconTextFit, isTrue);
      expect(shield.placement, SymbolPlacement.line);
      expect(shield.upright, isTrue);

      // Without an anchor the text lies on the icon; POI styles hang it
      // below with a "top" anchor.
      expect(poi.textOverIcon, isTrue);

      final oneway = symbols.singleWhere((s) => s.id == 'oneway');
      expect(oneway.textProperties, isEmpty);
      expect(oneway.iconImage, 'arrow');
      expect(oneway.upright, isFalse, reason: 'arrows follow the road');

      // A match on the icon is worked out per feature.
      final byClass = symbols.singleWhere((s) => s.id == 'by class');
      expect(byClass.iconImage, isNull);
      expect(byClass.icon!.evaluate(properties: {'class': 'rail'}), 'railway');
      expect(byClass.icon!.evaluate(properties: {'class': 'tram'}), 'bus');
    });

    test('choices that change with the zoom use the closest zooms', () {
      final style = MapStyleJson.parse(
        document([
          layer(
            'shield',
            'symbol',
            layout: {
              'text-field': '{ref}',
              'icon-image': 'road_{ref_length}',
              'symbol-placement': [
                'step',
                ['zoom'],
                'point',
                11,
                'line',
              ],
              'text-rotation-alignment': 'viewport',
            },
          ),
          layer(
            'poi',
            'symbol',
            layout: {
              'text-field': '{name}',
              'icon-image': 'dot',
              'text-anchor': 'top',
              'text-transform': {
                'stops': [
                  [0, 'none'],
                  [12, 'uppercase'],
                ],
              },
            },
          ),
        ]),
      );
      final shield = style.layers[0] as SymbolStyle;
      expect(shield.placement, SymbolPlacement.line);
      expect(shield.upright, isTrue);
      expect(shield.textOverIcon, isTrue);
      final poi = style.layers[1] as SymbolStyle;
      expect(poi.textOverIcon, isFalse);
      expect(poi.uppercase, isTrue);
      expect(poi.placement, SymbolPlacement.point);
    });

    test('a symbol layer with neither text nor icon is dropped', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document([layer('empty', 'symbol')]),
        onWarning: warnings.add,
      );
      expect(style.layers, isEmpty);
      expect(warnings.single, contains('"empty"'));
    });
  });

  group('loading', () {
    test('a style is downloaded and converted', () async {
      final client = MockClient((request) async {
        expect('${request.url}', 'https://example.com/style.json');
        expect(request.headers['x-key'], 'k');
        return http.Response(
          jsonEncode(document([layer('roads', 'line')])),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final style = await MapStyleJson.load(
        'https://example.com/style.json',
        httpClient: client,
        headers: {'x-key': 'k'},
      );
      expect(style.layers.single.id, 'roads');
    });

    test('errors are reported', () async {
      await expectLater(
        MapStyleJson.load(
          'https://example.com/missing.json',
          httpClient: MockClient((_) async => http.Response('', 404)),
        ),
        throwsA(isA<http.ClientException>()),
      );
      await expectLater(
        MapStyleJson.load(
          'https://example.com/other.json',
          httpClient: MockClient((_) async => http.Response('{"a": 1}', 200)),
        ),
        throwsFormatException,
      );
    });
  });

  test('an imported style builds meshes like a hand-written one', () {
    final style = MapStyleJson.parse(
      document([
        {
          ...layer('water', 'fill', paint: {'fill-color': '#aad3df'}),
          'source-layer': 'water',
        },
        layer(
          'roads',
          'line',
          paint: {
            'line-color': [
              'match',
              ['get', 'class'],
              'motorway',
              '#e892a2',
              '#ffffff',
            ],
            'line-width': 2,
          },
        ),
      ]),
    );
    // The style is plain data: it survives the trip to a build isolate.
    expect(style.layers.length, 2);
    expect(style.layers.whereType<LineStyle>().length, 1);
  });
}
