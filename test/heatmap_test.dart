import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/heatmap.dart';
import 'package:flutter_test/flutter_test.dart';

// ------------------------------------------------- a small vector tile writer

void _varint(List<int> out, int value) {
  var v = value;
  while (v >= 0x80) {
    out.add((v & 0x7f) | 0x80);
    v >>= 7;
  }
  out.add(v);
}

void _bytesField(List<int> out, int field, List<int> bytes) {
  _varint(out, (field << 3) | 2);
  _varint(out, bytes.length);
  out.addAll(bytes);
}

void _intField(List<int> out, int field, int value) {
  _varint(out, field << 3);
  _varint(out, value);
}

int _zigzag(int n) => (n << 1) ^ (n >> 63);

/// A vector tile with one layer of points, each `(x, y)` in tile units of
/// [extent] with an optional number property `mag`.
Uint8List pointTile(
  List<(int, int, double?)> points, {
  String layer = 'points',
  int extent = 4096,
}) {
  final body = <int>[];
  _bytesField(body, 1, layer.codeUnits);
  final values = <double>[];
  for (final (x, y, mag) in points) {
    final feature = <int>[];
    if (mag != null) {
      var index = values.indexOf(mag);
      if (index < 0) {
        index = values.length;
        values.add(mag);
      }
      final tags = <int>[];
      _varint(tags, 0);
      _varint(tags, index);
      _bytesField(feature, 2, tags);
    }
    _intField(feature, 3, 1); // a point
    final geometry = <int>[];
    _varint(geometry, (1 & 7) | (1 << 3)); // move to, once
    _varint(geometry, _zigzag(x));
    _varint(geometry, _zigzag(y));
    _bytesField(feature, 4, geometry);
    _bytesField(body, 2, feature);
  }
  _bytesField(body, 3, 'mag'.codeUnits);
  for (final value in values) {
    final encoded = <int>[];
    _varint(encoded, (3 << 3) | 1); // a double
    encoded.addAll(
      (ByteData(8)..setFloat64(0, value, Endian.little)).buffer.asUint8List(),
    );
    _bytesField(body, 4, encoded);
  }
  _intField(body, 5, extent);
  _intField(body, 15, 2);
  final tile = <int>[];
  _bytesField(tile, 3, body);
  return Uint8List.fromList(tile);
}

/// The nine tiles of a job with [middle] in the middle and [others] by
/// their place (0 north-west ... 8 south-east).
List<Uint8List?> around(
  Uint8List? middle, [
  Map<int, Uint8List> others = const {},
]) => [for (var i = 0; i < 9; i++) i == 4 ? middle : others[i]];

HeatmapJob job(
  List<Uint8List?> tiles, {
  double radius = 32,
  double intensity = 1,
  double opacity = 1,
  double weight = 1,
  String? weightProperty,
  List<(double, double)>? weightStops,
  Filter? filter,
  List<(double, Color)> colors = HeatmapLayer.defaultColors,
}) => HeatmapJob(
  tiles: tiles,
  sourceLayer: 'points',
  filter: filter,
  radius: radius,
  intensity: intensity,
  opacity: opacity,
  weight: weight,
  weightProperty: weightProperty,
  weightStops: weightStops,
  ramp: heatmapRamp(colors),
);

void main() {
  const size = 256;
  double at(Float32List density, int x, int y) => density[y * size + x];

  group('heatmapRamp', () {
    test('blends between its stops', () {
      final ramp = heatmapRamp(const [
        (0, Color(0x00000000)),
        (0.5, Color(0xFF0000FF)),
        (1, Color(0xFFFF0000)),
      ]);
      expect(ramp.length, 256 * 4);
      expect(ramp.sublist(0, 4), [0, 0, 0, 0]);
      expect(ramp.sublist(255 * 4), [255, 0, 0, 255]);
      // Three quarters up: halfway between blue and red.
      final i = 191 * 4;
      expect(ramp[i], closeTo(127, 2));
      expect(ramp[i + 2], closeTo(127, 2));
      expect(ramp[i + 3], 255);
      // A quarter up: half transparent blue.
      expect(ramp[64 * 4 + 3], closeTo(128, 2));
    });

    test('holds its first and last color outside the stops', () {
      final ramp = heatmapRamp(const [
        (0.4, Color(0xFF112233)),
        (0.6, Color(0xFF445566)),
      ]);
      expect(ramp.sublist(0, 4), [0x11, 0x22, 0x33, 255]);
      expect(ramp.sublist(255 * 4), [0x44, 0x55, 0x66, 255]);
    });
  });

  group('heatmapDensity', () {
    test('one point is a bell that ends at the radius', () {
      // The middle of the tile; 32 px of 512 are 16 pixels of the picture.
      final density = heatmapDensity(
        job(around(pointTile([(2048, 2048, null)]))),
      )!;
      final peak = at(density, 128, 128);
      expect(peak, closeTo(0.3989, 0.01));
      // The same on all four pixels around the point.
      expect(at(density, 127, 127), closeTo(peak, 1e-6));
      // The point lies between four pixels: 8.5 pixels out instead of 0.5,
      // the bell is down to exp(-4.5 * (8.5² - 0.5²) / 16²) of its peak.
      expect(at(density, 128 + 8, 128) / peak, closeTo(0.282, 0.01));
      expect(at(density, 128, 127 - 8) / peak, closeTo(0.282, 0.01));
      // At the radius it has all but faded, beyond there is nothing.
      expect(at(density, 128 + 15, 128) / peak, lessThan(0.03));
      expect(at(density, 128 + 18, 128), 0);
      expect(at(density, 128, 128 + 18), 0);
      expect(at(density, 10, 10), 0);
      // The same on both sides.
      expect(
        at(density, 128 + 5, 128),
        closeTo(at(density, 127 - 5, 128), 1e-6),
      );
      expect(
        at(density, 128, 128 + 5),
        closeTo(at(density, 128, 127 - 5), 1e-6),
      );
    });

    test('points add up', () {
      final one = heatmapDensity(job(around(pointTile([(2048, 2048, null)]))))!;
      final three = heatmapDensity(
        job(
          around(
            pointTile([
              (2048, 2048, null),
              (2048, 2048, null),
              (2048, 2048, null),
            ]),
          ),
        ),
      )!;
      expect(at(three, 128, 128), closeTo(3 * at(one, 128, 128), 1e-5));
      expect(at(three, 133, 125), closeTo(3 * at(one, 133, 125), 1e-5));
    });

    test('weight, intensity and radius', () {
      final tile = pointTile([(2048, 2048, null)]);
      final plain = at(heatmapDensity(job(around(tile)))!, 128, 128);
      expect(
        at(heatmapDensity(job(around(tile), weight: 2.5))!, 128, 128),
        closeTo(2.5 * plain, 1e-5),
      );
      expect(
        at(heatmapDensity(job(around(tile), intensity: 0.5))!, 128, 128),
        closeTo(0.5 * plain, 1e-5),
      );
      // A wider bell is as high and reaches further.
      final wide = heatmapDensity(job(around(tile), radius: 64))!;
      expect(at(wide, 128, 128), closeTo(plain, 0.01));
      expect(at(wide, 128 + 24, 128), greaterThan(0));
      expect(heatmapDensity(job(around(tile), radius: 0)), isNull);
      expect(heatmapDensity(job(around(tile), weight: 0)), isNull);
    });

    test('a property weighs the points', () {
      final tile = pointTile([
        (1024, 1024, 2),
        (3072, 3072, 6),
        (1024, 3072, null),
      ]);
      final byValue = heatmapDensity(job(around(tile), weightProperty: 'mag'))!;
      final unit = at(
        heatmapDensity(job(around(pointTile([(1024, 1024, null)]))))!,
        64,
        64,
      );
      expect(at(byValue, 64, 64), closeTo(2 * unit, 1e-4));
      expect(at(byValue, 192, 192), closeTo(6 * unit, 1e-4));
      // A point without the property has no weight.
      expect(at(byValue, 64, 192), 0);

      final byStops = heatmapDensity(
        job(
          around(tile),
          weightProperty: 'mag',
          weightStops: const [(0, 0), (4, 1), (8, 3)],
        ),
      )!;
      expect(at(byStops, 64, 64), closeTo(0.5 * unit, 1e-4));
      expect(at(byStops, 192, 192), closeTo(2 * unit, 1e-4));
    });

    test('a filter leaves points out', () {
      final tile = pointTile([(1024, 1024, 2), (3072, 3072, 6)]);
      final density = heatmapDensity(
        job(around(tile), filter: Filter.eq('mag', 6)),
      )!;
      expect(at(density, 64, 64), 0);
      expect(at(density, 192, 192), greaterThan(0));
    });

    test('no points, no heat', () {
      expect(heatmapDensity(job(around(null))), isNull);
      expect(heatmapDensity(job(around(Uint8List(0)))), isNull);
      expect(heatmapDensity(job(around(pointTile(const [])))), isNull);
      expect(
        heatmapDensity(job(around(pointTile([(5, 5, null)], layer: 'other')))),
        isNull,
      );
    });

    test('the heat of a point reaches into the next tile', () {
      // A point 4 units inside the tile to the east.
      final east = pointTile([(4, 2048, null)]);
      final density = heatmapDensity(job(around(null, {5: east})))!;
      expect(at(density, 255, 128), greaterThan(0.3));
      expect(at(density, 255 - 20, 128), 0);
      // The same heat as in the tile of the point itself, mirrored.
      final own = heatmapDensity(job(around(east)))!;
      expect(at(density, 255, 128), closeTo(at(own, 0, 128), 0.02));
      // And from the north-west corner tile into our corner.
      final corner = pointTile([(4090, 4090, null)]);
      final fromCorner = heatmapDensity(job(around(null, {0: corner})))!;
      expect(at(fromCorner, 0, 0), greaterThan(0.3));
      expect(at(fromCorner, 30, 30), 0);
    });

    test('tiles meet without a seam', () {
      // Points on both sides of the border between two tiles.
      final west = pointTile([(4000, 2048, null), (3900, 1900, null)]);
      final east = pointTile([(60, 2100, null)]);
      final left = heatmapDensity(job(around(west, {5: east})))!;
      final right = heatmapDensity(job(around(east, {3: west})))!;
      for (var y = 100; y < 150; y += 5) {
        final a = at(left, 254, y), b = at(left, 255, y);
        final c = at(right, 0, y), d = at(right, 1, y);
        // The step across the border is like the steps beside it.
        final step = (c - b).abs();
        expect(step, lessThan(((b - a).abs() + (d - c).abs()) * 1.5 + 1e-3));
      }
    });

    test('a point in the margin of a tile is its neighbor\'s', () {
      // The same point, once in the margin of the middle tile and once in
      // the tile to the east where it belongs: it must count once.
      final margin = pointTile([(4096 + 40, 2048, null)]);
      final east = pointTile([(40, 2048, null)]);
      expect(heatmapDensity(job(around(margin))), isNull);
      final both = heatmapDensity(job(around(margin, {5: east})))!;
      final alone = heatmapDensity(job(around(null, {5: east})))!;
      expect(at(both, 255, 128), closeTo(at(alone, 255, 128), 1e-6));
    });
  });

  group('buildHeatmapPixels', () {
    test('colors the heat and leaves the rest transparent', () {
      // Enough points in one place for full heat.
      final tile = pointTile([for (var i = 0; i < 4; i++) (2048, 2048, null)]);
      final pixels = buildHeatmapPixels(job(around(tile)))!;
      expect(pixels.length, size * size * 4);
      List<int> pixel(int x, int y) =>
          pixels.sublist((y * size + x) * 4, (y * size + x) * 4 + 4);
      expect(pixel(128, 128), [255, 0, 0, 255]);
      expect(pixel(5, 5), [0, 0, 0, 0]);
      // Further out the heat is lower: no longer red.
      expect(pixel(128 + 11, 128)[0], lessThan(255));
    });

    test('opacity', () {
      final tile = pointTile([for (var i = 0; i < 4; i++) (2048, 2048, null)]);
      final pixels = buildHeatmapPixels(job(around(tile), opacity: 0.5))!;
      expect(pixels[(128 * size + 128) * 4 + 3], 128);
      expect(buildHeatmapPixels(job(around(tile), opacity: 0)), isNull);
    });

    test('nothing to show', () {
      expect(buildHeatmapPixels(job(around(null))), isNull);
    });
  });

  group('HeatmapLayer', () {
    const source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}.pbf');
    final tiles = around(pointTile([(2048, 2048, null)]));

    test('draws from the tiles around each tile, on the vector grid', () {
      const layer = HeatmapLayer(source: source, sourceLayer: 'points');
      expect(layer.neighborhood, 1);
      expect(layer.tileSize, 512);
      expect(layer.tileSource, source);
      expect(layer.opacity, 1);
    });

    test('takes its values at the zoom of the tile', () {
      const layer = HeatmapLayer(
        source: source,
        sourceLayer: 'points',
        radius: ZoomDouble.stops([(4, 10), (8, 50)]),
        intensity: ZoomDouble.stops([(4, 1), (8, 3)]),
        heatOpacity: ZoomDouble.stops([(4, 1), (8, 0)]),
        weight: 2,
        weightProperty: 'mag',
      );
      final job = layer.jobFor(const TileId(6, 1, 1), tiles)!;
      expect(job.radius, closeTo(30, 1e-9));
      expect(job.intensity, closeTo(2, 1e-9));
      expect(job.opacity, closeTo(0.5, 1e-9));
      expect(job.weight, 2);
      expect(job.weightProperty, 'mag');
      expect(job.sourceLayer, 'points');
    });

    test('shows nothing outside its zoom range', () {
      const layer = HeatmapLayer(
        source: source,
        sourceLayer: 'points',
        minZoom: 5,
        maxZoom: 9,
      );
      expect(layer.jobFor(const TileId(3, 0, 0), tiles), isNull);
      expect(layer.jobFor(const TileId(5, 0, 0), tiles), isNotNull);
      expect(layer.jobFor(const TileId(8, 0, 0), tiles), isNotNull);
      expect(layer.jobFor(const TileId(10, 0, 0), tiles), isNull);
    });

    test('its pictures are made again when its look changes', () {
      const a = HeatmapLayer(source: source, sourceLayer: 'points');
      const b = HeatmapLayer(source: source, sourceLayer: 'points');
      const c = HeatmapLayer(
        source: source,
        sourceLayer: 'points',
        radius: ZoomDouble(10),
      );
      const d = HeatmapLayer(
        source: source,
        sourceLayer: 'points',
        colors: [(0, Color(0x00000000)), (1, Color(0xFFFFFFFF))],
      );
      expect(a.pictureKey, b.pictureKey);
      expect(a.pictureKey, isNot(c.pictureKey));
      expect(a.pictureKey, isNot(d.pictureKey));
    });
  });

  group('MapStyleJson', () {
    MapStyleDocument read(
      Map<String, Object?> paint, {
      List<String>? warnings,
    }) => MapStyleJson.parseDocument({
      'version': 8,
      'sources': {
        'quakes': {
          'type': 'vector',
          'tiles': ['https://example.com/{z}/{x}/{y}.pbf'],
        },
      },
      'layers': [
        {
          'id': 'heat',
          'type': 'heatmap',
          'source': 'quakes',
          'source-layer': 'earthquakes',
          'maxzoom': 9,
          'filter': ['>', 'mag', 2],
          'paint': paint,
        },
      ],
    }, onWarning: warnings?.add);

    test('reads a heatmap layer', () {
      final warnings = <String>[];
      final layer =
          read({
                'heatmap-radius': {
                  'stops': [
                    [0, 2],
                    [9, 20],
                  ],
                },
                'heatmap-intensity': 1.5,
                'heatmap-opacity': 0.8,
                'heatmap-weight': [
                  'interpolate',
                  ['linear'],
                  ['get', 'mag'],
                  0,
                  0,
                  6,
                  1,
                ],
                'heatmap-color': [
                  'interpolate',
                  ['linear'],
                  ['heatmap-density'],
                  0,
                  'rgba(33,102,172,0)',
                  0.5,
                  'rgb(253,219,199)',
                  1,
                  'rgb(178,24,43)',
                ],
              }, warnings: warnings).layers.single
              as HeatmapLayer;
      expect(warnings, isEmpty);
      expect(layer.sourceLayer, 'earthquakes');
      expect(layer.source.urlTemplate, 'https://example.com/{z}/{x}/{y}.pbf');
      expect(layer.filter, isNotNull);
      expect(layer.maxZoom, 9);
      expect(layer.radius.at(9), 20);
      expect(layer.intensity.at(3), 1.5);
      expect(layer.heatOpacity.at(3), 0.8);
      expect(layer.weightProperty, 'mag');
      expect(layer.weightStops, [(0.0, 0.0), (6.0, 1.0)]);
      expect(layer.colors, hasLength(3));
      expect(layer.colors.first.$2.a, 0);
      expect(layer.colors.last.$2.toARGB32(), 0xFFB2182B);
    });

    test('the defaults of the format', () {
      final layer = read(const {}).layers.single as HeatmapLayer;
      expect(layer.radius.at(5), 30);
      expect(layer.weight, 1);
      expect(layer.weightProperty, isNull);
      expect(layer.colors, HeatmapLayer.defaultColors);
    });

    test('the other ways to weigh points', () {
      HeatmapLayer weighed(Object weight) =>
          read({'heatmap-weight': weight}).layers.single as HeatmapLayer;
      expect(weighed(0.25).weight, 0.25);
      expect(weighed(['get', 'mag']).weightProperty, 'mag');
      expect(weighed(['get', 'mag']).weightStops, isNull);
      final old = weighed({
        'property': 'mag',
        'stops': [
          [1, 0],
          [5, 2],
        ],
      });
      expect(old.weightProperty, 'mag');
      expect(old.weightStops, [(1.0, 0.0), (5.0, 2.0)]);
    });

    test('what is not understood falls back, with a warning', () {
      final warnings = <String>[];
      final layer =
          read({
                'heatmap-weight': [
                  '*',
                  ['get', 'mag'],
                  2,
                ],
                'heatmap-color': ['get', 'color'],
              }, warnings: warnings).layers.single
              as HeatmapLayer;
      expect(layer.weight, 1);
      expect(layer.weightProperty, isNull);
      expect(layer.colors, HeatmapLayer.defaultColors);
      expect(warnings, hasLength(2));
    });
  });
}
