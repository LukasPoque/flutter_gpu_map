import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/terrain_drape.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/terrain/elevation_tile.dart';
import 'package:flutter_gpu_map/src/terrain/terrain_grid.dart';
import 'package:flutter_gpu_map/src/terrain/terrain_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

/// A grid whose height is `a * u + b * v + c`.
TerrainGrid plane(TileId tile, int cells, double a, double b, double c) {
  final heights = Float32List((cells + 1) * (cells + 1));
  for (var j = 0; j <= cells; j++) {
    for (var i = 0; i <= cells; i++) {
      heights[j * (cells + 1) + i] = a * i / cells + b * j / cells + c;
    }
  }
  return TerrainGrid(tile, cells, heights, isFinal: true);
}

/// A grid with a different height at every point, so no two triangles lie
/// in one plane.
TerrainGrid bumpy(TileId tile, int cells) {
  final heights = Float32List((cells + 1) * (cells + 1));
  for (var j = 0; j <= cells; j++) {
    for (var i = 0; i <= cells; i++) {
      heights[j * (cells + 1) + i] = ((i * 7 + j * 13) % 11) * 10.0 + i * j;
    }
  }
  return TerrainGrid(tile, cells, heights, isFinal: true);
}

class _FixedTerrain implements ViewportTerrain {
  _FixedTerrain(this.height);

  final double height;

  @override
  double get centerElevation => height;

  @override
  double get maxHeight => height;

  @override
  double get minHeight => 0;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) => height;
}

void main() {
  const tile = TileId(12, 2176, 1436);

  group('elevation tiles', () {
    Uint8List pixel(int r, int g, int b) => Uint8List.fromList([r, g, b, 255]);

    test('Terrarium and Mapbox encodings decode to meters', () {
      // 32768 + 2962 = 35730 = 139 * 256 + 146.
      final terrarium = ElevationTile.decode(
        pixel(139, 146, 128),
        1,
        1,
        ElevationEncoding.terrarium,
      );
      expect(terrarium.heights.single, closeTo(2962.5, 1e-3));
      // (2962 + 10000) / 0.1 = 129620 = 1 * 65536 + 250 * 256 + 84.
      final mapbox = ElevationTile.decode(
        pixel(1, 250, 84),
        1,
        1,
        ElevationEncoding.mapbox,
      );
      expect(mapbox.heights.single, closeTo(2962, 1e-3));
    });

    test('the sea floor is raised to the minimum elevation', () {
      // 32768 - 4000 = 28768 = 112 * 256 + 96.
      final deep = pixel(112, 96, 0);
      expect(
        ElevationTile.decode(
          deep,
          1,
          1,
          ElevationEncoding.terrarium,
        ).heights.single,
        -4000,
      );
      expect(
        ElevationTile.decode(
          deep,
          1,
          1,
          ElevationEncoding.terrarium,
          minElevation: 0,
        ).heights.single,
        0,
      );
    });

    test('sampling interpolates between pixel centers and clamps', () {
      final dem = ElevationTile(2, Float32List.fromList([0, 100, 200, 300]));
      expect(dem.min, 0);
      expect(dem.max, 300);
      expect(dem.sample(0.25, 0.25), 0);
      expect(dem.sample(0.75, 0.75), 300);
      expect(dem.sample(0.5, 0.5), closeTo(150, 1e-9));
      expect(dem.sample(0, 0), 0);
      expect(dem.sample(1, 1), 300);
    });
  });

  group('terrain grid', () {
    test('a plane is reproduced exactly everywhere', () {
      final grid = plane(tile, 8, 100, 40, 5);
      for (final (u, v) in [
        (0.0, 0.0),
        (1.0, 1.0),
        (0.3, 0.71),
        (0.99, 0.01),
      ]) {
        expect(grid.heightAt(u, v), closeTo(100 * u + 40 * v + 5, 1e-3));
      }
      final (du, dv) = grid.slopeAt(0.4, 0.2);
      expect(du, closeTo(100, 1e-3));
      expect(dv, closeTo(40, 1e-3));
      expect(grid.isFlat, isFalse);
      expect(grid.minHeight, 5);
      expect(grid.maxHeight, 145);
    });

    test('squares are cut from north-west to south-east', () {
      // One square, only the north-east corner raised: the diagonal from the
      // north-west to the south-east corner stays on the ground.
      final grid = TerrainGrid(
        tile,
        1,
        Float32List.fromList([0, 10, 0, 0]),
        isFinal: true,
      );
      expect(grid.heightAt(0.5, 0.5), 0);
      expect(grid.heightAt(0.75, 0.25), closeTo(5, 1e-6));
      expect(grid.heightAt(0.25, 0.75), 0);
    });

    test('the part over a child tile lies on the same surface', () {
      final grid = bumpy(tile, 8);
      for (final child in tile.children) {
        final part = grid.restrictTo(child);
        expect(part.cells, 4);
        expect(part.tile, child);
        final ox = child.x - tile.x * 2, oy = child.y - tile.y * 2;
        for (var j = 0; j <= 16; j++) {
          for (var i = 0; i <= 16; i++) {
            final u = i / 16, v = j / 16;
            expect(
              part.heightAt(u, v),
              closeTo(grid.heightAt((ox + u) / 2, (oy + v) / 2), 1e-3),
              reason: 'child $child at $u, $v',
            );
          }
        }
      }
      expect(identical(grid.restrictTo(tile), grid), isTrue);
    });

    test('a tile smaller than a square still gets a surface', () {
      final grid = bumpy(tile, 2);
      const deep = TileId(15, 2176 * 8 + 3, 1436 * 8 + 5);
      final part = grid.restrictTo(deep);
      expect(part.cells, 1);
      expect(part.heightAt(0, 0), closeTo(grid.heightAt(3 / 8, 5 / 8), 1e-3));
    });
  });

  group('draping', () {
    const size = 1000.0;

    test('every piece of a cut triangle lies in one plane of the grid', () {
      final grid = bumpy(tile, 4);
      final draper = TerrainDraper(grid, size);
      var area = 0.0;
      var pieces = 0;
      draper.split(-480, -450, 470, -300, -100, 490, (polygon) {
        pieces++;
        final n = polygon.length ~/ 2;
        expect(n, greaterThanOrEqualTo(3));
        // The height in the middle of the piece is the mean of its corners
        // only if the piece does not cross a fold.
        var cx = 0.0, cz = 0.0, mean = 0.0;
        for (var i = 0; i < n; i++) {
          cx += polygon[i * 2] / n;
          cz += polygon[i * 2 + 1] / n;
          mean += draper.heightAt(polygon[i * 2], polygon[i * 2 + 1]) / n;
        }
        expect(draper.heightAt(cx, cz), closeTo(mean, 1e-2));
        for (var i = 0; i < n; i++) {
          final j = (i + 1) % n;
          area +=
              (polygon[i * 2] * polygon[j * 2 + 1] -
                  polygon[j * 2] * polygon[i * 2 + 1]) /
              2;
        }
      });
      expect(pieces, greaterThan(8));
      // Nothing lost, nothing added.
      const expected =
          ((470 - -480) * (490 - -450) - (-100 - -480) * (-300 - -450)) / 2;
      expect(area.abs(), closeTo(expected.abs(), 1e-3));
    });

    test('a triangle inside one grid triangle is left alone', () {
      final draper = TerrainDraper(bumpy(tile, 4), size);
      final out = <List<double>>[];
      draper.split(10, 20, 100, 30, 90, 110, out.add);
      expect(out, [
        [10, 20, 100, 30, 90, 110],
      ]);
    });

    test('two triangles sharing an edge are cut at identical points', () {
      final draper = TerrainDraper(bumpy(tile, 8), size);
      Set<String> onSharedEdge(List<double> a, List<double> b, List<double> c) {
        final points = <String>{};
        draper.split(a[0], a[1], b[0], b[1], c[0], c[1], (polygon) {
          for (var i = 0; i < polygon.length; i += 2) {
            final x = polygon[i], z = polygon[i + 1];
            // On the line from (-400, -350) to (410, 333)?
            final cross = (x + 400) * (333 + 350) - (z + 350) * (410 + 400);
            if (cross.abs() < 1e-6) points.add('$x,$z');
          }
        });
        return points;
      }

      final left = onSharedEdge([-400, -350], [410, 333], [-300, 420]);
      final right = onSharedEdge([410, 333], [-400, -350], [350, -410]);
      expect(left.length, greaterThan(10));
      expect(left, right);
    });

    test('lines get a point at every fold they cross', () {
      final draper = TerrainDraper(bumpy(tile, 4), size);
      // Along z = 100 from west to east: crosses the three inner north-south
      // lines and the diagonals at x = -350, -100, 150 and 400.
      final dense = draper.densify(Float64List.fromList([-500, 100, 500, 100]));
      final xs = [for (var i = 0; i < dense.length; i += 2) dense[i]];
      expect(xs, [-500, -350, -250, -100, 0, 150, 250, 400, 500]);
      for (var i = 1; i < dense.length; i += 2) {
        expect(dense[i], 100);
      }
      // A closed ring also covers the way back to its start.
      final ring = draper.densify(
        Float64List.fromList([-400, -400, 400, -400, 400, 400]),
        closed: true,
      );
      expect(ring.length ~/ 2, greaterThan(3 + 6));
    });
  });

  group('tile meshes on terrain', () {
    final bytes = fixture('openmaptiles_14_8802_5373.pbf');
    const id = TileId(14, 8802, 5373);
    TileMeshData build(TerrainGrid? terrain) => buildTileMesh(
      TileBuildJob(
        bytes: bytes,
        tile: id,
        styleZoom: 14,
        style: MapStyles.openFreeMap(),
        terrain: terrain,
      ),
    );

    test('flat geometry follows the ground', () {
      final size = WebMercator.tileSizeUnits(14);
      final grid = bumpy(id, 32);
      final data = build(grid);
      final flat = data.flat;
      expect(flat.slopes, isNotNull);
      expect(flat.slopes!.length, flat.vertexCount * 2);
      expect(flat.vertexCount, greaterThan(build(null).flat.vertexCount));
      var checked = 0;
      for (var v = 0; v < flat.vertexCount; v += 7) {
        final x = flat.positions[v * 3], z = flat.positions[v * 3 + 2];
        expect(
          flat.positions[v * 3 + 1],
          closeTo(grid.heightAtLocal(x, z, size), 0.05),
        );
        checked++;
      }
      expect(checked, greaterThan(100));
    });

    test('level ground needs no cutting', () {
      final flatMap = build(null);
      final plateau = build(plane(id, 4, 0, 0, 250));
      expect(plateau.flat.vertexCount, flatMap.flat.vertexCount);
      expect(plateau.flat.slopes, isNull);
      expect(plateau.flat.positions[1], 250);
      expect(flatMap.flat.positions[1], 0);
      // Buildings and labels are lifted with it.
      expect(
        plateau.extrusion.minHeight,
        closeTo(flatMap.extrusion.minHeight + 250, 1e-3),
      );
      expect(
        plateau.extrusion.maxHeight,
        closeTo(flatMap.extrusion.maxHeight + 250, 1e-2),
      );
      expect(plateau.labels.every((l) => l.y == 250), isTrue);
      expect(flatMap.labels.every((l) => l.y == 0), isTrue);
    });

    test('buildings stand on the ground and reach down a slope', () {
      // 300 scene units of rise from west to east.
      final data = build(plane(id, 32, 300, 0, 100));
      final e = data.extrusion;
      expect(e.isEmpty, isFalse);
      expect(e.minHeight, greaterThanOrEqualTo(100 - 1e-3));
      expect(e.maxHeight, greaterThan(300));
      for (var v = 0; v < e.vertexCount; v++) {
        // Walls are at least as tall as the block is above its base.
        expect(e.heights[v * 2 + 1], greaterThan(0));
      }
    });
  });

  group('viewport on terrain', () {
    const camera = MapCamera(center: LatLng(47.42, 10.98), zoom: 12, pitch: 50);
    const size = Size(800, 600);

    test('the camera turns around the ground it looks at', () {
      final flat = MapViewport(camera, size);
      final high = MapViewport(camera, size, terrain: _FixedTerrain(2500));
      expect(high.centerElevation, 2500);
      expect(high.eyeY, closeTo(flat.eyeY + 2500, 1e-6));
      expect(high.eyeX, flat.eyeX);
      // The center of the screen is the camera center on both.
      final hit = high.screenToScene(const Offset(400, 300))!;
      expect(hit.x, closeTo(0, 1e-6));
      expect(hit.y, 2500);
      expect(hit.z, closeTo(0, 1e-6));
      expect(high.latLngToScreen(camera.center)!.dx, closeTo(400, 1e-6));
      expect(high.latLngToScreen(camera.center)!.dy, closeTo(300, 1e-6));
    });

    test('screen points land on the terrain and round-trip', () {
      final viewport = MapViewport(camera, size, terrain: _FixedTerrain(1800));
      for (final point in const [Offset(100, 500), Offset(650, 220)]) {
        final latLng = viewport.screenToLatLng(point)!;
        final back = viewport.latLngToScreen(latLng)!;
        expect(back.dx, closeTo(point.dx, 1e-3));
        expect(back.dy, closeTo(point.dy, 1e-3));
      }
      // A plane at another height is hit elsewhere.
      final ground = viewport.screenToScene(const Offset(400, 100))!;
      final sea = viewport.screenToScene(const Offset(400, 100), planeY: 0)!;
      expect(ground.y, 1800);
      expect(sea.y, 0);
      expect(sea.z, greaterThan(ground.z));
    });

    test('a flat map is unchanged', () {
      final viewport = MapViewport(camera, size);
      expect(viewport.centerElevation, 0);
      expect(viewport.sceneHeightAt(100, 100), 0);
      expect(viewport.isHiddenByTerrain(0, 0, 5000), isFalse);
      expect(viewport.screenToScene(const Offset(400, 300))!.y, 0);
    });

    test('ground behind a ridge is hidden', () {
      final ridge = _Ridge();
      final viewport = MapViewport(camera, size, terrain: ridge);
      // Looking north: a point far behind the wall is hidden, one in front
      // of it is not.
      expect(viewport.isHiddenByTerrain(0, 0, ridge.wallZ + 4000), isTrue);
      expect(viewport.isHiddenByTerrain(0, 0, ridge.wallZ - 2000), isFalse);
    });

    group('a view from a summit into a valley', () {
      // The view in which the valley was missing: over the Zugspitze, tilted
      // and turned, with the ground of the valley two kilometers lower than
      // the ground in the middle of the view.
      const summit = MapCamera(
        center: LatLng(47.41953, 10.974138),
        zoom: 15.23,
        pitch: 49.4,
        bearing: 32.3,
      );
      const size = Size(800, 600);

      /// Whether the ground under every point of a grid over the screen
      /// lies in one of the covered tiles.
      List<Offset> uncovered(MapViewport viewport) {
        final cover = viewport.coverTiles(minZoom: 0, maxZoom: 14);
        final missing = <Offset>[];
        for (var y = 0.0; y <= size.height; y += 50) {
          for (var x = 0.0; x <= size.width; x += 50) {
            final ground = viewport.screenToScene(Offset(x, y));
            if (ground == null) continue;
            final mx = viewport.centerX + ground.x / WebMercator.worldSize;
            final my = viewport.centerY - ground.z / WebMercator.worldSize;
            final found = cover.any((covered) {
              final n = 1 << covered.id.z;
              return (mx * n).floor() == covered.id.x &&
                  (my * n).floor() == covered.id.y;
            });
            if (!found) missing.add(Offset(x, y));
          }
        }
        return missing;
      }

      test('covers the ground of the valley', () {
        final viewport = MapViewport(summit, size, terrain: _Summit(summit));
        // The valley is in view: the line of sight through the top of the
        // screen ends on ground far below the summit.
        final top = viewport.screenToScene(const Offset(100, 0))!;
        expect(top.y, lessThan(viewport.centerElevation - 1500));
        expect(uncovered(viewport), isEmpty);
        // And it is drawn: nearer than the far end of the view.
        expect(
          viewport.farDistance,
          greaterThan(viewport.distanceTo(top.x, top.y, top.z)),
        );
      });

      test('level ground is covered as far as before', () {
        final level = MapViewport(summit, size, terrain: _FixedTerrain(3500));
        final flat = MapViewport(summit, size);
        expect(uncovered(level), isEmpty);
        expect(level.farDistance, closeTo(flat.farDistance, 1e-6));
      });

      test('ground of unknown height counts as far away', () {
        // Nothing is known about the ground around the summit yet: the map
        // has to ask for it before it can tell how low it lies.
        final viewport = MapViewport(
          summit,
          size,
          terrain: _Summit(summit, valley: 0),
        );
        expect(uncovered(viewport), isEmpty);
      });

      test('the view never reaches further than the horizon', () {
        final steep = MapViewport(
          MapCamera(
            center: summit.center,
            zoom: summit.zoom,
            pitch: 75,
            bearing: summit.bearing,
          ),
          size,
          terrain: _Summit(summit),
        );
        expect(steep.farDistance, lessThanOrEqualTo(steep.horizonDistance));
      });
    });
  });

  group('the eye of the camera stays out of the ground', () {
    const looking = MapCamera(
      center: LatLng(47.42, 10.98),
      zoom: 14,
      pitch: 80,
    );
    const size = Size(800, 600);

    MapController controllerOn(ViewportTerrain terrain) {
      final controller = MapController(camera: looking)
        ..attach(size, minZoom: 0, maxZoom: 22, maxPitch: 80)
        ..terrain = terrain;
      addTearDown(controller.dispose);
      return controller;
    }

    /// How far the eye is above the ground under it, in scene units.
    double eyeAboveGround(MapController controller) {
      final viewport = controller.viewport!;
      return viewport.eyeY -
          viewport.sceneHeightAt(viewport.eyeX, viewport.eyeZ);
    }

    void settle(MapController controller) {
      for (var i = 0; i < 400; i++) {
        controller.keepAboveGround(0.016);
      }
    }

    test('level ground leaves the tilt alone', () {
      final controller = controllerOn(_HillBehind(height: 0));
      expect(controller.keepAboveGround(0.016), isFalse);
      expect(controller.camera.pitch, 80);
    });

    test('a hill where the eye would be lowers the tilt', () {
      final hill = _HillBehind(height: 3000);
      final controller = controllerOn(hill);
      // Tilted this far, the eye is deep inside the hill behind the camera.
      expect(eyeAboveGround(controller), lessThan(-2000));

      controller.keepAboveGround(0.016);
      expect(controller.camera.pitch, lessThan(80));
      expect(eyeAboveGround(controller), greaterThan(0));
      // Nothing else of the camera has changed.
      expect(controller.camera.center, looking.center);
      expect(controller.camera.zoom, looking.zoom);
      expect(controller.camera.bearing, looking.bearing);
      // The line of sight keeps its distance from the hill...
      final now = controller.viewport!;
      expect(now.eyeClearance, greaterThanOrEqualTo(now.distance * 0.07));
      // ...and the tilt is lowered no more than that takes: a little more
      // tilt would come too close.
      final more = MapViewport(
        controller.camera.copyWith(pitch: controller.camera.pitch + 1),
        size,
        terrain: hill,
      );
      expect(more.eyeClearance, lessThan(more.distance * 0.07));
    });

    test('the tilt comes back when the hill is gone', () {
      final hill = _HillBehind(height: 3000);
      final controller = controllerOn(hill);
      controller.keepAboveGround(0.016);
      final lowered = controller.camera.pitch;
      expect(lowered, lessThan(80));

      hill.height = 0;
      // Not at once: it eases back.
      expect(controller.keepAboveGround(0.016), isTrue);
      expect(controller.camera.pitch, greaterThan(lowered));
      expect(controller.camera.pitch, lessThan(80));
      settle(controller);
      expect(controller.camera.pitch, closeTo(80, 1e-6));
      expect(controller.keepAboveGround(0.016), isFalse);
    });

    test('a tilt of the user under the limit is the new wish', () {
      final hill = _HillBehind(height: 3000);
      final controller = controllerOn(hill);
      controller.keepAboveGround(0.016);
      final lowered = controller.camera.pitch;

      controller.pitchBy(-10);
      expect(controller.camera.pitch, closeTo(lowered - 10, 1e-9));
      hill.height = 0;
      settle(controller);
      expect(controller.camera.pitch, closeTo(lowered - 10, 1e-9));
    });

    test('tilting against the hill stays at the limit', () {
      final controller = controllerOn(_HillBehind(height: 3000));
      controller.keepAboveGround(0.016);
      final lowered = controller.camera.pitch;
      controller
        ..pitchBy(8)
        ..keepAboveGround(0.016);
      expect(controller.camera.pitch, closeTo(lowered, 0.6));
      expect(eyeAboveGround(controller), greaterThan(0));
    });

    test('without terrain nothing is kept', () {
      final controller = MapController(camera: looking)
        ..attach(size, minZoom: 0, maxZoom: 22, maxPitch: 80);
      addTearDown(controller.dispose);
      expect(controller.keepAboveGround(0.016), isFalse);
      expect(controller.camera.pitch, 80);
    });
  });

  group('terrain provider', () {
    Future<ElevationTile> ramp(
      Uint8List bytes,
      ElevationEncoding encoding,
      double minElevation,
    ) async {
      // Height grows with the pixel column: 0 in the west, 2550 in the east.
      const n = 256;
      final heights = Float32List(n * n);
      for (var y = 0; y < n; y++) {
        for (var x = 0; x < n; x++) {
          heights[y * n + x] = x * 10.0;
        }
      }
      return ElevationTile(n, heights);
    }

    testWidgets('grids are sampled from the elevation tile two zooms up', (
      tester,
    ) async {
      final requested = <String>[];
      var changes = 0;
      final provider = TerrainProvider(
        const MapTerrain(
          source: ElevationSource.xyz('https://dem.test/{z}/{x}/{y}.png'),
          exaggeration: 2,
        ),
        onChanged: () => changes++,
        decoder: ramp,
        httpClient: MockClient((request) async {
          requested.add(request.url.path);
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      addTearDown(provider.dispose);

      const camera = MapCamera(center: LatLng(47.42, 10.98), zoom: 12);
      final viewport = MapViewport(camera, const Size(800, 600));
      await tester.runAsync(() async {
        provider.frame(viewport, const Color(0xFFFFFFFF));
        // Before anything is loaded the ground is level and provisional.
        final center = TileId.fromLatLng(camera.center, 12);
        final early = provider.gridFor(center);
        expect(early.isFlat, isTrue);
        expect(early.isFinal, isFalse);
        expect(provider.elevationAt(camera.center), 0);

        for (var i = 0; i < 20 && changes < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          provider.frame(viewport, const Color(0xFFFFFFFF));
        }
        // Elevation comes from zoom 10 for tiles of zoom 12.
        expect(requested, isNotEmpty);
        expect(requested.every((path) => path.startsWith('/10/')), isTrue);

        final grid = provider.gridFor(center);
        expect(grid.isFinal, isTrue);
        expect(grid.cells, TerrainProvider.gridCells);
        expect(identical(provider.gridFor(center), grid), isTrue);
        // The ramp rises to the east, doubled by the exaggeration and
        // stretched by the Mercator scale at this latitude.
        final west = grid.heightAt(0, 0.5), east = grid.heightAt(1, 0.5);
        expect(east, greaterThan(west));
        final metersPerUnit = WebMercator.metersPerUnit(47.42);
        final columns = 256 / 4; // A zoom 12 tile is a quarter of the image.
        expect(
          (east - west) * metersPerUnit,
          closeTo(columns * 10 * 2, columns * 10 * 2 * 0.02),
        );

        // A deeper tile gets the matching part of the same surface.
        final child = center.children[3];
        final part = provider.gridFor(child);
        expect(part.cells, TerrainProvider.gridCells ~/ 2);
        expect(part.heightAt(1, 1), closeTo(grid.heightAt(1, 1), 1e-3));
        expect(part.heightAt(0, 0), closeTo(grid.heightAt(0.5, 0.5), 1e-3));

        expect(provider.elevationAt(camera.center), greaterThan(0));
        expect(provider.maxHeight, greaterThan(0));
        expect(provider.minHeight, 0);
      });
    });

    testWidgets('missing elevation leaves the ground level for good', (
      tester,
    ) async {
      final provider = TerrainProvider(
        const MapTerrain(
          source: ElevationSource.xyz('https://dem.test/{z}/{x}/{y}.png'),
        ),
        onChanged: () {},
        decoder: ramp,
        httpClient: MockClient((_) async => http.Response('', 404)),
      );
      addTearDown(provider.dispose);
      const camera = MapCamera(center: LatLng(0, 0), zoom: 5);
      final viewport = MapViewport(camera, const Size(400, 400));
      await tester.runAsync(() async {
        final id = TileId.fromLatLng(camera.center, 5);
        // The source is resolved first, then the tile is asked for.
        for (var i = 0; i < 20; i++) {
          provider.frame(viewport, const Color(0xFFFFFFFF));
          if (provider.gridFor(id).isFinal) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final grid = provider.gridFor(id);
        expect(grid.isFlat, isTrue);
        expect(grid.isFinal, isTrue);
      });
    });
  });
}

/// Level ground at 0 with a hill of [height] behind a camera that looks
/// north from over `47.42, 10.98`: everything more than 1500 units south
/// of that place.
class _HillBehind implements ViewportTerrain {
  _HillBehind({required this.height});

  double height;

  @override
  double get centerElevation => 0;

  @override
  double get maxHeight => height;

  @override
  double get minHeight => 0;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) {
    final center = WebMercator.project(const LatLng(47.42, 10.98));
    final z = -(mercatorY - center.y) * WebMercator.worldSize;
    return z < -1500 ? height : 0;
  }
}

/// A summit 3500 units high and 1600 across, in a valley at [valley].
class _Summit implements ViewportTerrain {
  _Summit(MapCamera camera, {this.valley = 1400})
    : _center = WebMercator.project(camera.center);

  final ({double x, double y}) _center;
  final double valley;

  @override
  double get centerElevation => 3500;

  @override
  double get maxHeight => 3500;

  @override
  double get minHeight => 0;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) {
    final x = (mercatorX - _center.x) * WebMercator.worldSize;
    final z = (mercatorY - _center.y) * WebMercator.worldSize;
    return x * x + z * z < 800 * 800 ? 3500 : valley;
  }
}

/// Level ground with a 3000 unit high wall across the view, north of the
/// camera center.
class _Ridge implements ViewportTerrain {
  final double wallZ = 3000;

  @override
  double get centerElevation => 0;

  @override
  double get maxHeight => 3000;

  @override
  double get minHeight => 0;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) {
    final center = WebMercator.project(const LatLng(47.42, 10.98));
    final z = -(mercatorY - center.y) * WebMercator.worldSize;
    return (z - wallZ).abs() < 400 ? 3000 : 0;
  }
}
