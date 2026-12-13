import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/terrain/contours.dart';
import 'package:flutter_gpu_map/src/terrain/elevation_tile.dart';
import 'package:flutter_gpu_map/src/terrain/terrain_grid.dart';
import 'package:flutter_test/flutter_test.dart';

/// A height field of `cells + 1` heights per side from a function of the
/// grid position.
Float32List field(int cells, double Function(double x, double y) height) {
  final side = cells + 1;
  final out = Float32List(side * side);
  for (var j = 0; j < side; j++) {
    for (var i = 0; i < side; i++) {
      out[j * side + i] = height(i.toDouble(), j.toDouble());
    }
  }
  return out;
}

void main() {
  test('level ground has no contour lines', () {
    expect(traceContours(field(8, (_, _) => 420), 8, 100), isEmpty);
  });

  test('a slope gives one straight line per level, each in one piece', () {
    // 0 m in the west to 160 m in the east.
    final lines = traceContours(field(16, (x, _) => x * 10), 16, 50);
    expect(lines.map((l) => l.level), [50, 100, 150]);
    for (final line in lines) {
      expect(line.closed, isFalse);
      // One point per row of the grid, all at the same x.
      expect(line.points.length ~/ 2, 17);
      for (var i = 0; i < line.points.length; i += 2) {
        expect(line.points[i], closeTo(line.level / 10, 1e-3));
      }
      final ys = [
        for (var i = 1; i < line.points.length; i += 2) line.points[i],
      ];
      final sorted = [...ys]..sort();
      expect(ys.first == 0 || ys.first == 16, isTrue);
      expect(ys.first == 0 ? ys : ys.reversed.toList(), sorted);
    }
  });

  test('a hill gives closed rings around its top', () {
    const cells = 32;
    final lines = traceContours(
      field(cells, (x, y) {
        final d = math.sqrt(math.pow(x - 16, 2) + math.pow(y - 16, 2));
        return math.max(0, 1000 - d * 80).toDouble();
      }),
      cells,
      200,
    );
    expect(lines.map((l) => l.level), [200, 400, 600, 800]);
    for (final line in lines) {
      expect(line.closed, isTrue, reason: 'level ${line.level}');
      final radius = (1000 - line.level) / 80;
      for (var i = 0; i < line.points.length; i += 2) {
        final d = math.sqrt(
          math.pow(line.points[i] - 16, 2) +
              math.pow(line.points[i + 1] - 16, 2),
        );
        expect(d, closeTo(radius, 0.35));
      }
    }
  });

  test('a saddle keeps its two lines apart', () {
    // High in the north-west and south-east, low in the other corners.
    final lines = traceContours(Float32List.fromList([100, 0, 0, 100]), 1, 40);
    // Two levels (40 and 80 m), and at each two separate lines that each
    // cut off one high corner.
    expect(lines, hasLength(4));
    for (final level in [40.0, 80.0]) {
      final atLevel = lines.where((l) => l.level == level).toList();
      expect(atLevel, hasLength(2));
      expect(atLevel.every((l) => !l.closed && l.points.length == 4), isTrue);
    }
  });

  test('heights exactly on a level do not break the lines', () {
    final lines = traceContours(field(4, (x, _) => x * 50), 4, 50);
    expect(lines.map((l) => l.level), [50, 100, 150]);
    expect(lines.every((l) => l.points.every((p) => p.isFinite)), isTrue);
  });

  test('the heights of a tile are cut out of its elevation tile', () {
    // A 4 by 4 elevation tile whose height is 100 times the column.
    final dem = ElevationTile(
      4,
      Float32List.fromList([
        for (var y = 0; y < 4; y++)
          for (var x = 0; x < 4; x++) x * 100.0,
      ]),
    );
    const demId = TileId(10, 500, 300);
    // The eastern child tiles see the eastern half.
    final east = sampleHeights(const TileId(11, 1001, 600), 2, demId, dem);
    expect(east.length, 9);
    expect(east[0], closeTo(150, 1e-3));
    expect(east[2], closeTo(300, 1e-3));
    final whole = sampleHeights(demId, 4, demId, dem);
    expect(whole[0], 0);
    expect(whole[4], 300);
  });

  group('contour meshes', () {
    ContourBuildJob job({TerrainGrid? terrain, int majorEvery = 5}) =>
        ContourBuildJob(
          tile: const TileId(13, 4352, 2872),
          heights: field(16, (x, _) => x * 25),
          cells: 16,
          interval: 50,
          majorEvery: majorEvery,
          color: const [0.5, 0.25, 0.1, 0.6],
          majorColor: const [0.4, 0.2, 0.1, 0.9],
          width: 1,
          majorWidth: 2,
          terrain: terrain,
        );

    test('every fifth line is a major line', () {
      final data = buildContourMesh(job());
      expect(data.isEmpty, isFalse);
      expect(data.slopes, isNull);
      final widths = <double>{
        for (var v = 0; v < data.vertexCount; v++) data.widths[v * 2],
      };
      // 50 to 350 m: only 250 m is a multiple of 5 * 50.
      expect(widths, {1.0, 2.0});
      var major = 0;
      for (var v = 0; v < data.vertexCount; v++) {
        if (data.widths[v * 2] == 2) {
          major++;
          expect(data.colors[v * 4 + 3], closeTo(0.9, 1e-6));
        }
      }
      expect(major, greaterThan(0));
      expect(major, lessThan(data.vertexCount ~/ 3));

      final plain = buildContourMesh(job(majorEvery: 0));
      expect(
        {for (var v = 0; v < plain.vertexCount; v++) plain.widths[v * 2]},
        {1.0},
      );
    });

    test('on terrain the lines lie on the ground', () {
      const tile = TileId(13, 4352, 2872);
      final heights = Float32List(9 * 9);
      for (var j = 0; j < 9; j++) {
        for (var i = 0; i < 9; i++) {
          heights[j * 9 + i] = i * 30.0 + j * 7.0;
        }
      }
      final grid = TerrainGrid(tile, 8, heights, isFinal: true);
      final data = buildContourMesh(job(terrain: grid));
      expect(data.slopes, isNotNull);
      expect(data.slopes!.length, data.vertexCount * 2);
      final size = WebMercator.tileSizeUnits(13);
      for (var v = 0; v < data.vertexCount; v += 3) {
        expect(
          data.positions[v * 3 + 1],
          closeTo(
            grid.heightAtLocal(
              data.positions[v * 3],
              data.positions[v * 3 + 2],
              size,
            ),
            0.05,
          ),
        );
      }
    });
  });

  test('intervals shrink as the map zooms in', () {
    expect(contourIntervalFor(8), 500);
    expect(contourIntervalFor(12), 100);
    expect(contourIntervalFor(14), 20);
    for (var z = 5; z < 16; z++) {
      expect(
        contourIntervalFor(z + 1),
        lessThanOrEqualTo(contourIntervalFor(z)),
      );
    }
  });
}
