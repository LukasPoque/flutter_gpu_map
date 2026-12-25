import 'dart:typed_data';

import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/point_geometry.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_reading.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_test/flutter_test.dart';

/// A tile [radius] meters around a place in Berlin.
Tile3D _tile(double radius) {
  final (x, y, z) = Wgs84.toEcef(0.9163, 0.2339, 0);
  return parseTileset({
    'asset': {'version': '1.0'},
    'geometricError': 1,
    'root': {
      'geometricError': 0,
      'boundingVolume': {
        'sphere': [x, y, z, radius],
      },
    },
  }, Uri.parse('https://example.com/tileset.json'))!;
}

void main() {
  test('a point keeps its place and its color', () {
    final frame = TileFrame(_tile(100));
    final packed = PackedPoints.of(
      PointCloud(
        positions: Float32List.fromList([1, 2, 3, -4, 5.5, 6]),
        colors: Uint8List.fromList([255, 0, 7, 255, 1, 254, 255, 0]),
      ),
      frame,
    );
    expect(packed.points, [
      1, 2, 3, 255 * 65536 + 7, //
      -4, 5.5, 6, 65536 + 254 * 256 + 255,
    ]);
    expect(packed.transform, Float32List.fromList(frame.contentToLocalScene()));
  });

  test('every color survives in one 32-bit number', () {
    final one = Float32List(1);
    for (final color in [
      (255, 255, 255),
      (255, 255, 254),
      (254, 0, 1),
      (0, 0, 0),
    ]) {
      one[0] = packedPointColor(color.$1, color.$2, color.$3);
      final number = one[0].toInt();
      expect((number >> 16, number >> 8 & 255, number & 255), color);
    }
  });

  test('points without colors take the one of their cloud', () {
    final packed = PackedPoints.of(
      PointCloud(
        positions: Float32List(6),
        constantColor: const [1, 0.5, -0.2, 1],
      ),
      TileFrame(_tile(100)),
    );
    expect(packed.points[3], 255 * 65536 + 128 * 256);
    expect(packed.points[7], packed.points[3]);
  });

  test('the points of a large tile are put in place one by one', () {
    final tile = _tile(100000);
    final frame = TileFrame(tile);
    final (x, y, z) = Wgs84.toEcef(0.917, 0.235, 30);
    final packed = PackedPoints.of(
      PointCloud(positions: Float32List(3), rtcCenter: [x, y, z]),
      frame,
    );
    expect(tile.isProjected, isTrue);
    expect(packed.transform, isNull);
    final (lx, ly, lz) = Mat4d.transformPoint(
      frame.contentToLocalScene(rtcCenter: [x, y, z]),
      0,
      0,
      0,
    );
    final (px, py, pz) = frame.projection!.project(lx, ly, lz);
    expect(packed.points[0], closeTo(px, 0.01));
    expect(packed.points[1], closeTo(py, 0.01));
    expect(packed.points[2], closeTo(pz, 0.01));
  });

  test('a cloud without points is nothing', () {
    final packed = PackedPoints.of(
      PointCloud(positions: Float32List(0)),
      TileFrame(_tile(100)),
    );
    expect(packed.points, isEmpty);
  });

  test('Flutter GPU takes the vertex layout of the points', () {
    // It refuses attributes that share bytes, and the points are then missing
    // without an error.
    for (final buffer in PointGeometry.layout.buffers) {
      final ends = <int, String>{};
      for (final attribute in buffer.attributes) {
        final from = attribute.offsetInBytes;
        final to = from + attribute.format.bytesPerElement;
        expect(to, lessThanOrEqualTo(buffer.strideInBytes));
        for (var byte = from; byte < to; byte++) {
          expect(ends[byte], isNull, reason: attribute.name);
          ends[byte] = attribute.name;
        }
      }
    }
    expect(PointGeometry.layout.buffers.last.strideInBytes, 16);
  });
}
