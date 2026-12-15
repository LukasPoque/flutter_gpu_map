import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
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

  test('tiles on both sides of an edge of the elevation tiles get the same '
      'heights there', () {
    // Two elevation tiles side by side, rising by 100 per pixel to the east.
    ElevationTile rising(double from) => ElevationTile(
      4,
      Float32List.fromList([
        for (var y = 0; y < 4; y++)
          for (var x = 0; x < 4; x++) from + x * 100.0,
      ]),
    );
    final west = rising(0), east = rising(400);
    const westId = TileId(10, 499, 300), eastId = TileId(10, 500, 300);
    // Two tiles that touch across that edge, away from the other edges.
    const left = TileId(12, 1999, 1201), right = TileId(12, 2000, 1201);

    final leftHeights = sampleHeights(
      left,
      2,
      westId,
      west,
      neighbors: (dx, dy) => dx == 1 && dy == 0 ? east : null,
    );
    final rightHeights = sampleHeights(
      right,
      2,
      eastId,
      east,
      neighbors: (dx, dy) => dx == -1 && dy == 0 ? west : null,
    );
    // The last column of one tile is the first column of the other: the
    // ground halfway between the pixels at 300 and at 400.
    for (var j = 0; j < 3; j++) {
      expect(leftHeights[j * 3 + 2], closeTo(350, 1e-3));
      expect(rightHeights[j * 3], closeTo(350, 1e-3));
    }
    // Alone, a tile ends at the height of its last pixel.
    expect(sampleHeights(left, 2, westId, west)[2], closeTo(300, 1e-3));
  });

  group('heights written on the lines', () {
    // A tile 1000 units wide; a label 60 units long.
    List<LabelCandidate> place(List<double> line, {double spacing = 400}) =>
        placeContourLabels(
          Float64List.fromList(line),
          text: '1200',
          labelWidth: 60,
          tileSize: 1000,
          spacing: spacing,
        );

    test('a long straight line carries its height every so often', () {
      final labels = place([-450, 100, 450, 100]);
      // 900 units, one label about every 400.
      expect(labels, hasLength(2));
      for (final label in labels) {
        expect(label.text, '1200');
        expect(label.z, closeTo(100, 1e-9));
        expect(label.angle, closeTo(0, 1e-9));
        // The text has the stretch of line it lies on, and some to spare.
        expect(label.path, isNotNull);
        expect(label.lineLength, greaterThanOrEqualTo(60));
        expect(label.pathAnchor, greaterThan(0));
        expect(label.pathAnchor, lessThan(label.lineLength));
      }
      expect(labels[0].x, closeTo(-225, 1e-6));
      expect(labels[1].x, closeTo(225, 1e-6));
    });

    test('a line too short for the number carries none', () {
      expect(place([0, 0, 70, 0]), isEmpty);
      expect(place([0, 0]), isEmpty);
    });

    test('text does not go around corners', () {
      // A zigzag with a turn every 20 units: nowhere to read along.
      final zigzag = <double>[
        for (var i = 0; i < 40; i++) ...[
          -400.0 + i * 20,
          i.isEven ? 0.0 : 20.0,
        ],
      ];
      expect(place(zigzag), isEmpty);

      // A hairpin: the label keeps to one of its straight legs.
      final hairpin = place([-300, 0, 0, 0, -300, 10], spacing: 600);
      expect(hairpin, hasLength(1));
      expect(hairpin.single.x, lessThan(-40));
    });

    test('the place beside a bend is taken when the middle will not do', () {
      // A right angle in the middle of the line: the label moves on to
      // the straight part beside it.
      final labels = place([-200, 0, 0, 0, 0, 200], spacing: 1000);
      expect(labels, hasLength(1));
      final label = labels.single;
      final onFirstLeg = label.z.abs() < 1e-6 && label.x < -30;
      final onSecondLeg = label.x.abs() < 1e-6 && label.z > 30;
      expect(onFirstLeg || onSecondLeg, isTrue);
    });

    test('anchors beyond the tile are left to the neighbor', () {
      // The line runs on into the next tile; only labels inside count.
      final labels = place([-450, 0, 1350, 0]);
      expect(labels, isNotEmpty);
      for (final label in labels) {
        expect(label.x, lessThan(500));
      }
      expect(labels.length, lessThan(4));
    });

    test('on terrain a label is as high as the ground under it', () {
      final labels = placeContourLabels(
        Float64List.fromList([-450, 0, 450, 0]),
        text: '1200',
        labelWidth: 60,
        tileSize: 1000,
        spacing: 1000,
        heightAt: (x, z) => 1200 + x.abs(),
      );
      // The highest of the middle and both ends, so that it is not buried.
      expect(labels.single.y, closeTo(1230, 1e-6));
    });

    test('heights are written in whole meters', () {
      expect(contourLabel(1200), '1200');
      expect(contourLabel(50), '50');
      expect(contourLabel(-20), '-20');
      expect(contourLabel(99.6), '100');
    });
  });

  group('contour meshes', () {
    ContourBuildJob job({
      TerrainGrid? terrain,
      int majorEvery = 5,
      double labelSize = 0,
      bool labelAll = false,
    }) => ContourBuildJob(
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
      labelSize: labelSize,
      labelAll: labelAll,
    );

    test('on a close view every line carries its height', () {
      final labels = buildContourMesh(
        job(labelSize: 11, labelAll: true),
      ).labels;
      expect({
        for (final l in labels) l.text,
      }, containsAll(['50', '100', '150', '200', '250', '300', '350']));
      // The major line keeps the first claim on the room.
      final major = labels.where((l) => l.text == '250').map((l) => l.rank);
      final minor = labels.where((l) => l.text != '250').map((l) => l.rank);
      expect(major.reduce(math.max), lessThan(minor.reduce(math.min)));
      // Still none without a font size.
      expect(buildContourMesh(job(labelAll: true)).labels, isEmpty);
    });

    test('major lines carry their height, the others do not', () {
      // Lines every 50 m from 50 to 350 m, running north to south; 250 m
      // is the major one.
      final labels = buildContourMesh(job(labelSize: 11)).labels;
      expect(labels, isNotEmpty);
      expect({for (final l in labels) l.text}, {'250'});
      // Along the line: north-south here.
      for (final label in labels) {
        expect((label.angle!.abs() - math.pi / 2).abs(), lessThan(1e-6));
      }
      // Without major lines every line is labeled.
      final all = buildContourMesh(job(labelSize: 11, majorEvery: 0)).labels;
      expect({
        for (final l in all) l.text,
      }, containsAll(['50', '100', '250', '350']));
      // And without a font size, none.
      expect(buildContourMesh(job()).labels, isEmpty);
    });

    test('every fifth line is a major line', () {
      final data = buildContourMesh(job()).mesh;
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

      final plain = buildContourMesh(job(majorEvery: 0)).mesh;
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
      final data = buildContourMesh(job(terrain: grid)).mesh;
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
    expect(contourIntervalFor(15), 10);
    expect(contourIntervalFor(17), 10);
    for (var z = 5; z < 20; z++) {
      expect(
        contourIntervalFor(z + 1),
        lessThanOrEqualTo(contourIntervalFor(z)),
      );
    }
  });
}
