import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_gpu_map/src/geo/tile_id.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/render/mesh_worker.dart';
import 'package:flutter_gpu_map/src/style/map_styles.dart';
import 'package:flutter_gpu_map/src/style/map_theme.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

void expectValidMesh(TileMeshData mesh) {
  final flat = mesh.flat;
  expect(flat.indices.length % 3, 0);
  expect(flat.positions.length, flat.vertexCount * 3);
  expect(flat.extrusions.length, flat.vertexCount * 3);
  expect(flat.widths.length, flat.vertexCount * 2);
  expect(flat.lineInfo.length, flat.vertexCount * 4);
  expect(flat.colors.length, flat.vertexCount * 4);
  for (final index in flat.indices) {
    expect(index, lessThan(flat.vertexCount));
  }
  for (final value in flat.positions) {
    expect(value.isFinite, isTrue);
  }
  for (final value in flat.extrusions) {
    expect(value.isFinite, isTrue);
  }
  final extrusion = mesh.extrusion;
  expect(extrusion.indices.length % 3, 0);
  expect(extrusion.normals.length, extrusion.positions.length);
  for (final index in extrusion.indices) {
    expect(index, lessThan(extrusion.vertexCount));
  }
}

void main() {
  const tile = TileId(14, 8802, 5373);

  test('decodes an OpenMapTiles tile', () {
    final decoded = MvtTile.decode(fixture('openmaptiles_14_8802_5373.pbf'));
    expect(
      decoded.layers.keys,
      containsAll(['water', 'transportation', 'building']),
    );
    final buildings = decoded.layers['building']!;
    expect(buildings.extent, 4096);
    expect(buildings.features, isNotEmpty);
    final withHeight = buildings.features.where(
      (f) => f['render_height'] != null,
    );
    expect(withHeight, isNotEmpty);
    expect(buildings.features.first.type, GeometryType.polygon);
    final rings = buildings.features.first.decodeGeometry();
    expect(rings, isNotEmpty);
    expect(rings.first.length, greaterThanOrEqualTo(6));
  });

  test('builds meshes from an OpenMapTiles tile', () {
    final watch = Stopwatch()..start();
    final mesh = buildTileMesh(
      TileBuildJob(
        bytes: fixture('openmaptiles_14_8802_5373.pbf'),
        tile: tile,
        styleZoom: 14,
        style: MapStyles.openFreeMap(),
      ),
    );
    watch.stop();
    expectValidMesh(mesh);
    expect(mesh.flat.isEmpty, isFalse);
    expect(mesh.extrusion.isEmpty, isFalse);
    expect(mesh.extrusion.maxHeight, greaterThan(10));
    expect(mesh.labels, isNotEmpty);
    expect(mesh.labels.where((l) => l.angle != null), isNotEmpty);
    // ignore: avoid_print
    print(
      'openmaptiles z14: ${watch.elapsedMilliseconds} ms, '
      '${mesh.flat.vertexCount} flat vertices, '
      '${mesh.flat.indices.length ~/ 3} flat triangles, '
      '${mesh.extrusion.vertexCount} extrusion vertices, '
      '${mesh.labels.length} labels',
    );
  });

  test('a layer of labels builds no fills, lines or buildings', () {
    final mesh = buildTileMesh(
      TileBuildJob(
        bytes: fixture('openmaptiles_14_8802_5373.pbf'),
        tile: tile,
        styleZoom: 14,
        style: MapStyles.openFreeMap(),
        buildFlat: false,
        buildExtrusions: false,
      ),
    );
    expectValidMesh(mesh);
    expect(mesh.flat.isEmpty, isTrue);
    expect(mesh.extrusion.isEmpty, isTrue);
    // The same labels as the whole map has.
    final whole = buildTileMesh(
      TileBuildJob(
        bytes: fixture('openmaptiles_14_8802_5373.pbf'),
        tile: tile,
        styleZoom: 14,
        style: MapStyles.openFreeMap(),
      ),
    );
    expect(mesh.labels.length, whole.labels.length);
    expect(mesh.labels, isNotEmpty);
  });

  test('builds meshes from a Shortbread tile', () {
    final watch = Stopwatch()..start();
    final mesh = buildTileMesh(
      TileBuildJob(
        bytes: fixture('shortbread_14_8802_5373.mvt'),
        tile: tile,
        styleZoom: 16,
        style: MapStyles.osm(buildings3d: true),
      ),
    );
    watch.stop();
    expectValidMesh(mesh);
    expect(mesh.flat.isEmpty, isFalse);
    expect(mesh.extrusion.isEmpty, isFalse);
    expect(mesh.labels, isNotEmpty);
    // ignore: avoid_print
    print(
      'shortbread z14@16: ${watch.elapsedMilliseconds} ms, '
      '${mesh.flat.vertexCount} flat vertices, '
      '${mesh.extrusion.vertexCount} extrusion vertices, '
      '${mesh.labels.length} labels',
    );
  });

  // Native platforms build meshes on a background isolate, so the job and
  // its result (style, filters, buffers, labels) must survive being sent.
  test('a background isolate builds the same mesh', () async {
    TileBuildJob job() => TileBuildJob(
      bytes: fixture('openmaptiles_14_8802_5373.pbf'),
      tile: tile,
      styleZoom: 15,
      style: MapStyles.openFreeMap(theme: MapTheme.dark, language: 'en'),
    );
    final here = buildTileMesh(job());
    final there = await buildTileMeshInBackground(job());
    expectValidMesh(there);
    expect(there.flat.positions, here.flat.positions);
    expect(there.flat.colors, here.flat.colors);
    expect(there.flat.indices, here.flat.indices);
    expect(there.extrusion.positions, here.extrusion.positions);
    expect(there.labels.length, here.labels.length);
    expect(there.labels.first.text, here.labels.first.text);
  });

  // The web has no isolates; there the build yields between style layers.
  test('the time-sliced build gives the same mesh', () async {
    TileBuildJob job() => TileBuildJob(
      bytes: fixture('shortbread_14_8802_5373.mvt'),
      tile: tile,
      styleZoom: 14,
      style: MapStyles.osm(),
    );
    final whole = buildTileMesh(job());
    final sliced = await buildTileMeshSliced(job(), slice: Duration.zero);
    expect(sliced.flat.positions, whole.flat.positions);
    expect(sliced.flat.indices, whole.flat.indices);
    expect(sliced.labels.length, whole.labels.length);
  });
}
