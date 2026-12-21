import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/buffers.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart';
import 'package:flutter_gpu_map/src/geometry/line_mesher.dart';
import 'package:flutter_gpu_map/src/geometry/line_progress.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/labels/label_set.dart';
import 'package:flutter_gpu_map/src/labels/marker_atlas.dart';
import 'package:flutter_gpu_map/src/labels/marker_set.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_test/flutter_test.dart';

const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');
const _black = ZoomColor(Color(0xFF000000));

Int32List _ints(List<int> values) => Int32List.fromList(values);

Uint8List _bytes(List<TileFeature> features) =>
    encodeVectorTile(features, layer: 'data')!;

MvtTile _tile(List<TileFeature> features) => MvtTile.decode(_bytes(features));

MapStyle _style(List<StyleLayer> layers) =>
    MapStyle(source: _source, layers: layers);

TileMeshData _build(List<TileFeature> features, List<StyleLayer> layers) =>
    buildTileMesh(
      TileBuildJob(
        bytes: _bytes(features),
        tile: const TileId(14, 8802, 5373),
        styleZoom: 14,
        style: _style(layers),
      ),
    );

TileFeature _point(int x, int y, Map<String, Object> properties) =>
    TileFeature(GeometryType.point, [
      _ints([x, y]),
    ], properties: properties);

class _AnyCells implements MarkerCells {
  @override
  MarkerCell? iconCell(MarkerIcon icon) =>
      const MarkerCell(0, 0, 0.2, 0.3, 20, 30);

  @override
  MarkerCell? textCell(String text) => const MarkerCell(0.5, 0, 1, 0.2, 50, 20);
}

void main() {
  group('markers on the ground', () {
    const berlin = LatLng(52.52, 13.40), near = LatLng(52.53, 13.41);
    double hill(double x, double z) => 100;

    test('a new marker and one that jumps get their height at once', () {
      final set = MarkerSet()
        ..update(const [MapPin(position: berlin, id: 1)], _AnyCells());
      expect(set.groundNew(hill), isTrue);
      expect(set.heightOf(0), 100);
      expect(set.sprites[0].y, 100);
      expect(set.quads.positions[1], 100);
      expect(set.groundNew((_, _) => 5), isFalse, reason: 'not new any more');
      expect(set.heightOf(0), 100);

      set.update(
        const [MapPin(position: near, id: 1), MapPin(position: berlin, id: 2)],
        _AnyCells(),
        glideSeconds: 0,
      );
      expect(set.groundNew((_, _) => 200), isTrue);
      expect([set.heightOf(0), set.heightOf(1)], [200, 200]);
      expect(set.placementChanged, isTrue);
      expect(set.positionsDirty, isTrue);
    });

    test('markers that only change their look keep their height', () {
      final set = MarkerSet()
        ..update(const [MapPin(position: berlin)], _AnyCells())
        ..groundNew(hill)
        ..update(const [MapPin(position: berlin, label: 'a')], _AnyCells());
      expect(set.groundNew((_, _) => 200), isFalse);
      expect(set.heightOf(0), 100);
    });
  });

  test('the letters of a bent name all read the way that was chosen', () {
    // A street that runs north and bends a little to both sides of it.
    final path = Float64List.fromList([0, 0, 20, 100, 0, 200]);
    final letters = bendLetters(
      path,
      lineLengths(path),
      100,
      Float32List.fromList([-50, 50]),
      1,
      1,
      0,
    );
    // One letter reads to the right of the view, the other to its left.
    expect(letters[0].$3 * letters[1].$3, lessThan(0));
    final quads = LabelQuads(2);
    for (var q = 0; q < 2; q++) {
      quads.write(
        q,
        x: 0,
        y: 7,
        z: 0,
        left: -1,
        right: 1,
        top: 1,
        bottom: -1,
        u0: 0,
        v0: 0,
        u1: 1,
        v1: 1,
        kind: bentLetterKind,
      );
    }
    layLetters(quads, 0, letters, 7);
    for (var q = 0; q < 2; q++) {
      final (x, z, tx, tz) = letters[q];
      expect(quads.corners[q * 12 + 2], LabelQuadKind.ground.index);
      // The material: side = (top.z, -top.x).
      final topX = quads.directions[q * 16],
          topZ = quads.directions[q * 16 + 1];
      expect(topZ, closeTo(tx, 1e-6));
      expect(-topX, closeTo(tz, 1e-6));
      expect(quads.positions[q * 12], closeTo(x, 1e-4));
      expect(quads.positions[q * 12 + 1], 7);
      expect(quads.positions[q * 12 + 2], closeTo(z, 1e-4));
    }
  });

  group('closed outlines', () {
    (FloatBuffer, FloatBuffer, IndexBuffer) outline(
      List<double> ring,
      LineJoin join,
    ) {
      final positions = FloatBuffer(64), extrusions = FloatBuffer(64);
      final indices = IndexBuffer(64);
      LineMesher(
        positions: positions,
        extrusions: extrusions,
        widths: FloatBuffer(64),
        lineInfo: FloatBuffer(64),
        colors: FloatBuffer(64),
        indices: indices,
      ).addLine(
        Float64List.fromList(ring),
        closed: true,
        width0: 2,
        width1: 2,
        r: 0,
        g: 0,
        b: 0,
        a: 1,
        join: join,
      );
      return (positions, extrusions, indices);
    }

    test('every corner of a square is mitered, the first too', () {
      final (positions, extrusions, indices) = outline([
        0, 0, 10, 0, 10, 10, 0, 10, //
      ], LineJoin.miter);
      for (var v = 0; v < positions.length ~/ 3; v++) {
        final ex = extrusions[v * 3], ez = extrusions[v * 3 + 2];
        expect(ex * ex + ez * ez, closeTo(2, 1e-6), reason: 'vertex $v');
      }
      // Four sides of two triangles, no wedge.
      expect(indices.length, 4 * 6);
    });

    test('a first corner that is too sharp is beveled', () {
      final (_, extrusions, _) = outline([
        0, 0, 100, 5, 100, -5, //
      ], LineJoin.miter);
      for (var v = 0; v < extrusions.length ~/ 3; v++) {
        final ex = extrusions[v * 3], ez = extrusions[v * 3 + 2];
        expect(
          math.sqrt(ex * ex + ez * ez),
          lessThanOrEqualTo(LineMesher.miterLimit + 1e-6),
        );
      }
    });
  });

  group('the order of labels', () {
    List<String> order(Map<String, Object?> values, {bool descending = true}) {
      final labels = _build(
        [
          for (final (i, entry) in values.entries.indexed)
            _point(100 + i * 100, 100, {'name': entry.key, 'n': ?entry.value}),
        ],
        [
          SymbolStyle(
            id: 'names',
            sourceLayer: 'data',
            textProperties: const ['name'],
            sortProperty: 'n',
            sortDescending: descending,
          ),
        ],
      ).labels..sort((a, b) => a.rank.compareTo(b.rank));
      return [for (final label in labels) label.text];
    }

    test('features without a value come last, either way', () {
      const values = {'none': null, 'village': 900, 'city': 3000000};
      expect(order(values), ['city', 'village', 'none']);
      expect(order(values, descending: false), ['village', 'city', 'none']);
    });

    test('large values keep their order', () {
      expect(
        order(const {
          'lake': 9500000,
          'russia': 60000000000000,
          'france': 1200000000000,
          'berlin': 2400000000,
          'pond': 100,
        }),
        ['russia', 'france', 'berlin', 'lake', 'pond'],
      );
    });

    test('a later style layer still wins over any value', () {
      final labels = _build(
        [
          _point(100, 100, {'name': 'a', 'n': 1000000000000000}),
        ],
        const [
          SymbolStyle(
            id: 'under',
            sourceLayer: 'data',
            textProperties: ['name'],
            sortProperty: 'n',
            sortDescending: true,
          ),
          SymbolStyle(
            id: 'over',
            sourceLayer: 'data',
            textProperties: ['name'],
            sortProperty: 'n',
          ),
        ],
      ).labels..sort((a, b) => a.rank.compareTo(b.rank));
      expect(labels.first.styleIndex, 1);
    });
  });

  group('sudden changes of color', () {
    final stops = ColorStops.of(const [
      (0, Color(0xFFFF0000)),
      (0.5, Color(0xFFFF0000)),
      (0.5, Color(0xFF0000FF)),
      (1, Color(0xFF0000FF)),
    ]);

    for (final middle in [0.5, 0.5 - 1e-13, 0.5 + 1e-13]) {
      test('stay sudden at a corner of the line at $middle', () {
        final split = splitAt(
          Float64List.fromList([0, 0, 100, 0, 200, 0]),
          Float64List.fromList([0, middle, 1]),
          stops.breaks(),
        );
        final colors = linearColorsAt(stops, split.progress, 1);
        // Red up to a millimeter before the corner, blue from there on.
        for (var i = 0; i < split.progress.length; i++) {
          final x = split.line[i * 2];
          expect(colors[i * 4], x < 100 - 1e-6 ? 1 : 0, reason: 'red at $x');
          expect(colors[i * 4 + 2], x < 100 - 1e-6 ? 0 : 1);
        }
        expect(
          split.line.indexed.where((e) => e.$1.isEven).map((e) => e.$2),
          contains(closeTo(99.999, 1e-6)),
        );
        // No two points so close that the way between them is noise.
        for (var i = 1; i < split.progress.length; i++) {
          expect(split.line[i * 2] - split.line[i * 2 - 2], greaterThan(1e-4));
        }
      });
    }
  });

  group('what a tap finds', () {
    FoundFeature? tap(
      List<TileFeature> features,
      StyleLayer layer, {
      double x = 0.5,
      double y = 0.5,
    }) => findFeatureAt(
      _tile(features),
      _style([layer]),
      x: x,
      y: y,
      zoom: 14,
      pixel: 1 / 512,
      reach: 5 / 512,
    );
    final dot = [
      _point(2048, 2048, const {'a': 1}),
    ];
    final road = [
      TileFeature(GeometryType.lineString, [
        _ints([0, 2048, 4096, 2048]),
      ]),
    ];

    test('no circles that are not drawn', () {
      CircleStyle circle({
        double radius = 5,
        double opacity = 1,
        double stroke = 0,
        ZoomColor strokeColor = _black,
      }) => CircleStyle(
        id: 'c',
        sourceLayer: 'data',
        radius: ZoomDouble(radius),
        opacity: ZoomDouble(opacity),
        strokeWidth: ZoomDouble(stroke),
        strokeColor: strokeColor,
      );
      expect(tap(dot, circle()), isNotNull);
      expect(tap(dot, circle(opacity: 0)), isNull);
      expect(tap(dot, circle(radius: 0)), isNull);
      expect(tap(dot, circle(opacity: 0, stroke: 2)), isNotNull);
      const clear = ZoomColor(Color(0x00000000));
      expect(
        tap(dot, circle(opacity: 0, stroke: 2, strokeColor: clear)),
        isNull,
      );
    });

    test('no lines without a width', () {
      LineStyle line(double width, [double? gap]) => LineStyle(
        id: 'l',
        sourceLayer: 'data',
        color: _black,
        width: ZoomDouble(width),
        gapWidth: gap == null ? null : ZoomDouble(gap),
      );
      expect(tap(road, line(1)), isNotNull);
      expect(tap(road, line(0)), isNull);
      expect(tap(road, line(0, 4)), isNotNull, reason: 'as the mesh has it');
    });

    test('an area finds a line where its offset draws it', () {
      const layer = LineStyle(
        id: 'l',
        sourceLayer: 'data',
        color: _black,
        offset: ZoomDouble(51.2),
      );
      List<FoundFeature> at(double y) => findFeaturesIn(
        _tile(road),
        _style([layer]),
        area: [0.4, y - 0.01, 0.6, y - 0.01, 0.6, y + 0.01, 0.4, y + 0.01],
        zoom: 14,
        pixel: 1 / 512,
      );
      // Eastward, so its right is the south: a tenth of the tile.
      expect(at(0.6), hasLength(1));
      expect(at(0.5), isEmpty);
    });

    test('icons without a text on areas and lines', () {
      final square = TileFeature(
        GeometryType.polygon,
        [
          _ints([1000, 1000, 2000, 1000, 2000, 2000, 1000, 2000]),
        ],
        properties: const {'kind': 'park'},
      );
      const icon = SymbolStyle(id: 's', sourceLayer: 'data', iconImage: 'a');
      const onLine = SymbolStyle(
        id: 's',
        sourceLayer: 'data',
        iconImage: 'a',
        placement: SymbolPlacement.line,
      );
      MvtFeature? find(
        List<TileFeature> features,
        SymbolStyle layer,
        double x,
        double y,
      ) => findLabelFeature(_tile(features), layer, text: '', x: x, y: y);
      const middle = 1500 / 4096;
      expect(find([square], icon, middle, middle)?['kind'], 'park');
      expect(find([square], icon, 0.9, 0.9), isNull);
      expect(find(road, onLine, 0.3, 0.5), isNotNull);
      expect(find(road, onLine, 0.3, 0.6), isNull);
      expect(find(road, icon, 0.3, 0.5), isNull, reason: 'has no label');
    });

    test('of two streets of one name the one under the label', () {
      TileFeature street(int y, int id) => TileFeature(
        GeometryType.lineString,
        [
          _ints([0, y, 4096, y]),
        ],
        properties: {'name': 'Main', 'n': id},
      );
      const names = SymbolStyle(
        id: 's',
        sourceLayer: 'data',
        textProperties: ['name'],
        placement: SymbolPlacement.line,
      );
      final tile = _tile([street(1000, 1), street(3000, 2)]);
      MvtFeature? at(double y) =>
          findLabelFeature(tile, names, text: 'Main', x: 0.5, y: y);
      expect(at(3000 / 4096)?['n'], 2);
      expect(at(1000 / 4096)?['n'], 1);
      expect(at(0.95)?['n'], 1, reason: 'by its text where none is there');
    });
  });

  test('a repeated point does not bend a line with an offset', () {
    final plain = offsetLine(Float64List.fromList([0, 0, 10, 0, 10, 10]), 2);
    expect(
      offsetLine(Float64List.fromList([0, 0, 10, 0, 10, 0, 10, 10]), 2),
      plain,
    );
    expect(
      offsetLine(
        Float64List.fromList([0, 0, 10, 0, 10, 10, 0, 0]),
        2,
        closed: true,
      ),
      offsetLine(Float64List.fromList([0, 0, 10, 0, 10, 10]), 2, closed: true),
    );
  });

  testWidgets('a picture that would be too large keeps the first labels', (
    tester,
  ) async {
    final candidates = [
      for (var i = 0; i < 40; i++)
        LabelCandidate(
          text: 'Label number $i',
          x: 0,
          z: 0,
          styleIndex: 0,
          rank: i.toDouble(),
        ),
    ];
    final atlas = await tester.runAsync(
      () => buildLabelAtlas(
        candidates,
        _style(const [
          SymbolStyle(id: 'names', sourceLayer: 'data', maxWidthEms: 100),
        ]),
        14,
        pixelRatio: 1,
        maxSide: 256,
      ),
    );
    expect(atlas, isNotNull);
    expect(atlas!.width, lessThanOrEqualTo(256));
    expect(atlas.height, lessThanOrEqualTo(256));
    final texts = [for (final sprite in atlas.sprites) sprite.text];
    expect(texts, isNotEmpty);
    expect(texts.length, lessThan(40));
    expect(texts, [for (final c in candidates.take(texts.length)) c.text]);
  });

  testWidgets('one label that is too large does not take the others along', (
    tester,
  ) async {
    final atlas = await tester.runAsync(
      () => buildLabelAtlas(
        [
          LabelCandidate(text: 'x' * 100, x: 0, z: 0, styleIndex: 0, rank: 0),
          LabelCandidate(text: 'Bern', x: 0, z: 0, styleIndex: 0, rank: 1),
        ],
        _style(const [SymbolStyle(id: 'names', sourceLayer: 'data')]),
        14,
        pixelRatio: 1,
        maxSide: 256,
      ),
    );
    expect(atlas?.sprites.map((s) => s.text), ['Bern']);
  });
}
