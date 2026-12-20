import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/labels/label_set.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

void main() {
  group('lines', () {
    // East for 100, then north for 100.
    final path = Float64List.fromList([0, 0, 100, 0, 100, 100]);
    final lengths = lineLengths(path);

    test('lengths and samples', () {
      expect(lengths, [0, 100, 200]);
      expect(sampleLine(path, lengths, 50), (50.0, 0.0, 1.0, 0.0));
      expect(sampleLine(path, lengths, 150), (100.0, 50.0, 0.0, 1.0));
      // Beyond the ends the line goes on straight.
      expect(sampleLine(path, lengths, -20), (-20.0, 0.0, 1.0, 0.0));
      expect(sampleLine(path, lengths, 230), (100.0, 130.0, 0.0, 1.0));
    });

    test('letters follow the bend, at their size on screen', () {
      final offsets = Float32List.fromList([-30, -10, 10, 30]);
      // Anchored at the corner, two scene units per pixel, north up.
      final letters = bendLetters(path, lengths, 100, offsets, 2, 1, 0);
      expect(letters[0], (40.0, 0.0, 1.0, 0.0));
      expect(letters[1], (80.0, 0.0, 1.0, 0.0));
      expect(letters[2], (100.0, 20.0, 0.0, 1.0));
      expect(letters[3], (100.0, 60.0, 0.0, 1.0));

      // Zoomed in by one level the text covers half the ground.
      final closer = bendLetters(path, lengths, 100, offsets, 1, 1, 0);
      expect(closer[0], (70.0, 0.0, 1.0, 0.0));
      expect(closer[3], (100.0, 30.0, 0.0, 1.0));
    });

    test('text turns around rather than read upside down', () {
      final offsets = Float32List.fromList([-30, 30]);
      // The view is turned half around: its right-hand side is the west.
      final letters = bendLetters(path, lengths, 50, offsets, 1, -1, 0);
      // The first letter is now at the far end, and reads westward.
      expect(letters[0], (80.0, 0.0, -1.0, -0.0));
      expect(letters[1], (20.0, 0.0, -1.0, -0.0));
    });
  });

  group('tile labels', () {
    final candidates = buildTileMesh(
      TileBuildJob(
        bytes: fixture('openmaptiles_14_8802_5373.pbf'),
        tile: const TileId(14, 8802, 5373),
        styleZoom: 14,
        style: MapStyles.openFreeMap(),
      ),
    ).labels.where((c) => c.angle != null).toList();

    test('street names carry the line they follow', () {
      expect(candidates, isNotEmpty);
      var bending = 0;
      for (final c in candidates) {
        final path = c.path!;
        expect(path.length, greaterThanOrEqualTo(4));
        final lengths = lineLengths(path);
        final total = lengths.last;
        expect(c.lineLength, closeTo(total, total * 1e-6 + 1e-6));
        expect(c.pathAnchor, greaterThan(0));
        expect(c.pathAnchor, lessThan(total));
        // The anchor is on the path.
        final (x, z, _, _) = sampleLine(path, lengths, c.pathAnchor);
        expect(x, closeTo(c.x, 0.5));
        expect(z, closeTo(c.z, 0.5));
        // No bend is sharp.
        for (var i = 2; i < path.length ~/ 2; i++) {
          final a = math.atan2(
            path[i * 2 - 1] - path[i * 2 - 3],
            path[i * 2 - 2] - path[i * 2 - 4],
          );
          final b = math.atan2(
            path[i * 2 + 1] - path[i * 2 - 1],
            path[i * 2] - path[i * 2 - 2],
          );
          var turn = (b - a).abs();
          if (turn > math.pi) turn = 2 * math.pi - turn;
          // The stretch beyond the text itself may turn more; within reason.
          if (turn > 0.2) bending++;
        }
      }
      expect(bending, greaterThan(0), reason: 'some streets of the tile bend');
    });
  });

  testWidgets('bending text is cut into one strip per letter', (tester) async {
    await tester.runAsync(() async {
      const streets = SymbolStyle(
        id: 'streets',
        sourceLayer: 'transportation_name',
        textProperties: ['name'],
        placement: SymbolPlacement.line,
        haloWidth: ZoomDouble(1),
      );
      const style = MapStyle(
        source: VectorTileSource.xyz('https://example.com/{z}/{x}/{y}'),
        layers: [streets],
      );
      final path = Float64List.fromList([0, 0, 500, 0, 900, 300]);
      final atlas = await buildLabelAtlas(
        [
          LabelCandidate(
            text: 'Lindenallee',
            x: 500,
            z: 0,
            styleIndex: 0,
            rank: 1,
            angle: 0.3,
            lineLength: 1000,
            path: path,
            pathAnchor: 500,
          ),
          // Without a path the label stays in one piece.
          LabelCandidate(
            text: 'Hauptweg',
            x: 0,
            z: 0,
            styleIndex: 0,
            rank: 2,
            angle: 0,
            lineLength: 1000,
          ),
        ],
        style,
        14,
        pixelRatio: 1,
      );
      final bent = atlas!.sprites.firstWhere((s) => s.text == 'Lindenallee');
      final straight = atlas.sprites.firstWhere((s) => s.text == 'Hauptweg');
      expect(straight.strips, isNull);
      expect(straight.path, isNull);

      final strips = bent.strips!;
      expect(bent.path, path);
      expect(bent.pathAnchor, 500);
      // Roughly one strip per letter; they cover the quad without gaps.
      expect(strips.length ~/ 2, inInclusiveRange(6, 11));
      expect(strips.first, 0);
      expect(strips.last, bent.width);
      for (var i = 2; i < strips.length; i += 2) {
        expect(strips[i], strips[i - 1]);
        expect(strips[i + 1], greaterThan(strips[i]));
      }
    });
  });
}
