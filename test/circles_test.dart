import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/buffers.dart';
import 'package:flutter_gpu_map/src/geometry/line_mesher.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');

TileMeshData _build(List<StyleLayer> layers, {int styleZoom = 14}) =>
    buildTileMesh(
      TileBuildJob(
        bytes: fixture('openmaptiles_14_8802_5373.pbf'),
        tile: const TileId(14, 8802, 5373),
        styleZoom: styleZoom,
        style: MapStyle(source: _source, layers: layers),
        buildLabels: false,
      ),
    );

/// The points of the fixture's layer [name] that lie inside the tile.
int _pointsIn(String name, {bool Function(MvtFeature feature)? where}) {
  final layer = MvtTile.decode(
    fixture('openmaptiles_14_8802_5373.pbf'),
  ).layers[name]!;
  var count = 0;
  for (final feature in layer.features) {
    if (where != null && !where(feature)) continue;
    for (final path in feature.decodeGeometry()) {
      for (var i = 0; i + 1 < path.length; i += 2) {
        final x = path[i], y = path[i + 1];
        if (x >= 0 && y >= 0 && x < layer.extent && y < layer.extent) count++;
      }
    }
  }
  return count;
}

void main() {
  group('LineMesher.addCircle', () {
    ({
      FloatBuffer positions,
      FloatBuffer extrusions,
      FloatBuffer widths,
      FloatBuffer colors,
      Uint32List indices,
    })
    circle(double diameter) {
      final positions = FloatBuffer(64), extrusions = FloatBuffer(64);
      final widths = FloatBuffer(64), colors = FloatBuffer(64);
      final indices = IndexBuffer(64);
      LineMesher(
        positions: positions,
        extrusions: extrusions,
        widths: widths,
        lineInfo: FloatBuffer(64),
        colors: colors,
        indices: indices,
      ).addCircle(
        3,
        -7,
        width0: diameter,
        width1: diameter * 2,
        r: 0.1,
        g: 0.2,
        b: 0.3,
        a: 0.4,
      );
      return (
        positions: positions,
        extrusions: extrusions,
        widths: widths,
        colors: colors,
        indices: indices.takeBytes(),
      );
    }

    test('is a fan around its center', () {
      final mesh = circle(8);
      final vertices = mesh.positions.length ~/ 3;
      expect(vertices, 13);
      expect(mesh.indices.length, 12 * 3);
      for (var v = 0; v < vertices; v++) {
        // Every vertex is at the center; the shader pushes the rim out.
        expect(mesh.positions[v * 3], 3);
        expect(mesh.positions[v * 3 + 2], -7);
        final ex = mesh.extrusions[v * 3], ez = mesh.extrusions[v * 3 + 2];
        final side = mesh.extrusions[v * 3 + 1];
        if (v == 0) {
          expect([ex, side, ez], [0, 0, 0]);
        } else {
          expect(math.sqrt(ex * ex + ez * ez), closeTo(1, 1e-6));
          expect(side, 1);
        }
        expect(mesh.widths[v * 2], 8);
        expect(mesh.widths[v * 2 + 1], 16);
        expect(mesh.colors[v * 4 + 3], closeTo(0.4, 1e-6));
      }
      // Every triangle starts at the center, and the rim is closed.
      final rim = <int>{};
      for (var i = 0; i < mesh.indices.length; i += 3) {
        expect(mesh.indices[i], 0);
        rim
          ..add(mesh.indices[i + 1])
          ..add(mesh.indices[i + 2]);
      }
      expect(rim.length, 12);
    });

    test('a large circle has more corners', () {
      expect(circle(40).positions.length ~/ 3, 25);
    });
  });

  group('CircleStyle', () {
    test('draws a circle on every point of the tile', () {
      final points = _pointsIn('poi');
      expect(points, greaterThan(0));
      final mesh = _build(const [CircleStyle(id: 'poi', sourceLayer: 'poi')]);
      expect(mesh.flat.vertexCount, points * 13);
      expect(mesh.flat.indices.length, points * 12 * 3);
    });

    test('an outline is a second, larger circle under the fill', () {
      final points = _pointsIn('poi');
      final mesh = _build(const [
        CircleStyle(
          id: 'poi',
          sourceLayer: 'poi',
          radius: ZoomDouble(4),
          color: ZoomColor(Color(0xFFFF0000)),
          strokeWidth: ZoomDouble(2),
          strokeColor: ZoomColor(Color(0xFF0000FF)),
        ),
      ]);
      final flat = mesh.flat;
      expect(flat.vertexCount, points * 26);
      // First the outline in blue, 12 px across, then the fill in red, 8 px.
      expect(flat.widths[0], 12);
      expect(flat.colors[2], closeTo(1, 1e-6));
      expect(flat.colors[0], closeTo(0, 1e-6));
      expect(flat.widths[13 * 2], 8);
      expect(flat.colors[13 * 4], closeTo(1, 1e-6));
      expect(flat.colors[13 * 4 + 2], closeTo(0, 1e-6));
    });

    test('follows its filter, its zoom range and its opacity', () {
      final parks = _pointsIn('poi', where: (f) => f['class'] == 'park');
      final all = _pointsIn('poi');
      expect(parks, lessThan(all));
      final filtered = _build([
        CircleStyle(
          id: 'parks',
          sourceLayer: 'poi',
          filter: Filter.eq('class', 'park'),
        ),
      ]);
      expect(filtered.flat.vertexCount, parks * 13);

      final hidden = _build(const [
        CircleStyle(id: 'poi', sourceLayer: 'poi', minZoom: 16),
      ]);
      expect(hidden.flat.isEmpty, isTrue);

      final transparent = _build(const [
        CircleStyle(id: 'poi', sourceLayer: 'poi', opacity: ZoomDouble(0)),
      ]);
      expect(transparent.flat.isEmpty, isTrue);

      final missing = _build(const [
        CircleStyle(id: 'none', sourceLayer: 'no-such-layer'),
      ]);
      expect(missing.flat.isEmpty, isTrue);
    });

    test('grows between two zoom levels in the shader', () {
      final mesh = _build(const [
        CircleStyle(
          id: 'poi',
          sourceLayer: 'poi',
          radius: ZoomDouble.stops([(14, 2), (15, 6)]),
        ),
      ]);
      expect(mesh.flat.widths[0], closeTo(4, 1e-6));
      expect(mesh.flat.widths[1], closeTo(12, 1e-6));
    });

    test('draws the corners of lines too', () {
      final mesh = _build([
        CircleStyle(
          id: 'roads',
          sourceLayer: 'transportation',
          filter: Filter.eq('class', 'motorway'),
        ),
      ]);
      expect(
        mesh.flat.vertexCount,
        _pointsIn('transportation', where: (f) => f['class'] == 'motorway') *
            13,
      );
    });
  });

  group('MapStyleJson', () {
    Map<String, Object?> document(Map<String, Object?> paint) => {
      'version': 8,
      'sources': {
        'map': {
          'type': 'vector',
          'tiles': ['https://example.com/{z}/{x}/{y}.pbf'],
        },
      },
      'layers': [
        {
          'id': 'stops',
          'type': 'circle',
          'source': 'map',
          'source-layer': 'poi',
          'minzoom': 12,
          'filter': ['==', 'class', 'bus'],
          'paint': paint,
        },
      ],
    };

    test('reads a circle layer', () {
      final warnings = <String>[];
      final style = MapStyleJson.parse(
        document({
          'circle-radius': {
            'stops': [
              [12, 2],
              [16, 8],
            ],
          },
          'circle-color': '#ff0000',
          'circle-opacity': 0.5,
          'circle-stroke-width': 1.5,
          'circle-stroke-color': '#ffffff',
        }),
        onWarning: warnings.add,
      );
      expect(warnings, isEmpty);
      final circle = style.layers.single as CircleStyle;
      expect(circle.id, 'stops');
      expect(circle.sourceLayer, 'poi');
      expect(circle.minZoom, 12);
      expect(circle.filter, isNotNull);
      expect(circle.radius.at(12), 2);
      expect(circle.radius.at(16), 8);
      expect(circle.color.at(14).toARGB32(), 0xFFFF0000);
      expect(circle.opacity.at(14), 0.5);
      expect(circle.strokeWidth.at(14), 1.5);
      expect(circle.strokeColor.at(14).toARGB32(), 0xFFFFFFFF);
    });

    test('a circle layer without paint has the defaults of the format', () {
      final circle =
          MapStyleJson.parse(document(const {})).layers.single as CircleStyle;
      expect(circle.radius.at(10), 5);
      expect(circle.color.at(10).toARGB32(), 0xFF000000);
      expect(circle.strokeWidth.at(10), 0);
    });

    test('circles that depend on the feature are one layer', () {
      final style = MapStyleJson.parse(
        document({
          'circle-color': [
            'match',
            ['get', 'class'],
            'bus',
            '#ff0000',
            'rail',
            '#0000ff',
            '#000000',
          ],
        }),
      );
      // The color is worked out for each feature.
      final circles = style.layers.single as CircleStyle;
      expect(circles.color.dependsOnFeature, isTrue);
      expect(
        circles.color.expression!.evaluate(properties: {'class': 'rail'}),
        '#0000ff',
      );
    });
  });
}
