import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/data/data_tiles.dart';
import 'package:flutter_gpu_map/src/data/geodesy.dart';
import 'package:flutter_gpu_map/src/geometry/buffers.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart';
import 'package:flutter_gpu_map/src/geometry/line_mesher.dart';
import 'package:flutter_gpu_map/src/geometry/line_progress.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_gpu_map/src/style/line_trims.dart';
import 'package:flutter_gpu_map/src/style/style_layer.dart'
    show sameLayersButTrims;
import 'package:flutter_gpu_map/src/terrain/terrain_grid.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The streams a [LineMesher] wrote.
class _Mesh {
  _Mesh() {
    mesher = LineMesher(
      positions: positions,
      extrusions: extrusions,
      widths: widths,
      lineInfo: lineInfo,
      colors: colors,
      indices: indices,
      beside: beside,
    );
  }

  final positions = FloatBuffer(64);
  final extrusions = FloatBuffer(64);
  final widths = FloatBuffer(64);
  final lineInfo = FloatBuffer(64);
  final colors = FloatBuffer(64);
  final beside = FloatBuffer(64);
  final indices = IndexBuffer(64);
  late final LineMesher mesher;

  int get vertexCount => positions.length ~/ 3;

  /// The vertices at the point ([x], [z]).
  Iterable<int> at(double x, double z) => [
    for (var v = 0; v < vertexCount; v++)
      if ((positions[v * 3] - x).abs() < 1e-6 &&
          (positions[v * 3 + 2] - z).abs() < 1e-6)
        v,
  ];

  (double, double) besideOf(int v) => (beside[v * 2], beside[v * 2 + 1]);
}

Float64List _points(List<double> values) => Float64List.fromList(values);

Int32List _ints(List<int> values) => Int32List.fromList(values);

/// A vector tile with one layer, `roads`, of [features].
Uint8List _tile(List<TileFeature> features) =>
    encodeVectorTile(features, layer: 'roads')!;

/// A line from the west to the east through the middle of a tile.
final _eastward = TileFeature(GeometryType.lineString, [
  _ints([512, 2048, 3584, 2048]),
]);

/// A small square in the north-west corner of a tile.
final _square = TileFeature(GeometryType.polygon, [
  _ints([0, 0, 100, 0, 100, 100, 0, 100]),
]);

const _id = TileId(14, 8802, 5373);

TileMeshData _build(
  List<StyleLayer> layers,
  List<TileFeature> features, {
  TerrainGrid? terrain,
  int styleZoom = 14,
}) => buildTileMesh(
  TileBuildJob(
    bytes: _tile(features),
    tile: _id,
    styleZoom: styleZoom,
    style: MapStyle(
      source: const VectorTileSource.xyz('https://example.com/{z}/{x}/{y}'),
      layers: layers,
    ),
    terrain: terrain,
  ),
);

/// The tile of [zoom] that holds [place].
TileId _tileOf(LatLng place, int zoom) {
  final p = WebMercator.project(place);
  final n = 1 << zoom;
  return TileId(zoom, (p.x * n).floor(), (p.y * n).floor());
}

/// The place [fx] of the way from the west to the east edge of [tile], on
/// the parallel [fy] of the way from its north to its south edge.
LatLng _inTile(TileId tile, double fx, [double fy = 0.5]) {
  final n = 1 << tile.z;
  return WebMercator.unproject((tile.x + fx) / n, (tile.y + fy) / n);
}

/// The linear color of [color], as the vertex streams hold it.
List<double> _linear(Color color) {
  double channel(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  return [channel(color.r), channel(color.g), channel(color.b), color.a];
}

/// The color of vertex [v] of [flat].
List<double> _colorOf(FlatMeshData flat, int v) => [
  for (var i = 0; i < 4; i++) flat.colors[v * 4 + i],
];

Matcher _closeToColor(List<double> expected) => pairwiseCompare(
  expected,
  (double e, double a) => (e - a).abs() < 2e-3,
  'close to',
);

/// The colors of the vertices of [flat] at the scene `x` closest to [x].
List<List<double>> _colorsNear(FlatMeshData flat, double x) {
  var best = double.infinity;
  for (var v = 0; v < flat.vertexCount; v++) {
    final d = (flat.positions[v * 3] - x).abs();
    if (d < best) best = d;
  }
  return [
    for (var v = 0; v < flat.vertexCount; v++)
      if ((flat.positions[v * 3] - x).abs() <= best + 1e-6) _colorOf(flat, v),
  ];
}

/// A style document with a GeoJSON source `route` of one line, and
/// [layers].
Map<String, Object?> _routeDocument(
  List<Map<String, Object?>> layers, {
  bool lineMetrics = true,
  Object? data,
}) => {
  'version': 8,
  'sources': {
    'route': {
      'type': 'geojson',
      'lineMetrics': lineMetrics,
      'data':
          data ??
          {
            'type': 'Feature',
            'properties': {'name': 'Route'},
            'geometry': {
              'type': 'LineString',
              'coordinates': [
                [13.37, 52.51],
                [13.40, 52.52],
              ],
            },
          },
    },
  },
  'layers': layers,
};

/// Whether vertex [v] of [flat] belongs to a stroke.
bool _isStroke(FlatMeshData flat, int v) =>
    flat.widths[v * 2] != 0 || flat.widths[v * 2 + 1] != 0;

void main() {
  group('round corners', () {
    /// A line [width] pixels wide that turns by [degrees] at (100, 0).
    _Mesh turning(double degrees, double width) {
      final a = degrees * math.pi / 180;
      return _Mesh()
        ..mesher.addLine(
          _points([0, 0, 100, 0, 100 + 100 * math.cos(a), 100 * math.sin(a)]),
          closed: false,
          width0: width,
          width1: width,
          r: 0,
          g: 0,
          b: 0,
          a: 1,
          join: LineJoin.round,
        );
    }

    test('a thin line turns with two vertices, as good as round', () {
      for (final degrees in [20.0, -45.0, 70.0]) {
        final mesh = turning(degrees, 2);
        final corner = mesh.at(100, 0).toList();
        expect(corner, hasLength(2), reason: '$degrees');
        for (final v in corner) {
          final reach = math.sqrt(
            math.pow(mesh.extrusions[v * 3], 2) +
                math.pow(mesh.extrusions[v * 3 + 2], 2),
          );
          // Half the width is one pixel.
          expect(reach - 1, inInclusiveRange(0, 0.25));
        }
      }
    });

    test('a sharp turn and a wide line get an arc', () {
      for (final (degrees, width) in [
        (120.0, 2.0),
        (175.0, 2.0),
        (60.0, 12.0),
        (-100.0, 12.0),
        (150.0, 40.0),
      ]) {
        final mesh = turning(degrees, width);
        // The angles of the rim, from vertex to vertex of the wedge.
        final angles = [
          for (final v in mesh.at(100, 0))
            if (mesh.extrusions[v * 3] != 0 || mesh.extrusions[v * 3 + 2] != 0)
              math.atan2(mesh.extrusions[v * 3 + 2], mesh.extrusions[v * 3]),
        ];
        for (final v in mesh.at(100, 0)) {
          final ex = mesh.extrusions[v * 3], ez = mesh.extrusions[v * 3 + 2];
          if (ex == 0 && ez == 0) continue;
          expect(math.sqrt(ex * ex + ez * ez), closeTo(1, 1e-6));
        }
        // On the outside of the turn, no two of them are so far apart that
        // the edge between them leaves the arc by more than a tenth of a
        // pixel (up to a step of 30 degrees).
        final turn = degrees * math.pi / 180;
        final from = degrees > 0 ? -math.pi / 2 : math.pi / 2;
        final along = [
          for (final angle in angles)
            ((angle - from) * turn.sign) % (2 * math.pi),
        ]..sort();
        final outside = [
          for (final a in along)
            if (a <= turn.abs() + 1e-6) a,
        ];
        expect(outside.first, closeTo(0, 1e-6));
        expect(outside.last, closeTo(turn.abs(), 1e-6));
        for (var i = 1; i < outside.length; i++) {
          final step = outside[i] - outside[i - 1];
          final gap = width / 2 * (1 - math.cos(step / 2));
          expect(
            gap < 0.1 + 1e-6 || step <= math.pi / 6 + 1e-6,
            isTrue,
            reason: '$degrees degrees, $width wide: a step of $step',
          );
        }
      }
    });
  });

  group('LineMesher', () {
    test('dashes are packed into one number and read back', () {
      for (final (dash, gap) in const [(2.0, 1.5), (0.5, 0.25), (12.0, 3.0)]) {
        final (d, g) = unpackDash(packDash(dash, gap));
        expect(d, closeTo(dash, 1 / 64));
        expect(g, closeTo(gap, 1 / 64));
      }
      // A solid line is 0.
      expect(packDash(0, 0), 0);
      final mesh = _Mesh();
      mesh.mesher.addLine(
        _points([0, 0, 10, 0]),
        closed: false,
        width0: 2,
        width1: 2,
        r: 1,
        g: 0,
        b: 0,
        a: 1,
        dash: 2,
        gap: 1.5,
      );
      for (var v = 0; v < mesh.vertexCount; v++) {
        expect(unpackDash(mesh.lineInfo[v * 4 + 1]), (2, 1.5));
      }
    });

    test('a line with an offset carries the direction it moves in', () {
      expect(unpackOffsets(packOffsets(3, -6.5)), (3, -6.5));
      expect(unpackOffsets(packOffsets(0, 0)), (0, 0));
      expect(packOffsets(0, 0), isNot(0), reason: '0 is no offset');
      for (final join in LineJoin.values) {
        final mesh = _Mesh();
        // East, then north.
        mesh.mesher.addLine(
          _points([0, 0, 10, 0, 10, 10]),
          closed: false,
          width0: 2,
          width1: 2,
          r: 1,
          g: 0,
          b: 0,
          a: 1,
          join: join,
          offset0: 3,
          offset1: 6,
        );
        for (var v = 0; v < mesh.vertexCount; v++) {
          expect(unpackOffsets(mesh.lineInfo[v * 4 + 2]), (3, 6));
        }
        // Right of a line going east is south, right of one going north is
        // east; at the corner the offset line turns where both meet.
        for (final v in mesh.at(0, 0)) {
          expect(mesh.besideOf(v), (0, -1));
        }
        expect(mesh.at(10, 0), isNotEmpty);
        for (final v in mesh.at(10, 0)) {
          expect(mesh.besideOf(v).$1, closeTo(1, 1e-9), reason: '$join');
          expect(mesh.besideOf(v).$2, closeTo(-1, 1e-9), reason: '$join');
        }
        for (final v in mesh.at(10, 10)) {
          expect(mesh.besideOf(v), (1, 0));
        }
      }
    });

    test('a line without an offset is not moved', () {
      final mesh = _Mesh();
      mesh.mesher.addLine(
        _points([0, 0, 10, 0, 10, 10]),
        closed: false,
        width0: 2,
        width1: 2,
        r: 1,
        g: 0,
        b: 0,
        a: 1,
      );
      for (var v = 0; v < mesh.vertexCount; v++) {
        expect(mesh.lineInfo[v * 4 + 2], 0);
        expect(mesh.besideOf(v), (0, 0));
      }
    });

    test('the offset of a sharp turn stays near the line', () {
      final mesh = _Mesh();
      // East, then back almost the same way.
      mesh.mesher.addLine(
        _points([0, 0, 10, 0, 0, 1]),
        closed: false,
        width0: 2,
        width1: 2,
        r: 1,
        g: 0,
        b: 0,
        a: 1,
        offset0: 4,
        offset1: 4,
      );
      for (final v in mesh.at(10, 0)) {
        final (x, z) = mesh.besideOf(v);
        expect(math.sqrt(x * x + z * z), lessThanOrEqualTo(3 + 1e-6));
      }
    });

    test('offsetLine moves a line sideways, corners included', () {
      final moved = offsetLine(_points([0, 0, 10, 0, 10, 10]), 1);
      expect(moved, [0, -1, 11, -1, 11, 10]);
      final left = offsetLine(_points([0, 0, 10, 0]), -2);
      expect(left, [0, 2, 10, 2]);
      // A ring turns at every corner.
      final ring = offsetLine(
        _points([0, 0, 10, 0, 10, 10, 0, 10]),
        1,
        closed: true,
      );
      expect(ring, [-1, -1, 11, -1, 11, 11, -1, 11]);
    });

    test('colors given per point go to the vertices of that point', () {
      final mesh = _Mesh();
      mesh.mesher.addLine(
        // The repeated point is dropped together with its color.
        _points([0, 0, 0, 0, 10, 0, 20, 0]),
        closed: false,
        width0: 2,
        width1: 2,
        r: 0,
        g: 0,
        b: 0,
        a: 1,
        cap: LineCap.round,
        pointColors: Float32List.fromList([
          1, 0, 0, 1, //
          1, 0, 0, 1, //
          0, 1, 0, 0.5, //
          0, 0, 1, 1, //
        ]),
      );
      List<double> colorOf(int v) => [
        for (var i = 0; i < 4; i++) mesh.colors[v * 4 + i],
      ];
      for (final v in mesh.at(0, 0)) {
        expect(colorOf(v), [1, 0, 0, 1]);
      }
      for (final v in mesh.at(10, 0)) {
        expect(colorOf(v), [0, 1, 0, 0.5]);
      }
      for (final v in mesh.at(20, 0)) {
        expect(colorOf(v), [0, 0, 1, 1]);
      }
    });

    test('a trimmed line carries its slot and its progress', () {
      expect(unpackTrim(packTrim(3, 0.25)), (3, 0.25));
      expect(unpackTrim(packTrim(0, 1)), (0, 1));
      expect(unpackTrim(0), (-1, 0), reason: '0 is not trimmed');
      final mesh = _Mesh();
      mesh.mesher.addLine(
        _points([0, 0, 10, 0, 20, 0]),
        closed: false,
        width0: 2,
        width1: 2,
        r: 1,
        g: 0,
        b: 0,
        a: 1,
        progress: _points([0.2, 0.3, 0.4]),
        trimSlot: 5,
      );
      for (final (x, p) in const [(0.0, 0.2), (10.0, 0.3), (20.0, 0.4)]) {
        for (final v in mesh.at(x, 0)) {
          final (slot, progress) = unpackTrim(mesh.lineInfo[v * 4 + 3]);
          expect(slot, 5);
          expect(progress, closeTo(p, 1e-6));
        }
      }
      // Without a slot nothing is trimmed.
      final plain = _Mesh();
      plain.mesher.addLine(
        _points([0, 0, 10, 0]),
        closed: false,
        width0: 2,
        width1: 2,
        r: 1,
        g: 0,
        b: 0,
        a: 1,
        progress: _points([0, 1]),
      );
      for (var v = 0; v < plain.vertexCount; v++) {
        expect(plain.lineInfo[v * 4 + 3], 0);
      }
    });

    test('a patterned line carries its picture instead of a color', () {
      final mesh = _Mesh();
      mesh.mesher.addLine(
        _points([0, 0, 10, 0, 10, 10]),
        closed: false,
        width0: 6,
        width1: 6,
        r: 1,
        g: 1,
        b: 1,
        a: 0.75,
        join: LineJoin.round,
        pattern: (u: 0.125, v: 0.25, du: 0.5, dv: 0.0625),
      );
      for (var v = 0; v < mesh.vertexCount; v++) {
        // The side of the line, moved past those of fills and strokes.
        expect([3.0, 4.0, 5.0], contains(mesh.extrusions[v * 3 + 1]));
        expect(
          [for (var i = 0; i < 4; i++) mesh.colors[v * 4 + i]],
          [0.125, 0.25, 0.5, 0.0625],
        );
        expect(mesh.lineInfo[v * 4 + 1], 0.75, reason: 'the opacity');
      }
    });
  });

  group('Offsets', () {
    const road = LineStyle(
      id: 'road',
      sourceLayer: 'roads',
      color: ZoomColor(Color(0xFF3366FF)),
      width: ZoomDouble(4),
      offset: ZoomDouble.stops([(14, 3), (15, 6)]),
    );

    test('are part of the value of a line style', () {
      expect(road, road);
      expect(
        road,
        isNot(
          const LineStyle(
            id: 'road',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF3366FF)),
            width: ZoomDouble(4),
          ),
        ),
      );
    });

    test('a line is meshed with the way it moves and how far', () {
      final flat = _build(
        const [
          FillStyle(
            id: 'square',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF00FF00)),
          ),
          // Lines only, not the outline of the square.
          LineStyle(
            id: 'road',
            sourceLayer: 'roads',
            filter: Filter.geometry(GeometryType.lineString),
            color: ZoomColor(Color(0xFF3366FF)),
            width: ZoomDouble(4),
            offset: ZoomDouble.stops([(14, 3), (15, 6)]),
          ),
        ],
        [_eastward, _square],
      ).flat;
      expect(flat.slopes, isNotNull);
      expect(flat.slopes!.length, flat.vertexCount * 2);
      var strokes = 0;
      for (var v = 0; v < flat.vertexCount; v++) {
        final beside = (flat.slopes![v * 2], flat.slopes![v * 2 + 1]);
        if (_isStroke(flat, v)) {
          strokes++;
          // Right of a line going east is south.
          expect(beside, (0, -1));
          expect(unpackOffsets(flat.lineInfo[v * 4 + 2]), (3, 6));
        } else {
          expect(beside, (0, 0));
          expect(flat.lineInfo[v * 4 + 2], 0);
        }
      }
      expect(strokes, greaterThan(0));
    });

    test('a flat map without offsets needs no directions', () {
      final flat = _build(
        const [
          LineStyle(
            id: 'road',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF3366FF)),
          ),
        ],
        [_eastward],
      ).flat;
      expect(flat.isEmpty, isFalse);
      expect(flat.slopes, isNull);
    });

    test('on terrain a line lies on the ground where it is drawn', () {
      // Rising toward the east and the south.
      const cells = 8;
      final heights = Float32List((cells + 1) * (cells + 1));
      for (var j = 0; j <= cells; j++) {
        for (var i = 0; i <= cells; i++) {
          heights[j * (cells + 1) + i] = 40.0 * i + 90.0 * j;
        }
      }
      final grid = TerrainGrid(_id, cells, heights, isFinal: true);
      final flat = _build(const [road], [_eastward], terrain: grid).flat;
      final size = WebMercator.tileSizeUnits(14);
      final unitsPerPixel = WebMercator.unitsPerPixel(14);
      expect(flat.slopes!.length, flat.vertexCount * 2);
      for (var v = 0; v < flat.vertexCount; v++) {
        final mx = flat.slopes![v * 2], mz = flat.slopes![v * 2 + 1];
        expect((mx, mz), (0, -1), reason: 'the direction, not a slope');
        // Where the vertex is drawn at the style zoom.
        final reach = math.max(0.5 * flat.widths[v * 2], 0.5) + 1;
        final x =
            flat.positions[v * 3] +
            (flat.extrusions[v * 3] * reach + mx * 3) * unitsPerPixel;
        final z =
            flat.positions[v * 3 + 2] +
            (flat.extrusions[v * 3 + 2] * reach + mz * 3) * unitsPerPixel;
        expect(
          flat.positions[v * 3 + 1],
          closeTo(grid.heightAtLocal(x, z, size), 0.05),
        );
      }
    });

    test('on terrain an offset that starts at 0 keeps its direction', () {
      final grid = TerrainGrid(
        _id,
        2,
        Float32List.fromList([0, 50, 100, 30, 80, 130, 60, 110, 160]),
        isFinal: true,
      );
      final flat = _build(
        const [
          LineStyle(
            id: 'road',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF3366FF)),
            width: ZoomDouble(4),
            offset: ZoomDouble.stops([(14, 0), (15, 6)]),
          ),
        ],
        [_eastward],
        terrain: grid,
      ).flat;
      expect(flat.isEmpty, isFalse);
      for (var v = 0; v < flat.vertexCount; v++) {
        expect(unpackOffsets(flat.lineInfo[v * 4 + 2]), (0, 6));
        expect((flat.slopes![v * 2], flat.slopes![v * 2 + 1]), (0, -1));
      }
    });

    test('are read from style documents', () {
      final style = MapStyleJson.parse({
        'version': 8,
        'sources': {
          'omt': {'type': 'vector', 'url': 'https://tiles.example.com/planet'},
        },
        'layers': [
          {
            'id': 'lane',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'transportation',
            'paint': {
              'line-offset': [
                'interpolate',
                ['linear'],
                ['zoom'],
                10,
                1,
                16,
                7,
              ],
            },
          },
          {
            'id': 'plain',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'transportation',
            'paint': {'line-offset': -2},
          },
        ],
      });
      final lane = style.layers[0] as LineStyle;
      expect(lane.offset.at(13), closeTo(4, 1e-9));
      expect((style.layers[1] as LineStyle).offset.at(5), -2);
    });

    test('a tap finds the line where it is drawn', () {
      final tile = MvtTile.decode(_tile([_eastward]));
      const wide = LineStyle(
        id: 'road',
        sourceLayer: 'roads',
        color: ZoomColor(Color(0xFF3366FF)),
        width: ZoomDouble(4),
        offset: ZoomDouble(40),
      );
      // A logical pixel is a 512th of the tile at its own zoom.
      const pixel = 1 / 512;
      FoundFeature? at(double y) => findFeatureAt(
        tile,
        MapStyle(source: const VectorTileSource.xyz(''), layers: const [wide]),
        x: 0.5,
        y: y,
        zoom: 14,
        pixel: pixel,
      );
      // 40 pixels to the right of a line going east is south: further
      // down the tile.
      expect(at(0.5 + 40 * pixel), isNotNull);
      expect(at(0.5), isNull);
      expect(at(0.5 - 40 * pixel), isNull);
    });

    test('a polyline of the app can be moved aside', () {
      final layer = PolylineLayer(
        polylines: const [
          MapPolyline(
            points: [LatLng(52.5, 13.3), LatLng(52.5, 13.4)],
            width: 4,
            borderWidth: 1,
            offset: 6,
          ),
        ],
      );
      final styles = layer.effectiveStyle.layers.cast<LineStyle>();
      expect(styles, hasLength(2));
      for (final style in styles) {
        expect(style.offset.at(10), 6);
      }
      expect(
        const MapPolyline(points: [], offset: 6),
        isNot(const MapPolyline(points: [], offset: 5)),
      );
    });
  });

  group('Patterns', () {
    const arrows = LineStyle(
      id: 'arrows',
      sourceLayer: 'roads',
      color: ZoomColor(Color(0xFF000000)),
      width: ZoomDouble(8),
      opacity: ZoomDouble(0.5),
      pattern: 'arrow',
      // A pattern leaves out the dashes.
      dash: [2, 1],
    );

    TileMeshData build(LineStyle style, {bool withImage = true}) =>
        buildTileMesh(
          TileBuildJob(
            bytes: _tile([_eastward]),
            tile: _id,
            styleZoom: 14,
            style: MapStyle(
              source: const VectorTileSource.xyz(''),
              layers: [style],
            ),
            sprites: {
              if (withImage)
                'arrow': const SpriteImage(x: 10, y: 20, width: 33, height: 17),
            },
            spriteWidth: 128,
            spriteHeight: 64,
          ),
        );

    test('are part of the value of a line style', () {
      expect(arrows, arrows);
      expect(
        arrows,
        isNot(
          const LineStyle(
            id: 'arrows',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF000000)),
            width: ZoomDouble(8),
            opacity: ZoomDouble(0.5),
            dash: [2, 1],
          ),
        ),
      );
    });

    test('a patterned line carries the picture of its sprite', () {
      final flat = build(arrows).flat;
      expect(flat.isEmpty, isFalse);
      for (var v = 0; v < flat.vertexCount; v++) {
        expect([3.0, 4.0, 5.0], contains(flat.extrusions[v * 3 + 1]));
        // Half a pixel inside the picture, as fill patterns are.
        expect(flat.colors[v * 4], closeTo(10.5 / 128, 1e-6));
        expect(flat.colors[v * 4 + 1], closeTo(20.5 / 64, 1e-6));
        expect(flat.colors[v * 4 + 2], closeTo(32 / 128, 1e-6));
        expect(flat.colors[v * 4 + 3], closeTo(16 / 64, 1e-6));
        expect(flat.lineInfo[v * 4 + 1], 0.5, reason: 'the opacity');
        expect(flat.widths[v * 2], 8);
      }
    });

    test('nothing is drawn while the picture is missing', () {
      expect(build(arrows, withImage: false).flat.isEmpty, isTrue);
    });

    test('are read from style documents', () {
      final style = MapStyleJson.parse({
        'version': 8,
        'sources': {
          'omt': {'type': 'vector', 'url': 'https://tiles.example.com/planet'},
        },
        'layers': [
          {
            'id': 'rail',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'transportation',
            'paint': {'line-pattern': 'railway', 'line-width': 6},
          },
        ],
      });
      final rail = style.layers.single as LineStyle;
      expect(rail.pattern, 'railway');
      expect(rail.width.at(12), 6);
    });
  });

  group('Progress along lines of own data', () {
    test('is the share of the length on the ground', () {
      final progress = lineProgressOf(const [
        LatLng(0, 0),
        LatLng(0, 1),
        LatLng(0, 3),
      ])!;
      expect(progress[0], 0);
      expect(progress[1], closeTo(1 / 3, 1e-9));
      expect(progress[2], 1);
      expect(lineProgressOf(const [LatLng(1, 1), LatLng(1, 1)]), isNull);
      expect(lineProgressOf(const [LatLng(1, 1)]), isNull);
    });

    test('tiles say where their piece of a line starts and ends', () async {
      const z = 14;
      final west = _tileOf(const LatLng(52.5, 13.4), z);
      final east = TileId(z, west.x + 1, west.y);
      final data = MapData([
        MapFeature.line([_inTile(west, 0.25), _inTile(east, 0.75)]),
      ]);
      final bytes = {west: await data.tile(west), east: await data.tile(east)};
      // The progress at the edge between the two tiles, from each side.
      double edge(TileId tile, double at) {
        final feature = MvtTile.decode(
          bytes[tile]!,
        ).layers['']!.features.single;
        final path = feature.decodeGeometry().single;
        final start = (feature[lineStartProperty]! as num).toDouble();
        final end = (feature[lineEndProperty]! as num).toDouble();
        final x0 = path.first.toDouble(), x1 = path[path.length - 2];
        return start + (end - start) * (at - x0) / (x1 - x0);
      }

      // Each piece starts or ends in the buffer beyond its tile.
      expect(edge(west, 4096), closeTo(0.5, 1e-3));
      expect(edge(east, 0), closeTo(0.5, 1e-3));
    });

    test('every line of a feature runs from 0 to 1 of its own', () async {
      final tile = _tileOf(const LatLng(52.5, 13.4), 12);
      final data = MapData([
        MapFeature.lines([
          [_inTile(tile, 0.1, 0.3), _inTile(tile, 0.4, 0.3)],
          [_inTile(tile, 0.1, 0.6), _inTile(tile, 0.9, 0.6)],
        ]),
      ]);
      final features = MvtTile.decode(
        (await data.tile(tile))!,
      ).layers['']!.features;
      expect(features, hasLength(2));
      for (final feature in features) {
        expect(feature[lineStartProperty], 0);
        expect(feature[lineEndProperty], 1);
      }
    });

    test(
      'colors of points closer than a unit of the tile are left out',
      () async {
        final tile = _tileOf(const LatLng(52.5, 13.4), 2);
        // A long line with a thousand points within a few meters in its
        // middle, each in another color.
        final points = [
          const LatLng(52.5, 12),
          for (var i = 0; i < 998; i++) LatLng(52.5, 13.4 + i * 1e-6),
          const LatLng(52.5, 15),
        ];
        final data = MapData([
          MapFeature.line(
            points,
            pointColors: [for (var i = 0; i < 1000; i++) Color(0xFF000000 | i)],
          ),
        ]);
        final feature = MvtTile.decode(
          (await data.tile(tile))!,
        ).layers['']!.features.single;
        final stops = decodeColorStops(feature[lineColorsProperty]! as String)!;
        expect(stops.progress.length, lessThan(5));
        expect(stops.progress.first, 0);
        expect(stops.progress.last, 1);
      },
    );

    test('colors given per point travel with the pieces', () {
      const red = Color(0xFFFF0000), blue = Color(0xFF0000FF);
      final code = encodeColorStops([0.25, 0.5], [red, blue]);
      final stops = decodeColorStops(code)!;
      expect(stops.progress, [0.25, 0.5]);
      expect(stops.colorAt(0.25), red);
      expect(stops.colorAt(0.5), blue);
      expect(stops.colorAt(0), red, reason: 'the first before the start');
      expect(stops.colorAt(1), blue, reason: 'the last after the end');
      expect(decodeColorStops('not stops'), isNull);
    });
  });

  group('Gradients', () {
    const red = Color(0xFFFF0000), blue = Color(0xFF0000FF);
    const green = Color(0xFF00FF00);
    const gradient = LineStyle(
      id: 'route',
      color: ZoomColor(Color(0xFF000000)),
      width: ZoomDouble(4),
      gradient: [(0, red), (1, blue)],
    );

    /// The flat mesh of [styles] over [data] on the tile around [tile].
    Future<FlatMeshData> build(
      MapData data,
      TileId tile,
      List<StyleLayer> styles,
    ) async => buildTileMesh(
      TileBuildJob(
        bytes: (await data.tile(tile))!,
        tile: tile,
        styleZoom: tile.z,
        style: DataLayer(data: data, styles: styles).effectiveStyle,
      ),
    ).flat;

    final tile = _tileOf(const LatLng(52.5, 13.4), 14);
    final size = WebMercator.tileSizeUnits(14);
    // Scene x of a place [f] of the way across the tile.
    double xAt(double f) => (f - 0.5) * size;

    test('are part of the value of a line style', () {
      expect(gradient, gradient);
      expect(
        gradient,
        isNot(
          const LineStyle(
            id: 'route',
            color: ZoomColor(Color(0xFF000000)),
            width: ZoomDouble(4),
            gradient: [(0, red), (1, green)],
          ),
        ),
      );
      expect(
        const LineStyle(id: 'a', color: ZoomColor(red), pointColors: true),
        isNot(const LineStyle(id: 'a', color: ZoomColor(red))),
      );
    });

    test('color a line of own data from its start to its end', () async {
      final data = MapData([
        MapFeature.line([_inTile(tile, 0.2), _inTile(tile, 0.8)]),
      ]);
      final flat = await build(data, tile, const [gradient]);
      for (final color in _colorsNear(flat, xAt(0.2))) {
        expect(color, _closeToColor(_linear(red)));
      }
      for (final color in _colorsNear(flat, xAt(0.8))) {
        expect(color, _closeToColor(_linear(blue)));
      }
      // Halfway the colors are mixed as the style has them, not as light.
      for (final color in _colorsNear(flat, xAt(0.5))) {
        expect(
          color,
          _closeToColor(
            _linear(const Color.from(alpha: 1, red: 0.5, green: 0, blue: 0.5)),
          ),
        );
      }
    });

    test('a sudden change of color is where the style puts it', () async {
      final data = MapData([
        MapFeature.line([_inTile(tile, 0.2), _inTile(tile, 0.8)]),
      ]);
      final flat = await build(data, tile, const [
        LineStyle(
          id: 'route',
          color: ZoomColor(Color(0xFF000000)),
          width: ZoomDouble(4),
          gradient: [(0, red), (0.4999, red), (0.5, blue), (1, blue)],
        ),
      ]);
      for (var v = 0; v < flat.vertexCount; v++) {
        final x = flat.positions[v * 3];
        if (x < xAt(0.49)) {
          expect(_colorOf(flat, v), _closeToColor(_linear(red)));
        }
        if (x > xAt(0.51)) {
          expect(_colorOf(flat, v), _closeToColor(_linear(blue)));
        }
      }
    });

    test('colors given per point color the line', () async {
      final data = MapData([
        MapFeature.line(
          [_inTile(tile, 0.2), _inTile(tile, 0.5), _inTile(tile, 0.8)],
          pointColors: const [red, green, blue],
        ),
      ]);
      final flat = await build(data, tile, const [
        LineStyle(
          id: 'track',
          color: ZoomColor(Color(0xFF000000)),
          width: ZoomDouble(4),
          pointColors: true,
        ),
      ]);
      for (final (f, color) in [(0.2, red), (0.5, green), (0.8, blue)]) {
        for (final c in _colorsNear(flat, xAt(f))) {
          expect(c, _closeToColor(_linear(color)));
        }
      }
      // A style that does not ask for them draws its own color.
      final plain = await build(data, tile, const [
        LineStyle(id: 'casing', color: ZoomColor(Color(0xFF000000))),
      ]);
      for (var v = 0; v < plain.vertexCount; v++) {
        expect(_colorOf(plain, v), [0, 0, 0, 1]);
      }
    });

    test('a tap finds a line colored along its length', () {
      final found = findFeatureAt(
        MvtTile.decode(_tile([_eastward])),
        const MapStyle(
          source: VectorTileSource.xyz(''),
          layers: [
            LineStyle(
              id: 'route',
              sourceLayer: 'roads',
              color: ZoomColor(Color(0x00000000)),
              width: ZoomDouble(6),
              gradient: [(0, red), (1, blue)],
            ),
          ],
        ),
        x: 0.5,
        y: 0.5,
        zoom: 14,
        pixel: 1 / 512,
      );
      expect(found, isNotNull);
    });

    test('a line without progress, from a server, keeps its color', () {
      final flat = _build(
        const [
          LineStyle(
            id: 'route',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF000000)),
            gradient: [(0, red), (1, blue)],
          ),
        ],
        [_eastward],
      ).flat;
      expect(flat.isEmpty, isFalse);
      for (var v = 0; v < flat.vertexCount; v++) {
        expect(_colorOf(flat, v), [0, 0, 0, 1]);
      }
    });

    test('are read from GeoJSON sources of style documents', () {
      Map<String, Object?> line(String id, Object? gradient) => {
        'id': id,
        'type': 'line',
        'source': 'route',
        'paint': {'line-gradient': gradient},
      };
      final warnings = <String>[];
      final document = MapStyleJson.parseDocument(
        _routeDocument([
          line('smooth', [
            'interpolate',
            ['linear'],
            ['line-progress'],
            0,
            'blue',
            0.5,
            'royalblue',
            1,
            'red',
          ]),
          line('steps', [
            'step',
            ['line-progress'],
            'red',
            0.5,
            'blue',
          ]),
        ]),
        onWarning: warnings.add,
      );
      expect(warnings, isEmpty);
      final layer = document.layers.single as DataLayer;
      final smooth = layer.styles[0] as LineStyle;
      expect(smooth.gradient, [
        (0, const Color(0xFF0000FF)),
        (0.5, const Color(0xFF4169E1)),
        (1, const Color(0xFFFF0000)),
      ]);
      final steps = (layer.styles[1] as LineStyle).gradient!;
      expect(steps.first, (0, red));
      expect(steps.last.$2, blue);
      expect(steps.last.$1, 1);
      expect(steps.where((s) => s.$1 > 0.499 && s.$1 < 0.5).single.$2, red);
    });

    test('need line metrics, as MapLibre has it', () {
      const gradientPaint = {
        'line-gradient': [
          'interpolate',
          ['linear'],
          ['line-progress'],
          0,
          'blue',
          1,
          'red',
        ],
      };
      // A GeoJSON source without lineMetrics.
      final warnings = <String>[];
      final document = MapStyleJson.parseDocument(
        _routeDocument(const [
          {
            'id': 'route',
            'type': 'line',
            'source': 'route',
            'paint': gradientPaint,
          },
        ], lineMetrics: false),
        onWarning: warnings.add,
      );
      final layer = document.layers.single as DataLayer;
      expect((layer.styles.single as LineStyle).gradient, isNull);
      expect(warnings.single, contains('lineMetrics'));
      // A source of vector tiles.
      warnings.clear();
      final style = MapStyleJson.parse({
        'version': 8,
        'sources': {
          'omt': {'type': 'vector', 'url': 'https://tiles.example.com/planet'},
        },
        'layers': [
          {
            'id': 'road',
            'type': 'line',
            'source': 'omt',
            'source-layer': 'transportation',
            'paint': gradientPaint,
          },
        ],
      }, onWarning: warnings.add);
      expect((style.layers.single as LineStyle).gradient, isNull);
      expect(warnings.single, contains('lineMetrics'));
    });

    test('polylines of the app take gradients and colors per point', () {
      const route = [
        LatLng(52.5, 13.3),
        LatLng(52.5, 13.4),
        LatLng(52.6, 13.4),
      ];
      final layer = PolylineLayer(
        polylines: const [
          MapPolyline(points: route, gradient: [(0, red), (1, blue)]),
          MapPolyline(points: route, pointColors: [red, green, blue]),
        ],
      );
      final styles = layer.effectiveStyle.layers.cast<LineStyle>();
      expect(styles[0].gradient, [(0, red), (1, blue)]);
      expect(styles[1].pointColors, isTrue);
      expect(layer.data.features[1].pointColors, [
        [red, green, blue],
      ]);
      expect(
        const MapPolyline(points: route, pointColors: [red, green, blue]),
        isNot(const MapPolyline(points: route, pointColors: [red, red, blue])),
      );
    });
  });

  group('Trims', () {
    LineStyle route(
      (double, double)? trim, {
      Color color = const Color(0xFF1565C0),
    }) => LineStyle(
      id: 'route',
      color: ZoomColor(color),
      width: const ZoomDouble(5),
      trim: trim,
    );

    test('are part of the value of a line style', () {
      expect(route((0, 0.5)), route((0, 0.5)));
      expect(route((0, 0.5)), isNot(route((0, 0.6))));
      expect(route((0, 0.5)), isNot(route(null)));
    });

    test('trimmed line styles get slots in their order, eight at most', () {
      final layers = [
        route(null),
        for (var i = 0; i < 10; i++) route((0, i / 10)),
        const FillStyle(id: 'area'),
      ];
      final slots = trimSlotsOf(layers);
      expect(slots, [-1, 0, 1, 2, 3, 4, 5, 6, 7, -1, -1, -1]);
      final ranges = trimRangesOf(layers);
      expect(ranges, hasLength(16));
      // Slot s has its start and end at 2s and 2s + 1, column by column.
      for (var s = 0; s < 8; s++) {
        expect(ranges[2 * s], 0);
        expect(ranges[2 * s + 1], closeTo(s / 10, 1e-9));
      }
      // Backwards and out of range, set right.
      expect(trimRangesOf([route((0.8, 0.2))]).sublist(0, 2), [0.2, 0.8]);
      expect(trimRangesOf([route((-1, 3))]).sublist(0, 2), [0, 1]);
    });

    test('styles that differ only in trims keep their tiles', () {
      expect(sameLayersButTrims([route((0, 0.2))], [route((0, 0.7))]), isTrue);
      expect(sameLayersButTrims([route((0, 0.2))], [route(null)]), isFalse);
      expect(
        sameLayersButTrims(
          [route((0, 0.2))],
          [route((0, 0.7), color: const Color(0xFFFF0000))],
        ),
        isFalse,
      );
      expect(
        sameLayersButTrims([route(null)], [route(null), route(null)]),
        isFalse,
      );
      final data = MapData(const []);
      MapStyle style(double end) =>
          DataLayer(data: data, styles: [route((0, end))]).effectiveStyle;
      final before = style(0.2), after = style(0.3);
      expect(identical(before, after), isFalse);
      expect(onlyTrimsDiffer(before, after), isTrue);
      expect(
        onlyTrimsDiffer(
          before,
          DataLayer(
            data: MapData(const []),
            styles: [route((0, 0.3))],
          ).effectiveStyle,
        ),
        isFalse,
        reason: 'other data',
      );
    });

    test('a trimmed line of own data carries its slot and progress', () async {
      final tile = _tileOf(const LatLng(52.5, 13.4), 14);
      final data = MapData([
        MapFeature.line([_inTile(tile, 0.2), _inTile(tile, 0.8)]),
      ]);
      final flat = buildTileMesh(
        TileBuildJob(
          bytes: (await data.tile(tile))!,
          tile: tile,
          styleZoom: 14,
          style: DataLayer(
            data: data,
            styles: [route(null), route((0, 0.5))],
          ).effectiveStyle,
        ),
      ).flat;
      final size = WebMercator.tileSizeUnits(14);
      var trimmed = 0;
      for (var v = 0; v < flat.vertexCount; v++) {
        final code = flat.lineInfo[v * 4 + 3];
        if (code == 0) continue;
        trimmed++;
        final (slot, progress) = unpackTrim(code);
        expect(slot, 0);
        // From 0 at 20 % of the tile to 1 at 80 %.
        final x = flat.positions[v * 3] / size + 0.5;
        expect(progress, closeTo((x - 0.2) / 0.6, 2e-3));
      }
      expect(trimmed, greaterThan(0));
      expect(trimmed, lessThan(flat.vertexCount), reason: 'one untrimmed');
    });

    test('a line from a server is not trimmed', () {
      final flat = _build(
        [
          const LineStyle(
            id: 'road',
            sourceLayer: 'roads',
            color: ZoomColor(Color(0xFF000000)),
            trim: (0, 0.5),
          ),
        ],
        [_eastward],
      ).flat;
      expect(flat.isEmpty, isFalse);
      for (var v = 0; v < flat.vertexCount; v++) {
        expect(flat.lineInfo[v * 4 + 3], 0);
      }
    });

    test('are read from GeoJSON sources of style documents', () {
      final document = MapStyleJson.parseDocument(
        _routeDocument(const [
          {
            'id': 'route',
            'type': 'line',
            'source': 'route',
            'paint': {
              'line-trim-offset': [0, 0.25],
            },
          },
        ]),
      );
      final layer = document.layers.single as DataLayer;
      expect((layer.styles.single as LineStyle).trim, (0, 0.25));
    });

    test('a trim that moves every frame keeps other lines as they are', () {
      const points = [LatLng(52.5, 13.3), LatLng(52.5, 13.4)];
      const other = [LatLng(52.6, 13.3), LatLng(52.6, 13.4)];
      PolylineLayer still() =>
          PolylineLayer(polylines: const [MapPolyline(points: other)]);
      final before = still().data;
      for (var frame = 0; frame < 20; frame++) {
        PolylineLayer(
          polylines: [MapPolyline(points: points, trim: (0, frame / 20))],
        ).effectiveStyle;
        // The other layer is built again every frame, as in an app.
        expect(identical(still().data, before), isTrue, reason: '$frame');
      }
    });

    test('a polyline of the app trims without being cut again', () {
      const points = [LatLng(52.5, 13.3), LatLng(52.5, 13.4)];
      PolylineLayer layer(double travelled) => PolylineLayer(
        polylines: [
          const MapPolyline(points: points, color: Color(0xFF888888)),
          MapPolyline(points: points, borderWidth: 2, trim: (0, travelled)),
        ],
      );
      final first = layer(0.1), second = layer(0.2);
      expect(identical(first.data, second.data), isTrue);
      expect(identical(first.effectiveStyle, second.effectiveStyle), isFalse);
      expect(
        onlyTrimsDiffer(first.effectiveStyle, second.effectiveStyle),
        isTrue,
      );
      // The border and the line of the trimmed one, with its trim.
      final trimmed = second.effectiveStyle.layers.cast<LineStyle>().where(
        (s) => s.trim != null,
      );
      expect(trimmed.map((s) => s.trim), [(0, 0.2), (0, 0.2)]);
      expect(
        MapPolyline(points: points, trim: (0, 0.1)),
        isNot(MapPolyline(points: points, trim: (0, 0.2))),
      );
      // Starting to trim is another style.
      final untrimmed = PolylineLayer(
        polylines: const [
          MapPolyline(points: points, color: Color(0xFF888888)),
          MapPolyline(points: points, borderWidth: 2),
        ],
      );
      expect(
        onlyTrimsDiffer(untrimmed.effectiveStyle, second.effectiveStyle),
        isFalse,
      );
    });
  });

  group('Great circles', () {
    /// The unit vector of [p] from the middle of the Earth.
    List<double> unit(LatLng p) {
      final lat = p.latitude * math.pi / 180, lng = p.longitude * math.pi / 180;
      return [
        math.cos(lat) * math.cos(lng),
        math.cos(lat) * math.sin(lng),
        math.sin(lat),
      ];
    }

    double angle(LatLng a, LatLng b) {
      final u = unit(a), v = unit(b);
      final dot = u[0] * v[0] + u[1] * v[1] + u[2] * v[2];
      return math.acos(dot.clamp(-1.0, 1.0)) * 180 / math.pi;
    }

    const frankfurt = LatLng(50.0379, 8.5622);
    const newYork = LatLng(40.6413, -73.7781);
    const tokyo = LatLng(35.5494, 139.7798);
    const sanFrancisco = LatLng(37.6213, -122.3790);

    test('follow the shortest way on the globe', () {
      final line = greatCircleLine(const [frankfurt, newYork]);
      expect(line.points.first, frankfurt);
      expect(line.points.last, newYork);
      expect(line.original, [0, line.points.length - 1]);
      // Every point lies on the plane through both ends and the middle of
      // the Earth, and the steps are short.
      final a = unit(frankfurt), b = unit(newYork);
      final normal = [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
      ];
      for (var i = 0; i < line.points.length; i++) {
        final p = unit(line.points[i]);
        final off = normal[0] * p[0] + normal[1] * p[1] + normal[2] * p[2];
        expect(off.abs(), lessThan(1e-9));
        if (i > 0) {
          expect(
            angle(line.points[i - 1], line.points[i]),
            lessThanOrEqualTo(greatCircleStep + 1e-9),
          );
        }
      }
      // The way leads north of both ends.
      final north = line.points.map((p) => p.latitude).reduce(math.max);
      expect(north, greaterThan(52));
      // A short line stays as it is.
      final short = greatCircleLine(const [
        LatLng(52.5, 13.3),
        LatLng(52.5, 13.31),
      ]);
      expect(short.points, const [LatLng(52.5, 13.3), LatLng(52.5, 13.31)]);
    });

    test('cross the antimeridian without a jump', () {
      final line = greatCircleLine(const [tokyo, sanFrancisco]);
      for (var i = 1; i < line.points.length; i++) {
        final step = line.points[i].longitude - line.points[i - 1].longitude;
        expect(step.abs(), lessThan(5));
      }
      // San Francisco, a turn further east.
      expect(line.points.last.longitude, closeTo(-122.3790 + 360, 1e-9));
      expect(line.points.last.latitude, closeTo(37.6213, 1e-9));
    });

    test('lines past the antimeridian are drawn on both sides of it', () {
      // From 0.9 to 1.1 of the width of the world: over its east edge.
      final line = ProjectedFeature(GeometryType.lineString, [
        Float64List.fromList([0.9, 0.25, 1.1, 0.25]),
      ], const {});
      final east = sliceFeatures([line], const TileId(1, 1, 0));
      expect(east.single.paths.single, [3277, 2048, 4096 + 128, 2048]);
      // The rest comes in at the west edge of the world.
      final west = sliceFeatures([line], const TileId(1, 0, 0));
      expect(west.single.paths.single, [-128, 2048, 819, 2048]);
    });

    test('features of the app follow great circles when asked', () {
      final plain = ProjectedFeature.of(
        MapFeature.line(const [frankfurt, newYork]),
        0,
      );
      final round = ProjectedFeature.of(
        MapFeature.line(
          const [frankfurt, newYork],
          geodesic: true,
          pointColors: const [Color(0xFFFF0000), Color(0xFF0000FF)],
        ),
        0,
      );
      expect(plain.paths.single, hasLength(4));
      final points = round.paths.single.length ~/ 2;
      expect(points, greaterThan(100));
      // Measured along the way on the ground, from 0 to 1.
      expect(round.progress!.single!.first, 0);
      expect(round.progress!.single!.last, 1);
      // The colors of the ends stay at the ends.
      final colors = round.colors!.single!;
      expect(colors, hasLength(points));
      expect(colors.first, const Color(0xFFFF0000));
      expect(colors.last, const Color(0xFF0000FF));
    });

    test('polylines of the app follow great circles when asked', () {
      const flight = MapPolyline(points: [frankfurt, newYork], geodesic: true);
      final layer = PolylineLayer(polylines: const [flight]);
      expect(layer.data.features.single.geodesic, isTrue);
      expect(flight, isNot(const MapPolyline(points: [frankfurt, newYork])));
    });
  });

  group('GeoJSON sources of style documents', () {
    const line = {'id': 'route', 'type': 'line', 'source': 'route'};

    test('become layers of data of the app', () async {
      final document = MapStyleJson.parseDocument(_routeDocument(const [line]));
      final layer = document.layers.single as DataLayer;
      expect(layer.data.features.single.type, GeometryType.lineString);
      expect(layer.data.features.single.properties['name'], 'Route');
      final style = layer.styles.single as LineStyle;
      expect(style.sourceLayer, '');
      // The tiles of the data have the line, with where it starts and ends.
      final tile = _tileOf(const LatLng(52.515, 13.385), 12);
      final feature = MvtTile.decode(
        (await layer.data.tile(tile))!,
      ).layers['']!.features.single;
      expect(feature[lineStartProperty], 0);
      expect(feature[lineEndProperty], 1);
    });

    test('are downloaded by loadDocument', () async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.path.endsWith('route.geojson')) {
          return http.Response(
            jsonEncode({
              'type': 'LineString',
              'coordinates': [
                [13.37, 52.51],
                [13.40, 52.52],
              ],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode(_routeDocument(const [line], data: 'route.geojson')),
          200,
        );
      });
      final document = await MapStyleJson.loadDocument(
        'https://example.com/styles/route.json',
        httpClient: client,
      );
      expect(
        requests.last,
        Uri.parse('https://example.com/styles/route.geojson'),
      );
      final layer = document.layers.single as DataLayer;
      expect(layer.data.features.single.type, GeometryType.lineString);
    });

    test('a GeoJSON address is not followed by parseDocument', () {
      final warnings = <String>[];
      final document = MapStyleJson.parseDocument(
        _routeDocument(const [line], data: 'https://example.com/route.geojson'),
        onWarning: warnings.add,
      );
      expect(document.layers, isEmpty);
      expect(warnings.single, contains('loadDocument'));
    });
  });
}
