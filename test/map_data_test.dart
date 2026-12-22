import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/data/data_tiles.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

Int32List ints(List<int> values) => Int32List.fromList(values);

/// The tile of [zoom] that holds [place].
TileId tileOf(LatLng place, int zoom) {
  final p = WebMercator.project(place);
  final n = 1 << zoom;
  return TileId(zoom, (p.x * n).floor(), (p.y * n).floor());
}

void main() {
  group('encodeVectorTile', () {
    test('writes what the reader reads', () {
      final bytes = encodeVectorTile([
        TileFeature(
          GeometryType.point,
          [
            ints([10, 20, 4000, 5]),
          ],
          properties: {
            'name': 'Gate',
            'height': 26,
            'ratio': 0.5,
            'open': true,
            'big': 5000000000,
            'negative': -7,
            'tags': ['a', 'b'],
            'nothing': null,
          },
          id: 42,
        ),
        TileFeature(GeometryType.lineString, [
          ints([0, 0, 100, 0, 100, 100]),
          ints([-5, 7, 9, -3]),
        ]),
        TileFeature(
          GeometryType.polygon,
          [
            ints([0, 0, 10, 0, 10, 10, 0, 10]),
            ints([2, 2, 2, 8, 8, 8, 8, 2]),
          ],
          properties: {'name': 'Gate'},
        ),
      ], layer: 'things')!;
      final layer = MvtTile.decode(bytes).layers['things']!;
      expect(layer.extent, 4096);
      expect(layer.features, hasLength(3));

      final point = layer.features[0];
      expect(point.type, GeometryType.point);
      expect(point.id, 42);
      expect(point.decodeGeometry().single, [10, 20, 4000, 5]);
      expect(point.properties, {
        'name': 'Gate',
        'height': 26,
        'ratio': 0.5,
        'open': true,
        'big': 5000000000,
        'negative': -7,
        'tags': '["a","b"]',
      });
      expect(point['height'], isA<int>());

      final line = layer.features[1];
      expect(line.type, GeometryType.lineString);
      expect(line.id, isNull);
      expect(line.decodeGeometry(), [
        [0, 0, 100, 0, 100, 100],
        [-5, 7, 9, -3],
      ]);

      final polygon = layer.features[2];
      expect(polygon.type, GeometryType.polygon);
      expect(polygon.decodeGeometry(), [
        [0, 0, 10, 0, 10, 10, 0, 10],
        [2, 2, 2, 8, 8, 8, 8, 2],
      ]);
      // Equal values are written once.
      expect(layer.values.where((v) => v == 'Gate'), hasLength(1));
    });

    test('1 and 1.0 stay apart, and nothing gives no tile', () {
      final bytes = encodeVectorTile([
        TileFeature(
          GeometryType.point,
          [
            ints([1, 1]),
          ],
          properties: {'a': 1, 'b': 1.0},
        ),
      ])!;
      final feature = MvtTile.decode(bytes).layers['']!.features.single;
      expect(feature['a'], isA<int>());
      expect(feature['b'], isA<double>());
      expect(encodeVectorTile(const []), isNull);
    });
  });

  group('MapFeature.fromGeoJson', () {
    test('reads every kind of geometry', () {
      final features = MapFeature.fromGeoJson(
        jsonEncode({
          'type': 'FeatureCollection',
          'features': [
            {
              'type': 'Feature',
              'id': 'gate',
              'properties': {'name': 'Gate', 'floors': 1},
              'geometry': {
                'type': 'Point',
                'coordinates': [13.3777, 52.5163, 34.0],
              },
            },
            {
              'type': 'Feature',
              'properties': null,
              'geometry': {
                'type': 'MultiPoint',
                'coordinates': [
                  [1, 2],
                  [3, 4],
                ],
              },
            },
            {
              'type': 'Feature',
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  [0, 0],
                  [1, 1],
                  [2, 0],
                ],
              },
            },
            {
              'type': 'Feature',
              'geometry': {
                'type': 'MultiLineString',
                'coordinates': [
                  [
                    [0, 0],
                    [1, 1],
                  ],
                  [
                    [5, 5],
                    [6, 6],
                  ],
                ],
              },
            },
            {
              'type': 'Feature',
              'geometry': {
                'type': 'Polygon',
                'coordinates': [
                  [
                    [0, 0],
                    [4, 0],
                    [4, 4],
                    [0, 4],
                    [0, 0],
                  ],
                  [
                    [1, 1],
                    [1, 2],
                    [2, 2],
                    [1, 1],
                  ],
                ],
              },
            },
            {
              'type': 'Feature',
              'geometry': {
                'type': 'MultiPolygon',
                'coordinates': [
                  [
                    [
                      [0, 0],
                      [1, 0],
                      [1, 1],
                    ],
                  ],
                  [
                    [
                      [5, 5],
                      [6, 5],
                      [6, 6],
                    ],
                    [
                      [5.5, 5.2],
                      [5.8, 5.2],
                      [5.8, 5.5],
                    ],
                  ],
                ],
              },
            },
            {
              'type': 'Feature',
              'properties': {'kind': 'mixed'},
              'geometry': {
                'type': 'GeometryCollection',
                'geometries': [
                  {
                    'type': 'Point',
                    'coordinates': [7, 8],
                  },
                  {
                    'type': 'LineString',
                    'coordinates': [
                      [7, 8],
                      [9, 9],
                    ],
                  },
                ],
              },
            },
          ],
        }),
      );
      expect(features, hasLength(8));
      final gate = features[0];
      expect(gate.type, GeometryType.point);
      expect(gate.geometry.single.single, const LatLng(52.5163, 13.3777));
      expect(gate.properties, {'name': 'Gate', 'floors': 1});
      expect(gate.id, 'gate');
      expect(features[1].geometry.single, hasLength(2));
      expect(features[1].properties, isEmpty);
      expect(features[2].type, GeometryType.lineString);
      expect(features[2].paths.single, hasLength(3));
      expect(features[3].paths, hasLength(2));
      expect(features[4].type, GeometryType.polygon);
      expect(features[4].paths, hasLength(2));
      expect(features[4].holes, [1]);
      expect(features[5].paths, hasLength(3));
      expect(features[5].holes, [2]);
      expect(features[6].type, GeometryType.point);
      expect(features[7].type, GeometryType.lineString);
      expect(features[7].properties, {'kind': 'mixed'});
    });

    test('a single feature, a bare geometry, decoded input', () {
      expect(
        MapFeature.fromGeoJson({
          'type': 'Feature',
          'geometry': {
            'type': 'Point',
            'coordinates': [1, 2],
          },
        }).single.geometry.single.single,
        const LatLng(2, 1),
      );
      expect(
        MapFeature.fromGeoJson({
          'type': 'LineString',
          'coordinates': [
            [0, 0],
            [1, 1],
          ],
        }).single.type,
        GeometryType.lineString,
      );
    });

    test('what is broken is left out or refused', () {
      expect(
        MapFeature.fromGeoJson({
          'type': 'FeatureCollection',
          'features': [
            {'type': 'Feature', 'geometry': null},
            {
              'type': 'Feature',
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  [0, 0],
                ],
              },
            },
            {
              'type': 'Feature',
              'geometry': {
                'type': 'Point',
                'coordinates': ['a', 'b'],
              },
            },
            {
              'type': 'Feature',
              'geometry': {
                'type': 'Polygon',
                'coordinates': [
                  [
                    [0, 0],
                    [1, 1],
                  ],
                ],
              },
            },
            {
              'type': 'Feature',
              'geometry': {'type': 'Curve', 'coordinates': []},
            },
            'nonsense',
          ],
        }),
        isEmpty,
      );
      expect(() => MapFeature.fromGeoJson('[1, 2]'), throwsFormatException);
      expect(() => MapFeature.fromGeoJson('{'), throwsFormatException);
      expect(
        () => MapFeature.fromGeoJson({'kind': 'x'}),
        throwsFormatException,
      );
      expect(
        () => MapFeature.fromGeoJson({'type': 'FeatureCollection'}),
        throwsFormatException,
      );
    });
  });

  group('clipping', () {
    test('a line is cut where it leaves the square', () {
      expect(clipLine([-10, 5, 20, 5], 0, 10), [
        [0, 5, 10, 5],
      ]);
      // Out and in again: two pieces.
      expect(clipLine([2, 2, 2, 20, 8, 20, 8, 2], 0, 10), [
        [2, 2, 2, 10],
        [8, 10, 8, 2],
      ]);
      // Inside altogether: as it is. Outside altogether: nothing.
      expect(clipLine([1, 1, 2, 3, 4, 4], 0, 10), [
        [1, 1, 2, 3, 4, 4],
      ]);
      expect(clipLine([20, 20, 30, 40], 0, 10), isEmpty);
      // Past a corner without touching the square.
      expect(clipLine([-5, 8, 8, 21], 0, 10), isEmpty);
      // Along an edge counts as inside.
      expect(clipLine([0, 0, 10, 0], 0, 10), [
        [0, 0, 10, 0],
      ]);
      expect(clipLine([5, 5], 0, 10), isEmpty);
    });

    test('a ring is cut to the square', () {
      // A square that hangs over the right edge.
      expect(clipRing([5, 2, 15, 2, 15, 8, 5, 8], 0, 10), [
        5, 2, 10, 2, 10, 8, 5, 8, //
      ]);
      // Around the whole square: the square itself.
      final around = clipRing([-5, -5, 15, -5, 15, 15, -5, 15], 0, 10);
      expect(around, hasLength(8));
      expect(around.toSet(), {0.0, 10.0});
      expect(clipRing([20, 20, 30, 20, 30, 30], 0, 10), isEmpty);
      expect(clipRing([1, 1, 2, 1, 2, 2], 0, 10), [1, 1, 2, 1, 2, 2]);
    });
  });

  group('cutting in turns', () {
    test('a long line is cut the same with and without its stretches', () {
      final random = math.Random(4);
      final points = <double>[];
      var x = 5.0, y = 5.0;
      for (var i = 0; i < 5000; i++) {
        points
          ..add(x += random.nextDouble() * 2 - 1)
          ..add(y += random.nextDouble() * 2 - 1);
      }
      final along = [for (var i = 0; i < 5000; i++) i / 4999];
      final line = ProjectedFeature(GeometryType.lineString, [
        Float64List.fromList(points),
      ], const {});
      final whole = clipLineAlong(points, along, 0, 10);
      final quick = clipLineAlong(
        points,
        along,
        0,
        10,
        stretches: line.stretchesOf(0),
      );
      expect(whole, isNotEmpty);
      expect(quick, hasLength(whole.length));
      for (var i = 0; i < whole.length; i++) {
        expect(quick[i].points, whole[i].points);
        expect(quick[i].start, whole[i].start);
        expect(quick[i].end, whole[i].end);
      }
    });

    test('a corner without a place ends a line, and the rest is drawn', () {
      expect(clipLine([1, 1, 2, 2, double.nan, 3, 4, 4, 5, 5], 0, 10), [
        [1, 1, 2, 2],
        [4, 4, 5, 5],
      ]);
    });

    test('only what is near a tile is looked at, in its order', () {
      final data = MapData([
        MapFeature.point(const LatLng(50, 10)),
        MapFeature.point(const LatLng(-50, -10)),
        MapFeature.point(const LatLng(51, 11)),
        // On past the antimeridian, and right on it.
        MapFeature.line(const [LatLng(-10, 170), LatLng(-10, 190)]),
        MapFeature.line(const [LatLng(-10, -190), LatLng(-10, -170)]),
        MapFeature.point(const LatLng(-20, 180)),
      ]);
      List<Object?> near(TileId id) => [
        for (final feature in data.featuresAt(id.z).near(id))
          feature.properties[ProjectedFeature.indexProperty],
      ];
      expect(near(const TileId(1, 1, 0)), [0, 2]);
      expect(near(const TileId(4, 0, 8)), [3, 4, 5]);
      expect(near(const TileId(4, 15, 8)), [3, 4, 5]);
      expect(near(const TileId(4, 8, 8)), isEmpty);
    });

    test('tiles asked for at once are those asked for one by one', () async {
      List<MapFeature> features() => [
        for (var i = 0; i < 3000; i++)
          MapFeature.point(
            LatLng(-60 + i % 120, -170 + i / 9),
            properties: {'n': i, 'half': i / 2, 'even': i.isEven},
          ),
      ];
      final ids = [
        for (var x = 0; x < 4; x++)
          for (var y = 0; y < 4; y++) TileId(2, x, y),
      ];
      final data = MapData(features());
      final together = await Future.wait(ids.map(data.tile));
      final other = MapData(features());
      for (var i = 0; i < ids.length; i++) {
        expect(together[i], await other.tile(ids[i]), reason: '${ids[i]}');
      }
    });

    test('frames get through while a tile is cut', () async {
      final data = MapData([
        for (var i = 0; i < 40000; i++)
          MapFeature.point(LatLng(i % 80, i % 170), properties: {'n': i}),
      ]);
      var turns = 0, done = false;
      final tile = data.tile(const TileId(0, 0, 0)).whenComplete(() {
        done = true;
      });
      while (!done) {
        await Future<void>.delayed(Duration.zero);
        turns++;
      }
      expect(await tile, isNotNull);
      expect(turns, greaterThan(5));
    });
  });

  group('sliceFeatures', () {
    // Tile 1/0/0 is the north-west quarter of the world.
    const tile = TileId(1, 0, 0);

    ProjectedFeature line(List<double> points) => ProjectedFeature(
      GeometryType.lineString,
      [Float64List.fromList(points)],
      const {'kind': 'road'},
    );

    test('lines are in the coordinates of the tile, over its edge', () {
      final features = sliceFeatures([
        line([0.25, 0.25, 0.75, 0.25]),
      ], tile);
      final feature = features.single;
      expect(feature.type, GeometryType.lineString);
      expect(feature.properties, {'kind': 'road'});
      // From the middle of the tile to the buffer beyond its east edge.
      expect(feature.paths.single, [2048, 2048, 4096 + 128, 2048]);
      // The next tile has the rest, starting in its buffer.
      final east = sliceFeatures([
        line([0.25, 0.25, 0.75, 0.25]),
      ], const TileId(1, 1, 0));
      expect(east.single.paths.single, [-128, 2048, 2048, 2048]);
    });

    test('what is elsewhere is not in the tile', () {
      expect(
        sliceFeatures([
          line([0.6, 0.6, 0.9, 0.9]),
        ], tile),
        isEmpty,
      );
    });

    test('points fall on one tile only', () {
      final point = ProjectedFeature(GeometryType.point, [
        // On the edge between two tiles, and a little inside the first.
        Float64List.fromList([0.5, 0.25, 0.49, 0.25]),
      ], const {});
      final west = sliceFeatures([point], tile);
      final east = sliceFeatures([point], const TileId(1, 1, 0));
      expect(west.single.paths.single, [4014, 2048]);
      expect(east.single.paths.single, [0, 2048]);
    });

    test('points that fall together stay, lines lose them', () {
      final path = line([0.25, 0.25, 0.2500001, 0.25, 0.3, 0.25]);
      expect(sliceFeatures([path], tile).single.paths.single, hasLength(4));
      // A line that is one point at this zoom is no line.
      expect(
        sliceFeatures([
          line([0.25, 0.25, 0.2500001, 0.25]),
        ], tile),
        isEmpty,
      );
    });

    test('polygons: outlines clockwise on screen, holes the other way', () {
      ProjectedFeature polygon(List<double> outline, List<double> hole) =>
          ProjectedFeature(
            GeometryType.polygon,
            [Float64List.fromList(outline), Float64List.fromList(hole)],
            const {},
            hole: const [false, true],
          );
      const square = [0.1, 0.1, 0.3, 0.1, 0.3, 0.3, 0.1, 0.3];
      const inner = [0.15, 0.15, 0.25, 0.15, 0.25, 0.25, 0.15, 0.25];
      List<double> turned(List<double> ring) => [
        for (var i = ring.length - 2; i >= 0; i -= 2) ...[ring[i], ring[i + 1]],
      ];
      // However the rings come, the tile has them the right way around.
      for (final feature in [
        polygon(square, inner),
        polygon(turned(square), inner),
        polygon(square, turned(inner)),
        polygon([...square, 0.1, 0.1], [...inner, 0.15, 0.15]),
      ]) {
        final rings = sliceFeatures([feature], tile).single.paths;
        expect(rings, hasLength(2));
        expect(rings[0], hasLength(8));
        expect(signedRingArea(rings[0]), greaterThan(0));
        expect(signedRingArea(rings[1]), lessThan(0));
        expect(classifyRings(rings), hasLength(1));
        expect(classifyRings(rings).single, hasLength(2));
      }
    });

    test('a polygon over the edge is cut in the buffer', () {
      final feature = ProjectedFeature(GeometryType.polygon, [
        Float64List.fromList([0.4, 0.1, 0.9, 0.1, 0.9, 0.2, 0.4, 0.2]),
      ], const {});
      final ring = sliceFeatures([feature], tile).single.paths.single;
      final xs = [for (var i = 0; i < ring.length; i += 2) ring[i]];
      expect(xs.reduce((a, b) => a > b ? a : b), 4096 + 128);
      // A hole whose outline is not in the tile is not there either.
      final far = ProjectedFeature(
        GeometryType.polygon,
        [
          Float64List.fromList([0.7, 0.7, 0.9, 0.7, 0.9, 0.9]),
          Float64List.fromList([0.1, 0.1, 0.2, 0.1, 0.2, 0.2]),
        ],
        const {},
        hole: const [false, true],
      );
      // (The feature as a whole reaches into the tile through its hole.)
      expect(sliceFeatures([far], tile), isEmpty);
    });
  });

  group('MapData', () {
    const gate = LatLng(52.5163, 13.3777);
    final data = MapData([
      MapFeature.point(gate, properties: {'name': 'Gate'}, id: 'gate'),
      MapFeature.line(const [
        LatLng(52.5163, 13.3700),
        LatLng(52.5163, 13.3850),
      ]),
      MapFeature.polygon(
        const [
          LatLng(52.514, 13.376),
          LatLng(52.514, 13.380),
          LatLng(52.516, 13.380),
          LatLng(52.516, 13.376),
        ],
        properties: {'kind': 'square'},
      ),
    ]);

    test('cuts tiles that the map can build', () async {
      final id = tileOf(gate, 14);
      final bytes = (await data.tile(id))!;
      final layer = MvtTile.decode(bytes).layers['']!;
      expect(layer.features, hasLength(3));
      expect(layer.features.first['name'], 'Gate');
      // Every feature knows which one it was cut from.
      expect(data.featureOf(layer.features[0].properties)!.id, 'gate');
      expect(
        data.featureOf(layer.features[2].properties)!.properties['kind'],
        'square',
      );
      expect(data.featureOf(const {'name': 'x'}), isNull);
    });

    test('tiles of the data build into meshes', () async {
      final id = tileOf(gate, 14);
      final bytes = (await data.tile(id))!;
      final layer = DataLayer(
        data: data,
        styles: const [
          FillStyle(id: 'areas', color: ZoomColor(Color(0x5500FF00))),
          LineStyle(
            id: 'lines',
            filter: Filter.geometry(GeometryType.lineString),
            color: ZoomColor(Color(0xFFFF0000)),
            width: ZoomDouble(4),
          ),
          CircleStyle(
            id: 'points',
            filter: Filter.geometry(GeometryType.point),
          ),
          SymbolStyle(id: 'names', textProperties: ['name']),
        ],
      );
      final mesh = buildTileMesh(
        TileBuildJob(
          bytes: bytes,
          tile: id,
          styleZoom: 14,
          style: layer.effectiveStyle,
        ),
      );
      // Two triangles of the square, the stroke of the line, one circle.
      expect(mesh.flat.isEmpty, isFalse);
      expect(mesh.flat.indices.length ~/ 3, greaterThanOrEqualTo(2 + 2 + 12));
      expect(mesh.labels.single.text, 'Gate');
      expect(mesh.extrusion.isEmpty, isTrue);
    });

    test(
      'tiles carry texts, numbers and booleans, not lists or dates',
      () async {
        final times = [DateTime.utc(2026, 5, 1), null];
        final track = MapFeature.line(
          const [LatLng(52.5163, 13.3700), LatLng(52.5163, 13.3850)],
          properties: {
            'name': 'Track',
            'length': 1.2,
            'open': true,
            'elevations': [
              [34.0, 36.5],
            ],
            'times': [times],
            'extra': {'a': 1},
            'time': DateTime.utc(2026, 5, 1),
          },
        );
        final data = MapData([track]);
        final bytes = (await data.tile(tileOf(gate, 14)))!;
        final feature = MvtTile.decode(bytes).layers['']!.features.single;
        // Lines also carry how far along them each piece starts and ends.
        expect(
          feature.properties.keys,
          unorderedEquals([
            'name',
            'length',
            'open',
            r'$index',
            r'$start',
            r'$end',
          ]),
        );
        // The feature as it was given keeps everything.
        expect(data.featureOf(feature.properties), same(track));
        expect(track.properties['times'], [times]);
      },
    );

    test('a tile without features is no tile', () async {
      expect(await data.tile(const TileId(14, 0, 0)), isNull);
      expect(await MapData(const []).tile(const TileId(0, 0, 0)), isNull);
    });

    test('knows where its features are', () {
      final bounds = data.bounds!;
      expect(bounds.southwest.latitude, closeTo(52.514, 1e-9));
      expect(bounds.southwest.longitude, closeTo(13.37, 1e-9));
      expect(bounds.northeast.latitude, closeTo(52.5163, 1e-9));
      expect(bounds.northeast.longitude, closeTo(13.385, 1e-9));
      expect(MapData(const []).bounds, isNull);
    });

    test('reads GeoJSON', () {
      final fromText = MapData.geoJson(
        '{"type":"Feature","geometry":{"type":"Point","coordinates":[1,2]}}',
        maxZoom: 12,
      );
      expect(fromText.features.single.type, GeometryType.point);
      expect(fromText.source.maxZoom, 12);
      expect(fromText.source.provider, isNotNull);
    });

    test('is a tile source that needs no server', () async {
      final fetcher = TileFetcher();
      addTearDown(fetcher.close);
      final resolved = await fetcher.resolve(data.source);
      expect(resolved.maxZoom, 16);
      expect(resolved.provider, isNotNull);
      final bytes = await fetcher.fetch(resolved, tileOf(gate, 16));
      expect(MvtTile.decode(bytes!).layers[''], isNotNull);
      expect(await fetcher.fetch(resolved, const TileId(3, 0, 0)), isNull);
      // The same data is the same source, other data another one.
      expect(data.source, data.source);
      expect(data.source, isNot(MapData(const []).source));
    });
  });

  group('DataLayer', () {
    final data = MapData(const []);

    test('keeps its style while its values stay the same', () {
      MapStyle style(double width, {Filter? filter}) => DataLayer(
        data: data,
        styles: [
          LineStyle(
            id: 'lines',
            filter: filter,
            color: const ZoomColor(Color(0xFF112233)),
            width: ZoomDouble(width),
            dash: const [2, 1],
          ),
        ],
      ).effectiveStyle;
      final first = style(3, filter: Filter.eq('kind', 'road'));
      // Built again from equal values: the same style, nothing to redo.
      expect(
        identical(style(3, filter: Filter.eq('kind', 'road')), first),
        isTrue,
      );
      expect(
        identical(style(4, filter: Filter.eq('kind', 'road')), first),
        isFalse,
      );
      expect(
        identical(style(3, filter: Filter.eq('kind', 'path')), first),
        isFalse,
      );
      expect(identical(style(3), first), isFalse);
      expect(first.background.a, 0);
      expect(first.source, data.source);
      // Other data is another style.
      expect(
        identical(
          DataLayer(
            data: MapData(const []),
            styles: first.layers,
          ).effectiveStyle,
          first,
        ),
        isFalse,
      );
    });
  });

  group('styles compare by value', () {
    test('zoom values', () {
      expect(ZoomDouble(2), ZoomDouble(2));
      expect(ZoomDouble(2), isNot(ZoomDouble(3)));
      expect(
        ZoomDouble.stops([(1, 2), (3, 4)], base: 1.5),
        ZoomDouble.stops([(1, 2), (3, 4)], base: 1.5),
      );
      expect(
        ZoomDouble.stops([(1, 2), (3, 4)]),
        isNot(ZoomDouble.stops([(1, 2), (3, 5)])),
      );
      expect(ZoomColor(Color(0xFF010203)), ZoomColor(Color(0xFF010203)));
      expect(ZoomColor(Color(0xFF010203)), isNot(ZoomColor(Color(0xFF010204))));
      expect(ZoomDouble(2).hashCode, ZoomDouble(2).hashCode);
    });

    test('filters', () {
      Filter a() => Filter.all([
        Filter.isIn('class', ['a', 'b']),
        Filter.not(Filter.has('tunnel')),
        Filter.gte('rank', 3),
        Filter.geometry(GeometryType.lineString),
      ]);
      expect(a(), a());
      expect(a().hashCode, a().hashCode);
      expect(Filter.eq('a', 1), isNot(Filter.eq('a', 2)));
      expect(Filter.eq('a', 1), isNot(Filter.notEq('a', 1)));
      expect(Filter.lt('a', 1), isNot(Filter.lte('a', 1)));
      expect(
        Filter.any([Filter.has('a')]),
        isNot(Filter.all([Filter.has('a')])),
      );
    });

    test('style layers', () {
      SymbolStyle symbol(double size) => SymbolStyle(
        id: 'names',
        textProperties: const ['name:en', 'name'],
        size: ZoomDouble(size),
        fontFamilyFallback: const ['Noto Sans'],
      );
      expect(symbol(12), symbol(12));
      expect(symbol(12), isNot(symbol(13)));
      expect(symbol(12).hashCode, symbol(12).hashCode);
      expect(
        const FillStyle(id: 'a', color: ZoomColor(Color(0xFF000000))),
        isNot(const LineStyle(id: 'a', color: ZoomColor(Color(0xFF000000)))),
      );
      expect(
        const CircleStyle(id: 'a', sourceLayer: 'poi'),
        isNot(const CircleStyle(id: 'a')),
      );
    });
  });

  group('PolylineLayer and PolygonLayer', () {
    const route = [
      LatLng(52.51, 13.37),
      LatLng(52.52, 13.38),
      LatLng(52.52, 13.40),
    ];
    const blue = Color(0xFF0000FF), red = Color(0xFFFF0000);

    test('lines of one look share a style layer', () {
      final layer = PolylineLayer(
        polylines: const [
          MapPolyline(points: route, color: blue, width: 5),
          MapPolyline(points: route, color: red, width: 3, borderWidth: 1),
          MapPolyline(points: route, color: blue, width: 5),
        ],
      );
      final styles = layer.effectiveStyle.layers.cast<LineStyle>();
      // The border of the red line first, then the two looks.
      expect(styles.map((s) => s.id), ['border-1', 'line-0', 'line-1']);
      expect(styles[0].width.at(10), 5);
      expect(styles[0].color.at(10).toARGB32(), 0xFFFFFFFF);
      expect(styles[1].color.at(10), blue);
      expect(styles[1].width.at(10), 5);
      expect(styles[2].color.at(10), red);
      expect(layer.data.features, hasLength(3));
      expect(layer.data.features[2].id, 2);
      expect(layer.data.features.map((f) => f.properties['look']), [0, 1, 0]);
      expect(layer.effectiveStyle.source, layer.data.source);
    });

    test('a layer built again from equal lines is the same', () {
      PolylineLayer build(Color color, List<LatLng> points) => PolylineLayer(
        polylines: [
          MapPolyline(points: [...points], color: color, dash: const [2, 2]),
        ],
      );
      final first = build(blue, route).effectiveStyle;
      expect(identical(build(blue, route).effectiveStyle, first), isTrue);
      expect(identical(build(red, route).effectiveStyle, first), isFalse);
      expect(
        identical(build(blue, route.sublist(0, 2)).effectiveStyle, first),
        isFalse,
      );
    });

    test('a line becomes a stroke on the tile', () async {
      final layer = PolylineLayer(
        polylines: const [MapPolyline(points: route)],
      );
      final id = tileOf(route.first, 13);
      final mesh = buildTileMesh(
        TileBuildJob(
          bytes: (await layer.data.tile(id))!,
          tile: id,
          styleZoom: 13,
          style: layer.effectiveStyle,
        ),
      );
      expect(mesh.flat.isEmpty, isFalse);
      // Four logical pixels wide at this zoom and the next.
      expect(mesh.flat.widths[0], 4);
      expect(mesh.flat.widths[1], 4);
    });

    test('areas get a fill and an outline', () async {
      const outline = [
        LatLng(52.514, 13.376),
        LatLng(52.514, 13.380),
        LatLng(52.516, 13.380),
        LatLng(52.516, 13.376),
      ];
      const hole = [
        LatLng(52.5145, 13.377),
        LatLng(52.5145, 13.379),
        LatLng(52.5155, 13.379),
        LatLng(52.5155, 13.377),
      ];
      final layer = PolygonLayer(
        polygons: const [
          MapPolygon(points: outline, holes: [hole]),
          MapPolygon(points: outline, color: Color(0x00000000), borderWidth: 0),
        ],
      );
      // The second area has nothing to draw.
      expect(layer.effectiveStyle.layers.map((s) => s.id), [
        'area-0',
        'outline-0',
      ]);
      final id = tileOf(outline.first, 15);
      final bytes = (await layer.data.tile(id))!;
      final rings = MvtTile.decode(
        bytes,
      ).layers['']!.features.first.decodeGeometry();
      expect(classifyRings(rings).single, hasLength(2));
      final filled = buildTileMesh(
        TileBuildJob(
          bytes: bytes,
          tile: id,
          styleZoom: 15,
          style: MapStyle(
            source: layer.data.source,
            layers: [layer.effectiveStyle.layers.first],
          ),
        ),
      );
      // A square with a square hole: eight triangles.
      expect(filled.flat.indices.length ~/ 3, 8);
      expect(
        identical(
          PolygonLayer(
            polygons: const [
              MapPolygon(points: outline, holes: [hole]),
              MapPolygon(
                points: outline,
                color: Color(0x00000000),
                borderWidth: 0,
              ),
            ],
          ).effectiveStyle,
          layer.effectiveStyle,
        ),
        isTrue,
      );
    });
  });

  test('a point on the antimeridian is drawn once, on one side', () async {
    Future<int> points(MapData data, TileId tile) async {
      final bytes = await data.source.provider!(tile);
      if (bytes == null) return 0;
      return MvtTile.decode(bytes).layers['']!.features.length;
    }

    for (final longitude in [180.0, -180.0]) {
      for (final cluster in [null, const MapClustering()]) {
        final data = MapData([
          MapFeature.point(LatLng(10, longitude)),
        ], cluster: cluster);
        expect(await points(data, const TileId(0, 0, 0)), 1);
        expect(
          await points(data, const TileId(1, 0, 0)) +
              await points(data, const TileId(1, 1, 0)),
          1,
          reason: '$longitude',
        );
      }
    }
  });

  test('a point without a place is left out', () async {
    for (final cluster in [null, const MapClustering()]) {
      final data = MapData([
        MapFeature.points(const [LatLng(double.nan, 5), LatLng(10, 20)]),
        MapFeature.point(const LatLng(0, double.infinity)),
      ], cluster: cluster);
      final bytes = await data.source.provider!(const TileId(0, 0, 0));
      expect(MvtTile.decode(bytes!).layers['']!.features, hasLength(1));
    }
  });

  group('many layers on a map keep their tiles when they are built again', () {
    // Styles are told apart by identity: another one draws all tiles anew.
    void expectSame(List<VectorTileLayer> Function() build) {
      var layers = build();
      final first = [for (final layer in layers) layer.effectiveStyle];
      for (var i = 0; i < 3; i++) {
        layers = build();
        for (var k = 0; k < layers.length; k++) {
          expect(layers[k].effectiveStyle, same(first[k]), reason: 'layer $k');
        }
      }
    }

    test('lines, areas and markers with clusters', () {
      expectSame(
        () => [
          for (var i = 0; i < 12; i++)
            PolylineLayer(
              polylines: [
                MapPolyline(points: [LatLng(0, i + 0.0), const LatLng(1, 1)]),
              ],
            ),
        ],
      );
      expectSame(
        () => [
          for (var i = 0; i < 12; i++)
            PolygonLayer(
              polygons: [
                MapPolygon(
                  points: [
                    LatLng(0, i + 0.0),
                    const LatLng(20, 1),
                    const LatLng(20, 30),
                  ],
                ),
              ],
            ),
        ],
      );
    });

    test('styles of one data', () {
      final data = MapData([MapFeature.point(const LatLng(1, 2))]);
      expectSame(
        () => [
          for (var i = 0; i < 12; i++)
            DataLayer(
              data: data,
              styles: [CircleStyle(id: 'c$i')],
            ),
        ],
      );
    });

    test('while one of them changes all the time', () {
      PolylineLayer still(int i) => PolylineLayer(
        polylines: [
          MapPolyline(points: [LatLng(0, i + 0.0), const LatLng(5, 5)]),
        ],
      );
      var layers = [for (var i = 0; i < 10; i++) still(i)];
      final first = [for (final layer in layers) layer.effectiveStyle];
      for (var frame = 0; frame < 200; frame++) {
        PolylineLayer(
          polylines: [
            MapPolyline(points: [LatLng(9, frame / 10), const LatLng(6, 6)]),
          ],
        ).effectiveStyle;
        layers = [for (var i = 0; i < 10; i++) still(i)];
        for (var k = 0; k < layers.length; k++) {
          expect(layers[k].effectiveStyle, same(first[k]));
        }
      }
    });

    test('a list changed in place is seen', () {
      final lines = [
        const MapPolyline(points: [LatLng(0, 0), LatLng(1, 1)]),
      ];
      final layer = PolylineLayer(polylines: lines);
      final before = layer.effectiveStyle;
      expect(layer.effectiveStyle, same(before));
      lines.add(const MapPolyline(points: [LatLng(2, 0), LatLng(3, 1)]));
      expect(layer.effectiveStyle, isNot(same(before)));
      expect(layer.data.features, hasLength(2));
    });
  });
}
