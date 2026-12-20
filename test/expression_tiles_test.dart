import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_gpu_map/src/render/mesh_worker.dart';
import 'package:flutter_gpu_map/src/style/sprite_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

Int32List ints(List<int> values) => Int32List.fromList(values);

const _tile = TileId(14, 8802, 5373);
const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');

/// Three lines across the tile at rows 1000, 2000 and 3000: a motorway with
/// one lane, a primary road with four, and a path without lanes.
Uint8List _roads() => encodeVectorTile([
  for (final (i, properties) in [
    {'class': 'motorway', 'lanes': 1, 'name': 'A Road', 'ref': 'A1'},
    {'class': 'primary', 'lanes': 4, 'name': 'B Road'},
    {'class': 'path', 'name': 'Footway'},
  ].indexed)
    TileFeature(
      GeometryType.lineString,
      [
        ints([0, (i + 1) * 1000, 4096, (i + 1) * 1000]),
      ],
      properties: properties,
      id: i + 1,
    ),
], layer: 'roads')!;

/// Three squares in a row: 5 m, 50 m and no height, 2, 10 and no levels.
Uint8List _houses() => encodeVectorTile([
  for (final (i, properties) in [
    {'height': 5, 'levels': 2},
    {'height': 50, 'levels': 10},
    <String, Object?>{},
  ].indexed)
    TileFeature(
      GeometryType.polygon,
      [
        ints([
          (i + 1) * 1000,
          1000,
          (i + 1) * 1000 + 500,
          1000,
          (i + 1) * 1000 + 500,
          1500,
          (i + 1) * 1000,
          1500,
        ]),
      ],
      properties: properties,
      id: i + 1,
    ),
], layer: 'buildings')!;

/// Points with names, numbers and ranks.
Uint8List _places() => encodeVectorTile([
  for (final (i, properties) in [
    {'name': 'Alpha', 'ref': '1', 'rank': 3, 'size': 20, 'kind': 'bus'},
    {'name': 'Beta', 'rank': 1, 'size': 10, 'kind': 'rail'},
    {'name': 'Gamma', 'size': 10},
  ].indexed)
    TileFeature(
      GeometryType.point,
      [
        ints([(i + 1) * 1000, 2000]),
      ],
      properties: properties,
      id: i + 1,
    ),
], layer: 'places')!;

TileMeshData _build(
  Uint8List bytes,
  List<StyleLayer> layers, {
  int zoom = 14,
  Map<(String?, int), Map<String, Object?>> states = const {},
}) => buildTileMesh(
  TileBuildJob(
    bytes: bytes,
    tile: _tile,
    styleZoom: zoom,
    style: MapStyle(source: _source, layers: layers),
    states: states,
  ),
);

/// The values of a stream with [stride] values per vertex, at [offset],
/// by the rounded scene z of the vertex.
Map<int, Set<double>> _byRow(
  FlatMeshData flat,
  Float32List stream,
  int stride, [
  int offset = 0,
]) {
  final out = <int, Set<double>>{};
  for (var v = 0; v < flat.vertexCount; v++) {
    final z = flat.positions[v * 3 + 2].round();
    (out[z] ??= {}).add(stream[v * stride + offset]);
  }
  return out;
}

/// The scene z of row [y] of the tile's extent.
int _rowZ(int y) => ((2048 - y) * WebMercator.tileSizeUnits(14) / 4096).round();

void main() {
  group('lines', () {
    test('widths worked out for each feature', () {
      final mesh = _build(_roads(), [
        LineStyle(
          id: 'roads',
          sourceLayer: 'roads',
          color: const ZoomColor(ui.Color(0xFF000000)),
          width: ZoomDouble.expression(
            const Expression.get('lanes') * 2,
            fallback: 1,
          ),
        ),
      ]);
      final widths = _byRow(mesh.flat, mesh.flat.widths, 2);
      expect(widths[_rowZ(1000)], {2});
      expect(widths[_rowZ(2000)], {8});
      expect(widths[_rowZ(3000)], {1}, reason: 'no lanes: the fallback');
    });

    test('zoom in a feature expression: at the style zoom and one closer', () {
      final mesh = _build(_roads(), [
        LineStyle(
          id: 'roads',
          sourceLayer: 'roads',
          filter: const Filter.has('lanes'),
          color: const ZoomColor(ui.Color(0xFF000000)),
          width: ZoomDouble.expression(
            Expression.interpolate(Expression.zoom, [
              (14, const Expression.get('lanes')),
              (15, const Expression.get('lanes') * 3),
            ]),
          ),
        ),
      ]);
      final w0 = _byRow(mesh.flat, mesh.flat.widths, 2);
      final w1 = _byRow(mesh.flat, mesh.flat.widths, 2, 1);
      expect(w0[_rowZ(1000)], {1});
      expect(w1[_rowZ(1000)], {3});
      expect(w0[_rowZ(2000)], {4});
      expect(w1[_rowZ(2000)], {12});
      expect(w0[_rowZ(3000)], isNull, reason: 'filtered out');
    });

    test('colors, opacities, gaps and offsets for each feature', () {
      final mesh = _build(_roads(), [
        LineStyle(
          id: 'roads',
          sourceLayer: 'roads',
          color: ZoomColor.expression(
            Expression.fromJson([
              'match',
              ['get', 'class'],
              'motorway',
              '#ff0000',
              '#0000ff',
            ]),
          ),
          opacity: ZoomDouble.expression(
            Expression.fromJson([
              'case',
              ['has', 'lanes'],
              1,
              0,
            ]),
          ),
          width: const ZoomDouble(2),
          gapWidth: ZoomDouble.expression(const Expression.get('lanes')),
          offset: ZoomDouble.expression(
            Expression.fromJson([
              '-',
              ['get', 'lanes'],
            ]),
          ),
        ),
      ]);
      final red = _byRow(mesh.flat, mesh.flat.colors, 4);
      expect(red[_rowZ(1000)], {1});
      expect(red[_rowZ(2000)], {0});
      expect(red[_rowZ(3000)], isNull, reason: 'opacity 0: not drawn');
      // A casing: the gap and twice the width.
      final widths = _byRow(mesh.flat, mesh.flat.widths, 2);
      expect(widths[_rowZ(1000)], {5});
      expect(widths[_rowZ(2000)], {8});
      // Offsets need the stream of directions.
      expect(mesh.flat.slopes, isNotNull);
    });

    test('a value that does not depend on the feature keeps its mesh', () {
      LineStyle style(ZoomDouble width, ZoomColor color) => LineStyle(
        id: 'roads',
        sourceLayer: 'roads',
        color: color,
        width: width,
      );
      final plain = _build(_roads(), [
        style(
          const ZoomDouble.stops([(10, 1), (20, 11)]),
          const ZoomColor(ui.Color(0xFF336699)),
        ),
      ]);
      final computed = _build(_roads(), [
        style(
          ZoomDouble.expression(
            Expression.fromJson([
              'interpolate',
              ['linear'],
              ['zoom'],
              10,
              1,
              20,
              11,
            ]),
          ),
          ZoomColor.expression(const Expression.literal('#336699')),
        ),
      ]);
      expect(computed.flat.widths, plain.flat.widths);
      expect(computed.flat.colors, plain.flat.colors);
      expect(computed.flat.positions, plain.flat.positions);
    });

    test('a filter expression, with the zoom', () {
      final style = [
        LineStyle(
          id: 'roads',
          sourceLayer: 'roads',
          color: const ZoomColor(ui.Color(0xFF000000)),
          filter: Filter.expression(
            Expression.fromJson([
              'any',
              [
                '>=',
                ['zoom'],
                15,
              ],
              [
                '>',
                [
                  '*',
                  ['get', 'lanes'],
                  2,
                ],
                4,
              ],
            ]),
          ),
        ),
      ];
      final at14 = _build(_roads(), style).flat;
      expect(_byRow(at14, at14.positions, 3).keys, [_rowZ(2000)]);
      final at15 = _build(_roads(), style, zoom: 15).flat;
      expect(_byRow(at15, at15.positions, 3), hasLength(3));
    });
  });

  group('fills, circles and buildings', () {
    test('fill colors from an interpolation over a property', () {
      final mesh = _build(_houses(), [
        FillStyle(
          id: 'houses',
          sourceLayer: 'buildings',
          color: ZoomColor.expression(
            Expression.interpolate(const Expression.get('height'), [
              (0, const ui.Color(0xFF000000)),
              (100, const ui.Color(0xFFFFFFFF)),
            ]),
            fallback: const ui.Color(0xFFFF0000),
          ),
        ),
      ]);
      final colors = mesh.flat.colors;
      final reds = <double>{};
      for (var v = 0; v < mesh.flat.vertexCount; v++) {
        reds.add((colors[v * 4] * 1000).roundToDouble());
      }
      // 5 m and 50 m are two greys, the house without a height is red.
      expect(reds, hasLength(3));
      expect(reds, contains(1000));
    });

    test('buildings: color, opacity and heights per feature', () {
      final mesh = _build(_houses(), [
        ExtrusionStyle(
          id: 'houses',
          sourceLayer: 'buildings',
          color: ZoomColor.expression(
            Expression.fromJson([
              'step',
              ['get', 'height'],
              '#00ff00',
              20,
              '#ff0000',
            ]),
          ),
          opacity: ZoomDouble.expression(
            Expression.fromJson([
              'case',
              ['has', 'height'],
              1,
              0,
            ]),
          ),
          height: ZoomDouble.expression(
            const Expression.get('levels') * 3,
            fallback: 8,
          ),
          base: ZoomDouble.expression(const Expression.get('levels') - 2),
        ),
      ]);
      final unitsPerMeter =
          1 /
          WebMercator.metersPerUnit(
            WebMercator.latFromY((_tile.y + 0.5) / (1 << _tile.z)),
          );
      expect(mesh.extrusion.maxHeight, closeTo(30 * unitsPerMeter, 1e-3));
      expect(mesh.extrusion.minHeight, closeTo(0, 1e-3));
      final greens = <double>{}, reds = <double>{};
      for (var v = 0; v < mesh.extrusion.vertexCount; v++) {
        reds.add(mesh.extrusion.colors[v * 4]);
        greens.add(mesh.extrusion.colors[v * 4 + 1]);
      }
      expect(reds, {0, 1});
      expect(greens, {0, 1});
      // The third house has opacity 0 and is left out.
      final scale = WebMercator.tileSizeUnits(14) / 4096;
      final columns = <double>{
        for (var v = 0; v < mesh.extrusion.vertexCount; v++)
          (mesh.extrusion.positions[v * 3] / scale + 2048).roundToDouble(),
      };
      expect(columns, {1000, 1500, 2000, 2500});
    });

    test('circle radius and colors per feature', () {
      final mesh = _build(_places(), [
        CircleStyle(
          id: 'dots',
          sourceLayer: 'places',
          radius: ZoomDouble.expression(const Expression.get('size') / 2),
          color: ZoomColor.expression(
            Expression.fromJson([
              'case',
              ['has', 'ref'],
              '#ff0000',
              '#0000ff',
            ]),
          ),
        ),
      ]);
      final diameters = <double>{
        for (var v = 0; v < mesh.flat.vertexCount; v++) mesh.flat.widths[v * 2],
      };
      expect(diameters, {20, 10});
      final reds = <double>{
        for (var v = 0; v < mesh.flat.vertexCount; v++) mesh.flat.colors[v * 4],
      };
      expect(reds, {1, 0});
    });
  });

  group('labels', () {
    test('texts, icons and sort keys from expressions', () {
      final mesh = _build(_places(), [
        SymbolStyle(
          id: 'names',
          sourceLayer: 'places',
          text: Expression.fromJson([
            'case',
            ['has', 'ref'],
            [
              'concat',
              ['get', 'name'],
              ' (',
              ['get', 'ref'],
              ')',
            ],
            ['get', 'name'],
          ]),
          icon: Expression.fromJson([
            'match',
            ['get', 'kind'],
            'rail',
            'railway',
            'bus',
            'bus_stop',
            '',
          ]),
          sortKey: ZoomDouble.expression(
            const Expression.get('rank'),
            fallback: 100,
          ),
        ),
      ]);
      final byText = {for (final label in mesh.labels) label.text: label};
      expect(byText.keys, {'Alpha (1)', 'Beta', 'Gamma'});
      expect(byText['Alpha (1)']!.icon, 'bus_stop');
      expect(byText['Beta']!.icon, 'railway');
      expect(byText['Gamma']!.icon, isNull, reason: 'an empty name');
      // Lower sort keys first; without one, last.
      final ranked = [...mesh.labels]..sort((a, b) => a.rank.compareTo(b.rank));
      expect(ranked.map((l) => l.text), ['Beta', 'Alpha (1)', 'Gamma']);
      // Nothing of their look depends on the feature.
      expect(mesh.labels.every((l) => l.look == null), isTrue);
    });

    test('the look of each label: size, colors, halo, icon', () {
      final mesh = _build(_places(), [
        SymbolStyle(
          id: 'names',
          sourceLayer: 'places',
          textProperties: const ['name'],
          size: ZoomDouble.expression(const Expression.get('size')),
          color: ZoomColor.expression(
            Expression.fromJson([
              'case',
              ['has', 'ref'],
              '#ff0000',
              '#000000',
            ]),
          ),
          haloWidth: ZoomDouble.expression(const Expression.get('size') / 10),
          iconRotate: ZoomDouble.expression(const Expression.get('rank') * 30),
          iconOpacity: const ZoomDouble(0.5),
        ),
      ]);
      final byText = {for (final label in mesh.labels) label.text: label};
      final alpha = byText['Alpha']!.look!;
      expect(alpha.size, 20);
      expect(alpha.color, 0xFFFF0000);
      expect(alpha.haloWidth, 2);
      expect(alpha.iconRotate, 90);
      expect(alpha.haloColor, isNull, reason: 'the same for every label');
      expect(alpha.iconOpacity, isNull, reason: 'the same for every label');
      final gamma = byText['Gamma']!.look!;
      expect(gamma.size, 10);
      expect(gamma.color, 0xFF000000);
      expect(gamma.iconRotate, 0, reason: 'no rank: the fallback');
      expect(byText['Beta']!.look, isNot(alpha));
    });

    testWidgets('the atlas draws each look, and turns icons', (tester) async {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawRect(
          const ui.Rect.fromLTWH(0, 0, 40, 20),
          ui.Paint()..color = const ui.Color(0xFF0000FF),
        );
        final image = await recorder.endRecording().toImage(40, 20);
        final sheet = SpriteSheet(
          image,
          parseSpriteIndex({
            'bar': {'x': 0, 'y': 0, 'width': 40, 'height': 20, 'pixelRatio': 1},
          }),
        );
        const layer = SymbolStyle(
          id: 'pins',
          textProperties: ['name'],
          iconImage: 'bar',
          size: ZoomDouble(12),
          haloWidth: ZoomDouble(0),
        );
        final style = MapStyle(source: _source, layers: const [layer]);
        LabelCandidate candidate(String text, [LabelLook? look]) =>
            LabelCandidate(
              text: text,
              icon: 'bar',
              x: 0,
              z: 0,
              styleIndex: 0,
              rank: 0,
              look: look,
            );
        final atlas = await buildLabelAtlas(
          [
            candidate(''),
            candidate('', const LabelLook(iconRotate: 90)),
            candidate('', const LabelLook(iconRotate: 45)),
            candidate('', const LabelLook(iconSize: 2)),
            candidate('Big', const LabelLook(size: 30)),
            candidate('Big'),
          ],
          style,
          14,
          pixelRatio: 1,
          sprites: sheet,
        );
        expect(atlas, isNotNull);
        final sprites = atlas!.sprites;
        expect(sprites, hasLength(6));
        final plain = sprites[0], quarter = sprites[1], eighth = sprites[2];
        expect((plain.width, plain.height), (42, 22));
        expect(plain.icon, isNull, reason: 'upright: part of the picture');
        // Turned icons are quads of their own that the material turns: they
        // share one upright picture.
        for (final (turned, angle) in [(quarter, 90.0), (eighth, 45.0)]) {
          final icon = turned.icon!;
          expect(icon.rotate, angle);
          expect(icon.kind, LabelQuadKind.screen);
          expect((icon.width, icon.height), (40, 20));
          expect((icon.anchorX, icon.anchorY), (20, 10));
          expect(turned.hasBody, isFalse, reason: 'no text');
        }
        expect(
          (quarter.icon!.u0, quarter.icon!.v0),
          (eighth.icon!.u0, eighth.icon!.v0),
        );
        // Labels that look different in another way do not share a picture.
        expect(sprites[3].width, 82);
        final big = sprites.firstWhere((s) => s.text == 'Big' && s.height > 50);
        final small = sprites.lastWhere((s) => s.text == 'Big');
        expect(big.height, greaterThan(small.height));
      });
    });
  });

  group('state, hits, isolates', () {
    test('a value that reads the feature state rebuilds with it', () {
      final layer = FillStyle(
        id: 'houses',
        sourceLayer: 'buildings',
        color: ZoomColor.expression(
          Expression.fromJson([
            'case',
            [
              'boolean',
              ['feature-state', 'selected'],
              false,
            ],
            '#ff0000',
            '#888888',
          ]),
        ),
      );
      expect(layer.readsState, isTrue);
      final plain = _build(_houses(), [layer]);
      expect(plain.stateIds, {1, 2, 3});
      Set<double> reds(TileMeshData mesh) => {
        for (var v = 0; v < mesh.flat.vertexCount; v++) mesh.flat.colors[v * 4],
      };
      expect(reds(plain), hasLength(1));
      final selected = _build(
        _houses(),
        [layer],
        states: {
          (null, 2): {'selected': true},
        },
      );
      expect(reds(selected), hasLength(2));
      expect(reds(selected), contains(1));
    });

    test('a tap finds a line by the width of its feature', () {
      final tile = MvtTile.decode(_roads());
      final style = MapStyle(
        source: _source,
        layers: [
          LineStyle(
            id: 'roads',
            sourceLayer: 'roads',
            color: const ZoomColor(ui.Color(0xFF000000)),
            width: ZoomDouble.expression(
              const Expression.get('lanes') * 2,
              fallback: 1,
            ),
          ),
        ],
      );
      FoundFeature? at(int row, double pixels) => findFeatureAt(
        tile,
        style,
        x: 0.5,
        y: (row + pixels * 8) / 4096,
        zoom: 14,
        pixel: 1 / 512,
      );
      // Three pixels beside: within half the eight pixels of four lanes,
      // beyond half the two pixels of one.
      expect(at(2000, 3)?.feature['class'], 'primary');
      expect(at(1000, 3), isNull);
      expect(at(1000, 0.5)?.feature['class'], 'motorway');
    });

    test('labels are found again by their computed text', () {
      final tile = MvtTile.decode(_places());
      final layer = SymbolStyle(
        id: 'names',
        sourceLayer: 'places',
        text: Expression.fromJson([
          'concat',
          ['get', 'name'],
          '!',
        ]),
      );
      expect(labelTextOf(layer, tile.layers['places']!.features[1]), 'Beta!');
      final found = findLabelFeature(
        tile,
        layer,
        text: 'Beta!',
        x: 2000 / 4096,
        y: 2000 / 4096,
        zoom: 14,
      );
      expect(found?['name'], 'Beta');
    });

    test('styles with expressions go to an isolate and back', () async {
      TileBuildJob job() => TileBuildJob(
        bytes: File(
          'test/fixtures/openmaptiles_14_8802_5373.pbf',
        ).readAsBytesSync(),
        tile: _tile,
        styleZoom: 14,
        style: MapStyle(
          source: _source,
          layers: [
            ExtrusionStyle(
              id: 'buildings',
              sourceLayer: 'building',
              color: ZoomColor.expression(
                Expression.interpolate(const Expression.get('render_height'), [
                  (0, const ui.Color(0xFFDDDDDD)),
                  (60, const ui.Color(0xFFCC3333)),
                ]),
              ),
              heightProperty: 'render_height',
            ),
            LineStyle(
              id: 'roads',
              sourceLayer: 'transportation',
              color: const ZoomColor(ui.Color(0xFF999999)),
              width: ZoomDouble.expression(
                Expression.fromJson([
                  'match',
                  ['get', 'class'],
                  ['motorway', 'trunk', 'primary'],
                  6,
                  ['secondary', 'tertiary'],
                  4,
                  1.5,
                ]),
              ),
            ),
            SymbolStyle(
              id: 'names',
              sourceLayer: 'transportation_name',
              placement: SymbolPlacement.line,
              text: Expression.fromJson([
                'concat',
                ['get', 'name'],
                [
                  'case',
                  ['has', 'ref'],
                  [
                    'concat',
                    ' (',
                    ['get', 'ref'],
                    ')',
                  ],
                  '',
                ],
              ]),
            ),
          ],
        ),
      );
      final here = buildTileMesh(job());
      final there = await buildTileMeshInBackground(job());
      final sliced = await buildTileMeshSliced(job(), slice: Duration.zero);
      for (final other in [there, sliced]) {
        expect(other.flat.widths, here.flat.widths);
        expect(other.extrusion.colors, here.extrusion.colors);
        expect(other.labels.map((l) => l.text), here.labels.map((l) => l.text));
      }
      // Buildings are colored by height: more than one color.
      final colors = <double>{
        for (var v = 0; v < here.extrusion.vertexCount; v++)
          here.extrusion.colors[v * 4 + 1],
      };
      expect(colors.length, greaterThan(3));
      // Roads have widths by class.
      expect(here.flat.widths.toSet(), containsAll([6, 4, 1.5]));
    });
  });
}
