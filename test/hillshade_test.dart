import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/src/layers/hillshade_layer.dart';
import 'package:flutter_gpu_map/src/terrain/elevation_tile.dart';
import 'package:flutter_gpu_map/src/terrain/hillshade.dart';
import 'package:flutter_test/flutter_test.dart';

/// An 8 by 8 tile whose height is `east * x + south * y` meters.
ElevationTile slope({double east = 0, double south = 0}) {
  const n = 8;
  final heights = Float32List(n * n);
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      heights[y * n + x] = east * x + south * y;
    }
  }
  return ElevationTile(n, heights);
}

/// The pixel in the middle of an 8 by 8 picture, as r, g, b, a.
List<int> middle(Uint8List pixels) {
  const p = (4 * 8 + 4) * 4;
  return pixels.sublist(p, p + 4);
}

void main() {
  const shadow = Color(0xFF102030);
  const highlight = Color(0xFFF0E0D0);

  Uint8List shade(ElevationTile dem, {double light = 270, double boost = 1}) =>
      shadeElevation(
        dem,
        metersPerPixel: 10,
        lightDirection: light,
        exaggeration: boost,
        shadow: shadow,
        highlight: highlight,
      );

  test('level ground stays clear', () {
    final pixels = shade(slope());
    for (var p = 3; p < pixels.length; p += 4) {
      expect(pixels[p], 0);
    }
  });

  test('slopes facing the light are lit, slopes facing away are shaded', () {
    // Rising to the east: the surface faces west.
    final westFacing = slope(east: 5);
    final lit = middle(shade(westFacing, light: 270));
    expect(lit.sublist(0, 3), [0xF0, 0xE0, 0xD0]);
    expect(lit[3], greaterThan(40));

    final dark = middle(shade(westFacing, light: 90));
    expect(dark.sublist(0, 3), [0x10, 0x20, 0x30]);
    expect(dark[3], greaterThan(40));

    // Rising to the south: the surface faces north.
    final northFacing = slope(south: 5);
    expect(middle(shade(northFacing, light: 0)).sublist(0, 3), [
      0xF0,
      0xE0,
      0xD0,
    ]);
    expect(middle(shade(northFacing, light: 180)).sublist(0, 3), [
      0x10,
      0x20,
      0x30,
    ]);
  });

  test('an even slope is shaded evenly up to the edges of the tile', () {
    // At an edge there is no pixel beyond to measure the slope with; the
    // edge must not look flatter for it, or every tile gets a frame.
    for (final dem in [
      slope(east: 5),
      slope(south: 5),
      slope(east: 3, south: 4),
    ]) {
      final pixels = shade(dem, light: 120);
      final inside = middle(pixels);
      expect(inside[3], greaterThan(0));
      for (var p = 0; p < pixels.length; p += 4) {
        expect(pixels.sublist(p, p + 4), inside, reason: 'pixel ${p ~/ 4}');
      }
    }
  });

  test('steeper slopes and exaggeration shade more', () {
    final gentle = middle(shade(slope(east: 2), light: 90))[3];
    final steep = middle(shade(slope(east: 8), light: 90))[3];
    final boosted = middle(shade(slope(east: 2), light: 90, boost: 4))[3];
    expect(steep, greaterThan(gentle));
    expect(boosted, steep);
  });

  test('the alpha of the colors caps the shading', () {
    final pixels = shadeElevation(
      slope(east: 1000),
      metersPerPixel: 1,
      lightDirection: 90,
      shadow: const Color(0x80000000),
    );
    expect(middle(pixels)[3], closeTo(128, 1));
  });

  test('a slope keeps its shade to the edge of the tile', () {
    final pixels = shade(slope(east: 5), light: 90);
    // Edge pixels see half the height difference of inner ones, never the
    // other sign.
    for (var p = 0; p < pixels.length; p += 4) {
      expect(pixels.sublist(p, p + 3), [0x10, 0x20, 0x30]);
    }
  });

  test('distant views get stronger relief', () {
    expect(hillshadeBoost(12), 1);
    expect(hillshadeBoost(16), 1);
    expect(hillshadeBoost(8), greaterThan(hillshadeBoost(10)));
    expect(hillshadeBoost(10), greaterThan(1));
  });
}
