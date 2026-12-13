import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

void main() {
  final bytes = fixture('openmaptiles_14_8802_5373.pbf');
  final roads = MvtTile.decode(bytes).layers['transportation']!.features;

  test('the cycling style is memoized and keeps the base map', () {
    final style = MapStyles.cycling();
    expect(identical(MapStyles.cycling(), style), isTrue);
    expect(
      identical(MapStyles.cycling(cycleColor: const Color(0xFFFF0000)), style),
      isFalse,
    );
    expect(style.name, 'cycling');
    expect(style.source, MapStyles.openFreeMap().source);
    // The flat map has no extruded buildings unless asked for.
    expect(style.layers.whereType<ExtrusionStyle>(), isEmpty);
    expect(
      MapStyles.cycling(buildings3d: true).layers.whereType<ExtrusionStyle>(),
      isNotEmpty,
    );
  });

  test('cycle ways lie above the roads and below the labels', () {
    final layers = MapStyles.cycling(buildings3d: true).layers;
    final ids = [for (final l in layers) l.id];
    final way = ids.indexOf('cycle-way');
    expect(way, greaterThan(0));
    expect(ids.indexOf('cycle-way-casing'), way - 1);
    expect(ids.indexOf('cycle-allowed'), way - 2);
    final firstLabel = layers.indexWhere((l) => l is SymbolStyle);
    final firstBuilding = layers.indexWhere((l) => l is ExtrusionStyle);
    expect(way, lessThan(firstLabel));
    expect(way, lessThan(firstBuilding));
    final lastRoad = layers.lastIndexWhere(
      (l) =>
          l is LineStyle &&
          l.sourceLayer == 'transportation' &&
          !l.id.startsWith('cycle'),
    );
    expect(lastRoad, lessThan(way));
  });

  test('the tile has cycle ways, and they are told apart', () {
    final layers = MapStyles.cycling().layers;
    final way = layers.firstWhere((l) => l.id == 'cycle-way');
    final allowed = layers.firstWhere((l) => l.id == 'cycle-allowed');
    final dedicated = roads.where((f) => way.filter!.matches(f)).toList();
    final open = roads.where((f) => allowed.filter!.matches(f)).toList();
    expect(dedicated, isNotEmpty);
    expect(open, isNotEmpty);
    for (final f in dedicated) {
      expect(f.type, GeometryType.lineString);
      expect(
        f['subclass'] == 'cycleway' || f['bicycle'] == 'designated',
        isTrue,
      );
    }
    // No way is drawn both solid and dashed.
    expect(
      dedicated.where(
        (f) => allowed.filter!.matches(f) && f['subclass'] == 'cycleway',
      ),
      isEmpty,
    );
    // Roads for cars are not painted as cycle ways.
    expect(
      roads
          .where((f) => f['class'] == 'primary' || f['class'] == 'minor')
          .any((f) => way.filter!.matches(f) || allowed.filter!.matches(f)),
      isFalse,
    );
  });

  test('the style builds into a mesh with the cycle color', () {
    final data = buildTileMesh(
      TileBuildJob(
        bytes: bytes,
        tile: const TileId(14, 8802, 5373),
        styleZoom: 14,
        style: MapStyles.cycling(cycleColor: const Color(0xFF0000FF)),
      ),
    );
    final colors = data.flat.colors;
    var pureBlue = 0;
    for (var v = 0; v < data.flat.vertexCount; v++) {
      if (colors[v * 4] == 0 &&
          colors[v * 4 + 1] == 0 &&
          colors[v * 4 + 2] == 1) {
        pureBlue++;
      }
    }
    expect(pureBlue, greaterThan(20));
  });
}
