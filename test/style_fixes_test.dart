import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart'
    show MvtTile, MvtFeature;
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _document(
  List<Map<String, Object?>> layers, {
  Map<String, Object?> source = const {
    'type': 'vector',
    'url': 'https://tiles.example.com/planet',
  },
}) => {
  'version': 8,
  'sources': <String, Object?>{'omt': source},
  'layers': layers,
};

Map<String, Object?> _layer(
  String id,
  String type, {
  Map<String, Object?> paint = const {},
  Map<String, Object?> layout = const {},
}) => {
  'id': id,
  'type': type,
  'source': 'omt',
  'source-layer': 'data',
  'paint': paint,
  'layout': layout,
};

MvtFeature _feature(Map<String, Object> properties) => MvtTile.decode(
  encodeVectorTile([
    TileFeature(GeometryType.point, [
      Int32List.fromList([1, 1]),
    ], properties: properties),
  ], layer: 'data')!,
).layers['data']!.features.single;

void main() {
  test('rows counted from the south in a vector source', () {
    VectorTileSource source(String? scheme) => MapStyleJson.parse(
      _document(
        [_layer('a', 'fill')],
        source: {
          'type': 'vector',
          'tiles': ['https://tiles.example.com/{z}/{x}/{y}.pbf'],
          'scheme': ?scheme,
        },
      ),
    ).source;
    expect(
      source('tms').urlTemplate,
      'https://tiles.example.com/{z}/{x}/{-y}.pbf',
    );
    expect(source('xyz').urlTemplate, source(null).urlTemplate);
    expect(source(null).urlTemplate, contains('{y}'));
  });

  test('a zoom function along a cubic Bezier curve', () {
    const curve = ['cubic-bezier', 0.42, 0, 1, 1];
    final line =
        MapStyleJson.parse(
              _document([
                _layer(
                  'l',
                  'line',
                  paint: {
                    'line-width': [
                      'interpolate',
                      curve,
                      ['zoom'],
                      10,
                      0,
                      20,
                      100,
                    ],
                    'line-color': [
                      'interpolate',
                      curve,
                      ['zoom'],
                      10,
                      '#000000',
                      20,
                      '#ffffff',
                    ],
                  },
                ),
              ]),
            ).layers.single
            as LineStyle;
    expect(line.width.at(10), 0);
    // CSS's ease-in, half way.
    expect(line.width.at(15), closeTo(31.5, 0.1));
    expect(line.width.at(20), 100);
    expect(line.color.at(15).r, closeTo(0.315, 0.002));
    expect(line.width.dependsOnFeature, isFalse);
  });

  test('ids of layers may hold a "#"', () {
    final layers = MapStyleJson.parse(
      _document([
        _layer(
          'poi#1',
          'symbol',
          layout: {
            'text-field': ['get', 'name'],
          },
        ),
        _layer(
          'building#3d',
          'fill-extrusion',
          paint: {
            'fill-extrusion-height': ['get', 'height'],
          },
        ),
      ]),
    ).layers;
    expect((layers[0] as SymbolStyle).textProperties, ['name']);
    expect((layers[1] as ExtrusionStyle).heightProperty, 'height');
  });

  test('a text in a condition of a color expression is a text', () {
    Color color(Object json, [Map<String, Object> properties = const {}]) =>
        ZoomColor.expression(
          Expression.fromJson(json),
        ).valueFor(_feature(properties), 14);
    const green = Color(0xFF00FF00), red = Color(0xFFFF0000);
    final match = [
      'match',
      [
        'coalesce',
        ['get', 'colour'],
        'red',
      ],
      ['red'],
      '#00ff00',
      '#0000ff',
    ];
    expect(color(match), green);
    expect(color(match, {'colour': 'red'}), green);
    expect(color(match, {'colour': 'blue'}), const Color(0xFF0000FF));
    expect(
      color([
        'case',
        [
          '==',
          [
            'case',
            ['has', 'x'],
            ['get', 'x'],
            'red',
          ],
          'red',
        ],
        [
          'coalesce',
          ['get', 'none'],
          'red',
        ],
        'blue',
      ]),
      red,
    );
  });
}
