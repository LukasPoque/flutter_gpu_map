import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/style/levels.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

TileId _tileOf(LatLng place, int zoom) {
  final p = WebMercator.project(place);
  final n = 1 << zoom;
  return TileId(zoom, (p.x * n).floor(), (p.y * n).floor());
}

LatLng _inTile(TileId tile, double fx, [double fy = 0.5]) {
  final n = 1 << tile.z;
  return WebMercator.unproject((tile.x + fx) / n, (tile.y + fy) / n);
}

/// Cases found by a review of the rendering, the geometry and the styles.
void main() {
  test(
    'two stops at one progress make a sudden change (ColorStops doc)',
    () async {
      const red = Color(0xFFFF0000), blue = Color(0xFF0000FF);
      final tile = _tileOf(const LatLng(52.5, 13.4), 14);
      final size = WebMercator.tileSizeUnits(14);
      double xAt(double f) => (f - 0.5) * size;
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
            styles: const [
              LineStyle(
                id: 'route',
                color: ZoomColor(Color(0xFF000000)),
                width: ZoomDouble(4),
                gradient: [(0, red), (0.5, red), (0.5, blue), (1, blue)],
              ),
            ],
          ).effectiveStyle,
        ),
      ).flat;
      // The vertices at the sudden change: which color do they carry?
      final atChange = <List<double>>[];
      for (var v = 0; v < flat.vertexCount; v++) {
        final x = flat.positions[v * 3];
        if ((x - xAt(0.5)).abs() < 1) {
          atChange.add([for (var i = 0; i < 4; i++) flat.colors[v * 4 + i]]);
        }
      }
      // With a sudden change, the vertices at 0.5 must carry red on one side
      // and blue on the other; if they all carry blue, the first half fades.
      expect(
        atChange.any((c) => (c[0] - 1).abs() < 1e-3 && c[2].abs() < 1e-3),
        isTrue,
        reason:
            'no red vertex at the change: red fades into blue over the '
            'whole first half',
      );
    },
  );

  test('levelsOf a range with a huge number', () {
    expect(() => levelsOf('99999999999999999999-1'), returnsNormally);
  });

  test('levelsOf "1." ', () {
    expect(levelsOf('1.'), ['1']);
  });

  test(
    'loadDocument keeps the percent-encoding of a GeoJSON address',
    () async {
      final asked = <Uri>[];
      final client = MockClient((request) async {
        asked.add(request.url);
        if (request.url.path.endsWith('style.json')) {
          return http.Response(
            jsonEncode({
              'version': 8,
              'sources': {
                'route': {
                  'type': 'geojson',
                  'data':
                      'https://data.example.com/route.geojson?sig=a%2Bb%26c%3D',
                },
              },
              'layers': [
                {'id': 'r', 'type': 'line', 'source': 'route'},
              ],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'type': 'FeatureCollection', 'features': []}),
          200,
        );
      });
      await MapStyleJson.loadDocument(
        'https://example.com/style.json',
        httpClient: client,
      );
      final geo = asked.firstWhere((u) => u.host == 'data.example.com');
      expect(geo.queryParameters['sig'], 'a+b&c=');
    },
  );

  test(
    'a GeoJSON that fails to load does not put its key in a warning',
    () async {
      final warnings = <String>[];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('style.json')) {
          return http.Response(
            jsonEncode({
              'version': 8,
              'sources': {
                'route': {
                  'type': 'geojson',
                  'data': 'https://data.example.com/route.geojson?key=SECRET',
                },
              },
              'layers': [
                {'id': 'r', 'type': 'line', 'source': 'route'},
              ],
            }),
            200,
          );
        }
        return http.Response('no', 403);
      });
      await MapStyleJson.loadDocument(
        'https://example.com/style.json',
        httpClient: client,
        onWarning: warnings.add,
      );
      expect(warnings.join('\n'), isNot(contains('SECRET')));
    },
  );
}
