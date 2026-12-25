import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/src/geo/web_mercator.dart';
import 'package:flutter_gpu_map/src/render/background.dart';
import 'package:flutter_gpu_map/src/tiles3d/cutout.dart';
import 'package:flutter_gpu_map/src/tiles3d/mesh_work.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_gpu_map/src/tiles3d/trim.dart';
import 'package:flutter_test/flutter_test.dart';

final _identity = Float64List(16)
  ..[0] = 1
  ..[5] = 1
  ..[10] = 1
  ..[15] = 1;

/// A level square of ground from -[half] to [half], [cells] by [cells], at
/// height [y].
MeshArrays _ground({double half = 50, int cells = 10, double y = 10}) {
  final n = cells + 1;
  final positions = Float32List(n * n * 3);
  final indices = <int>[];
  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final at = (j * n + i) * 3;
      positions[at] = -half + i * 2 * half / cells;
      positions[at + 1] = y;
      positions[at + 2] = -half + j * 2 * half / cells;
      if (i == cells || j == cells) continue;
      final a = j * n + i;
      indices.addAll([a, a + 1, a + n + 1, a, a + n + 1, a + n]);
    }
  }
  return MeshArrays(
    positions: positions,
    indices: Uint32List.fromList(indices),
  );
}

/// A square around ([x], [y]) in normalized Mercator, [half] scene units to
/// each side.
MapCutout _square(double x, double y, double half, {double? floor}) {
  final r = half / WebMercator.worldSize;
  return MapCutout(
    Float64List.fromList([
      x - r, y - r, x + r, y - r, x + r, y + r, x - r, y + r, //
    ]),
    floor: floor == null
        ? null
        : MapCutoutFloor(
            mercatorX: x,
            mercatorY: y,
            east: -half,
            north: -half,
            cell: half / 4,
            columns: 8,
            rows: 8,
            heights: Float32List(64)..fillRange(0, 64, floor),
            lowest: floor,
          ),
  );
}

double _heightAt(MeshArrays mesh, double x, double z, double reach) {
  var low = double.infinity;
  final p = mesh.positions;
  for (var i = 0; i < p.length; i += 3) {
    if ((p[i] - x).abs() < reach && (p[i + 2] - z).abs() < reach) {
      low = math.min(low, p[i + 1]);
    }
  }
  return low;
}

void main() {
  group('a mesh in the layout of the engine', () {
    // Two vertices whose floats count up: 0 to 17, and 18 to 35.
    final vertices = ByteData.sublistView(
      Float32List.fromList([for (var i = 0; i < 36; i++) i.toDouble()]),
    );

    test('is taken apart', () {
      final mesh = WorkMesh.interleaved(
        vertices: vertices,
        indices: Uint16List.fromList([1, 0, 1]),
        transform: _identity,
      ).read();
      expect(mesh.positions, [0, 1, 2, 18, 19, 20]);
      expect(mesh.normals, [3, 4, 5, 21, 22, 23]);
      expect(mesh.texCoords, [6, 7, 24, 25]);
      expect(mesh.texCoords1, [8, 9, 26, 27]);
      expect(mesh.colors, [10, 11, 12, 13, 28, 29, 30, 31]);
      expect(mesh.tangents, [14, 15, 16, 17, 32, 33, 34, 35]);
      expect(mesh.indices, [1, 0, 1]);
    });

    test('without indices takes its corners in order', () {
      final mesh = WorkMesh.interleaved(
        vertices: vertices,
        indices: null,
        transform: _identity,
      ).read();
      expect(mesh.indices, [0, 1]);
    });
  });

  group('the work on the meshes of a tile', () {
    const x = 0.53, y = 0.34;

    MeshJob job({
      List<MapCutout> cuts = const [],
      double base = 0,
      bool wantsHeights = false,
      bool isGround = true,
    }) => MeshJob(
      meshes: [
        WorkMesh(arrays: _ground(), transform: _identity, isGround: isGround),
      ],
      cuts: cuts,
      mercatorX: x,
      mercatorY: y,
      base: base,
      wantsHeights: wantsHeights,
    );

    test('leaves a mesh alone that nothing reaches', () {
      final far = _square(x + 400 / WebMercator.worldSize, y, 100, floor: 0);
      final work = workOnMeshes(job(cuts: [far]));
      expect(work.trimmed, [null]);
      expect(work.projected, isNull);
      expect(work.heights, isNull);
      expect(workOnMeshes(job()).trimmed, [null]);
    });

    test('presses it down under a floor on the map', () {
      // The middle of the tile lies 100 up, so its ground is at 110.
      final work = workOnMeshes(
        job(cuts: [_square(x, y, 20, floor: 104)], base: 100),
      );
      final mesh = work.trimmed.single!;
      expect(_heightAt(mesh.arrays, 0, 0, 5), closeTo(4, 1e-3));
      expect(_heightAt(mesh.arrays, 40, 40, 5), 10);
      // The box is that of the mesh, for the engine to leave it out of view.
      for (final (i, value) in [-50, 4, -50, 50, 10, 50].indexed) {
        expect(mesh.box![i], closeTo(value, 1e-3));
      }
    });

    test('cuts it away without a floor, and presses the rest', () {
      final work = workOnMeshes(
        job(
          cuts: [
            _square(x, y, 10),
            _square(x + 30 / WebMercator.worldSize, y, 10, floor: 2),
          ],
        ),
      );
      final mesh = work.trimmed.single!.arrays;
      final used = {for (final index in mesh.indices) index};
      for (final index in used) {
        final px = mesh.positions[index * 3];
        final pz = mesh.positions[index * 3 + 2];
        expect(px.abs() < 8 && pz.abs() < 8, isFalse);
      }
      expect(_heightAt(mesh, 30, 0, 5), closeTo(2, 1e-3));
    });

    test('does the rest of a mesh with a broken corner', () {
      final arrays = _ground();
      // The second corner, of three of the triangles.
      arrays.positions.fillRange(3, 6, double.nan);
      for (final floor in [4.0, null]) {
        final work = workOnMeshes(
          MeshJob(
            meshes: [WorkMesh(arrays: arrays, transform: _identity)],
            cuts: [_square(x, y, 25, floor: floor)],
            mercatorX: x,
            mercatorY: y,
            wantsHeights: true,
          ),
        );
        final MeshArrays(:positions, :indices) = work.trimmed.single!.arrays;
        final heights = [
          for (final i in indices)
            if (positions[i * 3].abs() < 12 && positions[i * 3 + 2].abs() < 12)
              positions[i * 3 + 1],
        ];
        expect(heights, floor == null ? isEmpty : everyElement(lessThan(4.1)));
        expect(_heightAt(work.trimmed.single!.arrays, 45, 45, 6), 10);
        expect(work.heights!.low, 10);
        expect(work.heights!.high, 10);
      }
    });

    test('tells the heights as they were before', () {
      final cut = _square(x, y, 20, floor: 0);
      final heights = workOnMeshes(
        job(cuts: [cut], wantsHeights: true),
      ).heights!;
      expect(heights.at(0, 0), 10);
      expect(heights.at(60, 0), isNull);
      // Trees that stand on the ground are not it.
      expect(
        workOnMeshes(job(wantsHeights: true, isGround: false)).heights,
        isNull,
      );
    });

    test('runs in an isolate', () async {
      final work = await Background().run(
        workOnMeshes,
        job(cuts: [_square(x, y, 20, floor: 4)], wantsHeights: true),
      );
      expect(_heightAt(work.trimmed.single!.arrays, 0, 0, 5), closeTo(4, 1e-3));
      expect(work.heights!.at(0, 0), 10);
    });

    test('puts a large tile where the map has its places', () {
      final tile = parseTileset({
        'root': {
          'boundingVolume': {
            'region': [0.1, 0.8, 0.12, 0.82, 0, 10],
          },
          'geometricError': 100,
          'content': {'uri': 'a.glb'},
        },
      }, Uri.parse('https://city.test/tileset.json'))!;
      expect(tile.isProjected, isTrue);
      final mesh = _ground(half: 20000);
      final work = workOnMeshes(
        MeshJob(
          meshes: [
            WorkMesh(arrays: mesh, transform: _identity, mirrored: true),
          ],
          projection: tile.projection,
          mercatorX: tile.mercatorX,
          mercatorY: tile.mercatorY,
        ),
      );
      final made = work.projected!.single.arrays;
      for (final v in [0, 7, 60]) {
        final (px, py, pz) = tile.projectLocal(
          mesh.positions[v * 3],
          mesh.positions[v * 3 + 1],
          mesh.positions[v * 3 + 2],
        );
        expect(made.positions[v * 3], closeTo(px, 0.01));
        expect(made.positions[v * 3 + 1], closeTo(py, 0.01));
        expect(made.positions[v * 3 + 2], closeTo(pz, 0.01));
      }
      // A mirrored mesh is turned around, the one that was given is not.
      expect(made.indices.take(3), [
        mesh.indices[0],
        mesh.indices[2],
        mesh.indices[1],
      ]);
      expect(work.trimmed, [null]);
    });
  });

  group('the areas a tileset clears', () {
    CoverJob job({MapCutout? stated, bool cut = false, double lift = 0}) => (
      meshes: [
        (
          mesh: WorkMesh(arrays: _ground(), transform: _identity),
          dx: 200,
          dy: 30,
          dz: 0,
        ),
      ],
      splats: const [],
      mercatorX: 0.5,
      mercatorY: 0.4,
      unitsPerMeter: 1,
      error: 1,
      inset: 0,
      lift: lift,
      stated: stated,
      cut: cut,
    );

    test('are the ground under its models, with a floor', () async {
      final cutout = (await Background().run(findCutouts, job(lift: 5))).single;
      const east = 0.5 + 200 / WebMercator.worldSize;
      expect(cutout.contains(east, 0.4), isTrue);
      expect(cutout.contains(0.5, 0.4), isFalse);
      expect(
        (cutout.maxX - cutout.minX) * WebMercator.worldSize,
        closeTo(100, 2),
      );
      // Ground at 10, 30 up, lifted by 5, less the error and a little.
      expect(cutout.floor!.at(east, 0.4), closeTo(45 - 1.2, 1e-3));
    });

    test('have the outline that is stated, and no floor to cut', () {
      final stated = _square(0.5, 0.4, 300);
      final pressed = findCutouts(job(stated: stated)).single;
      expect(pressed.outline, stated.outline);
      expect(pressed.floor, isNotNull);
      expect(findCutouts(job(cut: true)).single.floor, isNull);
    });
  });

  group('the background queue', () {
    test('runs only some of the work at a time, in order', () async {
      final gates = <int, Completer<void>>{};
      final begun = <int>[];
      Future<int> work(int id) async {
        begun.add(id);
        await (gates[id] = Completer()).future;
        return id * 2;
      }

      final queue = Background.inline(atOnce: 2);
      final results = [
        for (var i = 0; i < 4; i++) queue.run(work, i),
        queue.run(work, 9, first: true),
      ];
      await pumpEventQueue();
      expect(begun, [0, 1]);
      expect(queue.hasRoom, isFalse);
      gates[1]!.complete();
      await pumpEventQueue();
      expect(begun, [0, 1, 9]);
      gates[9]!.complete();
      gates[0]!.complete();
      await pumpEventQueue();
      expect(begun, [0, 1, 9, 2, 3]);
      gates[2]!.complete();
      gates[3]!.complete();
      expect(await Future.wait(results), [0, 2, 4, 6, 18]);
      expect(queue.hasRoom, isTrue);
    });

    test('goes on after work that failed', () async {
      final queue = Background.inline(atOnce: 1);
      int fail(int _) => throw const FormatException('broken');
      final failed = expectLater(queue.run(fail, 0), throwsFormatException);
      final next = queue.run((int value) => value + 1, 1);
      await failed;
      expect(await next, 2);
      expect(queue.hasRoom, isTrue);
    });
  });
}
