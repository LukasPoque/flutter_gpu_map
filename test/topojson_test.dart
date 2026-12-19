import 'dart:convert';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

/// A quantized topology: x = 10 + 0.5 qx, y = 50 + 0.25 qy. West and East
/// share the arc 0 as their border.
final _topology = <String, Object?>{
  'type': 'Topology',
  'bbox': [10, 50, 30, 60],
  'transform': {
    'scale': [0.5, 0.25],
    'translate': [10, 50],
  },
  'objects': {
    'areas': {
      'type': 'GeometryCollection',
      'geometries': [
        {
          'type': 'Polygon',
          'id': 'west',
          'properties': {'name': 'West'},
          'arcs': [
            [0, 1],
          ],
        },
        {
          'type': 'Polygon',
          'id': 2,
          'properties': {'name': 'East'},
          'arcs': [
            [-1, 2],
          ],
        },
        {
          'type': 'MultiPolygon',
          'properties': {'name': 'Islands'},
          'arcs': [
            [
              [3],
            ],
            [
              [4],
              [5],
            ],
          ],
        },
        {
          'type': null,
          'properties': {'name': 'Nothing'},
        },
        {
          'type': 'Polygon',
          'properties': {'name': 'Broken'},
          'arcs': [
            [99],
          ],
        },
      ],
    },
    'places': {
      'type': 'GeometryCollection',
      'geometries': [
        {
          'type': 'Point',
          'coordinates': [4, 8],
          'properties': {'name': 'A'},
        },
        {
          'type': 'MultiPoint',
          'coordinates': [
            [0, 0],
            [2, 4],
          ],
        },
        {
          'type': 'GeometryCollection',
          'id': 'group',
          'properties': {'group': 'g'},
          'geometries': [
            {
              'type': 'Point',
              'coordinates': [1, 1],
            },
            {
              'type': 'Point',
              'coordinates': [2, 2],
              'properties': {'own': true},
            },
          ],
        },
      ],
    },
    'roads': {
      'type': 'LineString',
      'arcs': [0, 6],
      'properties': {'name': 'Road'},
    },
    'rivers': {
      'type': 'MultiLineString',
      'arcs': [
        [6],
        [-3],
      ],
    },
  },
  'arcs': [
    [
      [4, 0],
      [0, 8],
    ],
    [
      [4, 8],
      [-4, 0],
      [0, -8],
      [4, 0],
    ],
    [
      [4, 0],
      [4, 0],
      [0, 8],
      [-4, 0],
    ],
    [
      [20, 20],
      [2, 0],
      [0, 2],
      [-2, -2],
    ],
    [
      [30, 30],
      [10, 0],
      [0, 10],
      [-10, -10],
    ],
    [
      [36, 31],
      [3, 0],
      [0, 3],
      [-3, -3],
    ],
    [
      [4, 8],
      [2, 4],
      [4, 0],
    ],
  ],
};

/// The place of the quantized position [x], [y].
LatLng q(num x, num y) => LatLng(50 + 0.25 * y, 10 + 0.5 * x);

void main() {
  group('MapFeature.fromTopoJson', () {
    final features = MapFeature.fromTopoJson(jsonEncode(_topology));

    test('reads every object, and leaves out what is empty or broken', () {
      expect(features.map((f) => f.type), [
        GeometryType.polygon,
        GeometryType.polygon,
        GeometryType.polygon,
        GeometryType.point,
        GeometryType.point,
        GeometryType.point,
        GeometryType.point,
        GeometryType.lineString,
        GeometryType.lineString,
      ]);
    });

    test('polygons that share an arc, with ids and properties', () {
      final west = features[0], east = features[1];
      expect(west.id, 'west');
      expect(west.properties, {'name': 'West'});
      expect(west.paths.single, [q(4, 0), q(4, 8), q(0, 8), q(0, 0), q(4, 0)]);
      expect(east.id, 2);
      // The shared arc backwards, then the arc of its own.
      expect(east.paths.single, [q(4, 8), q(4, 0), q(8, 0), q(8, 8), q(4, 8)]);
      final islands = features[2];
      expect(islands.paths, hasLength(3));
      expect(islands.holes, [2]);
      expect(islands.paths[2].first, q(36, 31));
    });

    test('points are quantized but not delta-encoded', () {
      expect(features[3].geometry.single.single, q(4, 8));
      expect(features[3].properties, {'name': 'A'});
      expect(features[4].geometry.single, [q(0, 0), q(2, 4)]);
      // Members of a collection without properties take the collection's.
      expect(features[5].properties, {'group': 'g'});
      expect(features[5].id, 'group');
      expect(features[6].properties, {'own': true});
    });

    test('lines join their arcs', () {
      final road = features[7];
      expect(road.properties, {'name': 'Road'});
      expect(road.paths.single, [q(4, 0), q(4, 8), q(6, 12), q(10, 12)]);
      final rivers = features[8];
      expect(rivers.paths, [
        [q(4, 8), q(6, 12), q(10, 12)],
        [q(4, 8), q(8, 8), q(8, 0), q(4, 0)],
      ]);
    });

    test('one object by its name', () {
      final roads = MapFeature.fromTopoJson(_topology, object: 'roads');
      expect(roads.single.properties['name'], 'Road');
      expect(
        () => MapFeature.fromTopoJson(_topology, object: 'lakes'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('lakes'), contains('areas')),
          ),
        ),
      );
    });

    test('a topology without quantization', () {
      final line = MapFeature.fromTopoJson({
        'type': 'Topology',
        'objects': {
          'a': {
            'type': 'LineString',
            'arcs': [0],
          },
          'b': {
            'type': 'Point',
            'coordinates': [5.5, 6.5],
          },
        },
        'arcs': [
          [
            [1, 2],
            [3, 4],
          ],
        ],
      });
      expect(line.first.paths.single, const [LatLng(2, 1), LatLng(4, 3)]);
      expect(line.last.geometry.single.single, const LatLng(6.5, 5.5));
    });

    test('a broken hole is left out, a broken outline drops its polygon', () {
      final square = [
        [0, 0],
        [0, 4],
        [4, 4],
        [4, 0],
        [0, 0],
      ];
      final hole = [
        [1, 1],
        [2, 1],
        [2, 2],
        [1, 1],
      ];
      final features = MapFeature.fromTopoJson({
        'type': 'Topology',
        'objects': {
          'yard': {
            'type': 'Polygon',
            'arcs': [
              [0],
              [99], // an arc that is not there
              [1],
              [double.infinity], // what jsonDecode makes of 1e400
            ],
          },
          'islands': {
            'type': 'MultiPolygon',
            'arcs': [
              [
                [99],
                [1],
              ],
              [
                [0],
                ['x'],
              ],
            ],
          },
        },
        'arcs': [square, hole],
      });
      expect(features, hasLength(2));
      final yard = features.first;
      expect(yard.paths, hasLength(2));
      expect(yard.holes, [1]);
      expect(yard.paths[1].first, const LatLng(1, 1));
      // The polygon whose outline is broken is left out, with its hole.
      final islands = features.last;
      expect(islands.paths.single.first, const LatLng(0, 0));
      expect(islands.holes, isEmpty);
    });

    test('what is not TopoJSON is refused', () {
      for (final broken in [
        '[]',
        '{"type": "FeatureCollection", "features": []}',
        '{"type": "Topology"}',
        '{"type": "Topology", "objects": {}, "arcs": 3}',
      ]) {
        expect(
          () => MapFeature.fromTopoJson(broken),
          throwsFormatException,
          reason: broken,
        );
      }
      expect(
        MapFeature.fromTopoJson('{"type": "Topology", "objects": {}}'),
        isEmpty,
      );
    });
  });

  test('MapData.topoJson', () {
    final data = MapData.topoJson(_topology, object: 'areas', maxZoom: 10);
    expect(data.features, hasLength(3));
    expect(data.maxZoom, 10);
  });
}
