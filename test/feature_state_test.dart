import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_test/flutter_test.dart';

Int32List ints(List<int> values) => Int32List.fromList(values);

const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');

/// Three squares of the layer `buildings`, ids 1, 2 and 3.
Uint8List _tile() => encodeVectorTile([
  for (var i = 1; i <= 3; i++)
    TileFeature(
      GeometryType.polygon,
      [
        ints([
          i * 1000,
          1000,
          i * 1000 + 500,
          1000,
          i * 1000 + 500,
          1500,
          i * 1000,
          1500,
        ]),
      ],
      properties: {'name': 'House $i'},
      id: i,
    ),
], layer: 'buildings')!;

void main() {
  group('Filter.state', () {
    MvtFeature feature(Map<String, Object?> state) {
      final f = MvtTile.decode(_tile()).layers['buildings']!.features.first;
      f.state = state;
      return f;
    }

    test('matches a feature whose state has the key set', () {
      expect(
        const Filter.state('hover').matches(feature({'hover': true})),
        isTrue,
      );
      expect(
        const Filter.state('hover').matches(feature({'hover': false})),
        isFalse,
      );
      expect(const Filter.state('hover').matches(feature({})), isFalse);
    });

    test('matches a value of the state', () {
      const sold = Filter.state('status', 'sold');
      expect(sold.matches(feature({'status': 'sold'})), isTrue);
      expect(sold.matches(feature({'status': 'free'})), isFalse);
    });

    test('compares by value and says that it reads the state', () {
      expect(const Filter.state('a'), const Filter.state('a'));
      expect(const Filter.state('a'), isNot(const Filter.state('b')));
      expect(const Filter.state('a').readsState, isTrue);
      expect(const Filter.eq('a', 1).readsState, isFalse);
      expect(
        const Filter.all([
          Filter.eq('a', 1),
          Filter.not(Filter.state('b')),
        ]).readsState,
        isTrue,
      );
    });
  });

  group('a tile built with feature states', () {
    const fill = FillStyle(
      id: 'houses',
      sourceLayer: 'buildings',
      color: ZoomColor(Color(0xFF888888)),
    );
    const highlight = FillStyle(
      id: 'selected',
      sourceLayer: 'buildings',
      filter: Filter.state('selected'),
      color: ZoomColor(Color(0xFFFF0000)),
    );

    TileMeshData build(
      List<StyleLayer> layers, [
      Map<(String?, int), Map<String, Object?>> states = const {},
    ]) => buildTileMesh(
      TileBuildJob(
        bytes: _tile(),
        tile: const TileId(14, 8802, 5373),
        styleZoom: 14,
        style: MapStyle(source: _source, layers: layers),
        buildLabels: false,
        states: states,
      ),
    );

    test('draws a layer filtered by state only for those features', () {
      final none = build([highlight]);
      expect(none.flat.isEmpty, isTrue);
      final one = build(
        [highlight],
        {
          (null, 2): {'selected': true},
        },
      );
      expect(one.flat.indices.length ~/ 3, 2, reason: 'one square');
      final two = build(
        [highlight],
        {
          ('buildings', 1): {'selected': true},
          (null, 3): {'selected': true},
        },
      );
      expect(two.flat.indices.length ~/ 3, 4);
      // A state of another source layer is not this one's.
      final other = build(
        [highlight],
        {
          ('roads', 1): {'selected': true},
        },
      );
      expect(other.flat.isEmpty, isTrue);
    });

    test('lists the features whose state its style reads', () {
      expect(build([fill]).stateIds, isNull);
      expect(build([fill, highlight]).stateIds, {1, 2, 3});
    });
  });

  group('MapController feature states', () {
    const layer = VectorTileLayer(
      style: MapStyle(source: _source, layers: []),
    );

    test('merges, reads and removes states', () {
      final controller = MapController();
      expect(controller.featureState(layer, 7), isEmpty);
      controller.setFeatureState(layer, 7, {'hover': true});
      controller.setFeatureState(layer, 7, {'selected': true});
      expect(controller.featureState(layer, 7), {
        'hover': true,
        'selected': true,
      });
      controller.removeFeatureState(layer, id: 7, key: 'hover');
      expect(controller.featureState(layer, 7), {'selected': true});
      controller.setFeatureState(layer, 8, {'hover': true}, sourceLayer: 'poi');
      expect(controller.featureState(layer, 8), isEmpty);
      expect(controller.featureState(layer, 8, sourceLayer: 'poi'), {
        'hover': true,
      });
      controller.removeFeatureState(layer);
      expect(controller.featureState(layer, 7), isEmpty);
      expect(controller.featureState(layer, 8, sourceLayer: 'poi'), isEmpty);
    });

    test('a state belongs to the source: layers of one source share it', () {
      final controller = MapController();
      controller.setFeatureState(layer, 1, {'a': 1});
      const same = VectorTileLayer(
        style: MapStyle(source: _source, layers: [], name: 'other'),
      );
      expect(controller.featureState(same, 1), {'a': 1});
    });

    test('tells which features changed since a version', () {
      final controller = MapController();
      final start = controller.featureStateVersion(_source);
      controller.setFeatureState(layer, 1, {'a': 1});
      controller.setFeatureState(layer, 2, {'a': 1});
      final middle = controller.featureStateVersion(_source);
      controller.setFeatureState(layer, 3, {'a': 1});
      expect(controller.featureStateVersion(_source), greaterThan(middle));
      expect(controller.featureStatesChangedSince(_source, start), {1, 2, 3});
      expect(controller.featureStatesChangedSince(_source, middle), {3});
      expect(controller.statesOf(_source), {
        (null, 1): {'a': 1},
        (null, 2): {'a': 1},
        (null, 3): {'a': 1},
      });
    });

    test('a hit gives the id to keep a state under', () {
      final hit = MapFeatureHit(
        layer: layer,
        position: const LatLng(0, 0),
        altitude: 0,
        distance: 1,
        styleLayer: const FillStyle(id: 'a', sourceLayer: 'a'),
        geometryType: GeometryType.polygon,
        properties: const {r'$index': 4},
      );
      expect(hit.stateId, 4);
      final withId = MapFeatureHit(
        layer: layer,
        position: const LatLng(0, 0),
        altitude: 0,
        distance: 1,
        styleLayer: const FillStyle(id: 'a', sourceLayer: 'a'),
        geometryType: GeometryType.polygon,
        properties: const {r'$index': 4},
        id: 9,
      );
      expect(withId.stateId, 9);
    });
  });

  group('style documents', () {
    test('a case on feature-state becomes a color that reads the state', () {
      final style = MapStyleJson.parse({
        'version': 8,
        'sources': {
          'v': {
            'type': 'vector',
            'tiles': ['https://e.test/{z}/{x}/{y}'],
          },
        },
        'layers': [
          {
            'id': 'parks',
            'type': 'fill',
            'source': 'v',
            'source-layer': 'park',
            'paint': {
              'fill-color': [
                'case',
                [
                  'boolean',
                  ['feature-state', 'hover'],
                  false,
                ],
                '#ff0000',
                '#00aa00',
              ],
            },
          },
        ],
      });
      // One layer whose color is worked out for each feature, and that is
      // built again when a state changes.
      final fill = style.layers.single as FillStyle;
      expect(fill.readsState, isTrue);
      expect(fill.filter, isNull);
      final park = MvtTile.decode(
        encodeVectorTile([
          TileFeature(GeometryType.polygon, [
            ints([0, 0, 10, 0, 10, 10]),
          ], id: 1),
        ], layer: 'park')!,
      ).layers['park']!.features.single;
      expect(fill.color.valueFor(park, 14), const Color(0xFF00AA00));
      park.state = {'hover': true};
      expect(fill.color.valueFor(park, 14), const Color(0xFFFF0000));
    });

    test('a case on feature-state of a dash still splits the layer', () {
      final style = MapStyleJson.parse({
        'version': 8,
        'sources': {
          'v': {
            'type': 'vector',
            'tiles': ['https://e.test/{z}/{x}/{y}'],
          },
        },
        'layers': [
          {
            'id': 'routes',
            'type': 'line',
            'source': 'v',
            'source-layer': 'route',
            'paint': {
              'line-dasharray': [
                'case',
                [
                  'boolean',
                  ['feature-state', 'planned'],
                  false,
                ],
                [
                  'literal',
                  [2, 1],
                ],
                [
                  'literal',
                  [1, 0],
                ],
              ],
            },
          },
        ],
      });
      final lines = style.layers.cast<LineStyle>().toList();
      expect(lines, hasLength(2));
      expect(lines.every((l) => l.readsState), isTrue);
    });
  });
}
