import 'dart:convert';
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

    test('sampling at an edge reads the tile beside it', () {
      // Two tiles side by side; the heights rise by 10 per pixel to the east.
      final west = ElevationTile(2, Float32List.fromList([0, 10, 0, 10]));
      final east = ElevationTile(2, Float32List.fromList([20, 30, 20, 30]));
      ElevationTile? besideWest(int dx, int dy) =>
          dx == 1 && dy == 0 ? east : null;
      ElevationTile? besideEast(int dx, int dy) =>
          dx == -1 && dy == 0 ? west : null;

      // The shared edge lies halfway between the last pixel of one tile and
      // the first pixel of the other, and both tiles say so.
      expect(west.sample(1, 0.5, neighbors: besideWest), 15);
      expect(east.sample(0, 0.5, neighbors: besideEast), 15);
      // Inside the tile nothing changes.
      expect(west.sample(0.5, 0.5, neighbors: besideWest), 5);
      // An edge without a neighbor keeps the height of its last pixel.
      expect(west.sample(0, 0.5, neighbors: besideWest), 0);
      expect(west.sample(1, 0.5, neighbors: (dx, dy) => null), 10);
    });

    test('sampling at a corner reads the three tiles around it', () {
      ElevationTile level(double height) =>
          ElevationTile(2, Float32List.fromList(List.filled(4, height)));
      final tiles = {
        (0, 0): level(0),
        (1, 0): level(100),
        (0, 1): level(200),
        (1, 1): level(300),
      };
      // Every tile says the same about the corner where the four meet.
      for (final MapEntry(key: (x, y), value: tile) in tiles.entries) {
        expect(
          tile.sample(
            1.0 - x,
            1.0 - y,
            neighbors: (dx, dy) => tiles[(x + dx, y + dy)],
          ),
          150,
          reason: 'tile $x, $y',
        );
      }
      // A neighbor with another number of pixels is not read.
      final other = ElevationTile(1, Float32List.fromList([900]));
      expect(tiles[(0, 0)]!.sample(1, 0.5, neighbors: (dx, dy) => other), 0);
    });

    test('a tile reads the elevation tiles across the edges it lies on', () {
      const dem = TileId(10, 544, 359);
      // Inside the elevation tile there is nothing to read elsewhere.
      expect(elevationNeighbors(const TileId(12, 2177, 1437), dem), isEmpty);

      // On its west edge: the elevation tile to the west.
      final west = elevationNeighbors(const TileId(12, 2176, 1437), dem);
      expect(west, hasLength(1));
      expect((west.single.dx, west.single.dy), (-1, 0));
      expect(west.single.dem, const TileId(10, 543, 359));
      expect(west.single.beside, const TileId(12, 2175, 1437));

      // In its north-west corner: west, north and the one across the corner.
      final corner = elevationNeighbors(const TileId(12, 2176, 1436), dem);
      expect(
        {for (final n in corner) (n.dx, n.dy)},
        {(-1, -1), (0, -1), (-1, 0)},
      );
      final across = corner.firstWhere((n) => n.dx == -1 && n.dy == -1);
      expect(across.dem, const TileId(10, 543, 358));
      expect(across.beside, const TileId(12, 2175, 1435));

      // The elevation tile itself touches all eight around it.
      expect(elevationNeighbors(dem, dem), hasLength(8));
    });

    test('elevation tiles go around the world but end at its top', () {
      const first = TileId(2, 0, 0);
      final neighbors = elevationNeighbors(first, first);
      // Nothing lies north of the first row; west of the first column lies
      // the last one.
      expect(neighbors, hasLength(5));
      expect(neighbors.every((n) => n.dy >= 0), isTrue);
      final west = neighbors.firstWhere((n) => n.dx == -1 && n.dy == 0);
      expect(west.dem, const TileId(2, 3, 0));
      expect(west.beside, const TileId(2, 3, 0));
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

    /// The heights of a world whose ground depends on the place only, so
    /// that it continues from one elevation tile into the next. A tile has
    /// 16 by 16 heights; its "image" is its own name, as [named] serves it.
    /// West of column [seaBefore] of the elevation tiles everything is sea.
    ElevationDecoder world({int seaBefore = 0}) =>
        (bytes, encoding, minElevation) async {
          final name = utf8.decode(bytes).split('/').map(int.parse).toList();
          final x = name[1], y = name[2];
          const n = 16;
          final heights = Float32List(n * n);
          if (x >= seaBefore) {
            for (var py = 0; py < n; py++) {
              for (var px = 0; px < n; px++) {
                final gx = x * n + px, gy = y * n + py;
                heights[py * n + px] = 100 + (gx % 97) * 7.0 + (gy % 89) * 5.0;
              }
            }
          }
          return ElevationTile(n, heights);
        };

    MockClient named(List<String> requested) => MockClient((request) async {
      final path = request.url.path; // Such as /10/543/359.png
      requested.add(path);
      return http.Response.bytes(
        utf8.encode(path.substring(1, path.length - 4)),
        200,
      );
    });

    TerrainProvider providerOf(
      ElevationDecoder decoder,
      List<String> requested,
    ) {
      final provider = TerrainProvider(
        const MapTerrain(
          source: ElevationSource.xyz('https://dem.test/{z}/{x}/{y}.png'),
        ),
        onChanged: () {},
        decoder: decoder,
        httpClient: named(requested),
      );
      addTearDown(provider.dispose);
      return provider;
    }

    /// Draws frames until the grids of [tiles] are final.
    Future<void> settle(
      TerrainProvider provider,
      MapViewport viewport,
      Iterable<TileId> tiles,
    ) async {
      for (var i = 0; i < 200; i++) {
        provider.frame(viewport, const Color(0xFFFFFFFF));
        if (tiles.every((id) => provider.gridFor(id).isFinal)) return;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      fail('The grids did not become final.');
    }

    /// Expects the east edge of [west] to lie on the west edge of [east].
    void expectSideBySide(TerrainGrid west, TerrainGrid east) {
      final n = west.cells, side = n + 1;
      expect(east.cells, n);
      for (var j = 0; j <= n; j++) {
        expect(
          west.heights[j * side + n],
          closeTo(east.heights[j * side], 1e-3),
          reason: '${west.tile} and ${east.tile}, row $j',
        );
      }
    }

    /// Expects the south edge of [north] to lie on the north edge of [south].
    void expectOneBelowTheOther(TerrainGrid north, TerrainGrid south) {
      final n = north.cells, side = n + 1;
      expect(south.cells, n);
      for (var i = 0; i <= n; i++) {
        expect(
          north.heights[n * side + i],
          closeTo(south.heights[i], 1e-3),
          reason: '${north.tile} and ${south.tile}, column $i',
        );
      }
    }

    // Four tiles of zoom 12 around a corner where four elevation tiles of
    // zoom 10 meet.
    const nw = TileId(12, 2175, 1435), ne = TileId(12, 2176, 1435);
    const sw = TileId(12, 2175, 1436), se = TileId(12, 2176, 1436);
    final corner = LatLng(
      WebMercator.latFromY(1436 / 4096),
      2176 / 4096 * 360 - 180,
    );
    final aroundCorner = MapViewport(
      MapCamera(center: corner, zoom: 12),
      const Size(800, 600),
    );

    testWidgets('grids meet where two elevation tiles meet', (tester) async {
      final provider = providerOf(world(), []);
      await tester.runAsync(() async {
        await settle(provider, aroundCorner, [nw, ne, sw, se]);
        final grids = {
          for (final id in [nw, ne, sw, se]) id: provider.gridFor(id),
        };
        expect(grids.values.every((grid) => !grid.isFlat), isTrue);
        expectSideBySide(grids[nw]!, grids[ne]!);
        expectSideBySide(grids[sw]!, grids[se]!);
        expectOneBelowTheOther(grids[nw]!, grids[sw]!);
        expectOneBelowTheOther(grids[ne]!, grids[se]!);

        // The edge is the ground between the two tiles, not the last pixel
        // of one of them: the slope goes on across it.
        final n = TerrainProvider.gridCells;
        final row = (n ~/ 2) * (n + 1);
        final before = grids[sw]!.heights[row + n - 1];
        final edge = grids[sw]!.heights[row + n];
        final after = grids[se]!.heights[row + 1];
        expect(edge, greaterThan(before));
        expect(after, greaterThan(edge));
        expect(edge - before, closeTo(after - edge, 1e-3));
      });
    });

    testWidgets('a tile of the sea meets the land beside it', (tester) async {
      final provider = providerOf(world(seaBefore: 544), []);
      await tester.runAsync(() async {
        await settle(provider, aroundCorner, [nw, ne, sw, se]);
        expect(provider.gridFor(ne).isFlat, isFalse);
        expectSideBySide(provider.gridFor(nw), provider.gridFor(ne));
        expectSideBySide(provider.gridFor(sw), provider.gridFor(se));
      });
    });

    testWidgets('elevation beside the view is not asked for', (tester) async {
      final requested = <String>[];
      final provider = providerOf(world(), requested);
      // A view of little more than the tile in the corner of its elevation
      // tile: the tiles west and north of it are not drawn.
      final center = WebMercator.unproject(2176.5 / 4096, 1436.5 / 4096);
      final viewport = MapViewport(
        MapCamera(center: center, zoom: 12),
        const Size(200, 200),
      );
      final cover = [
        for (final covered in viewport.coverTiles(
          minZoom: 0,
          maxZoom: TerrainProvider.maxCoverZoom,
        ))
          covered.id,
      ];
      expect(cover, contains(se));
      expect(cover, isNot(contains(sw)));
      expect(cover, isNot(contains(ne)));
      await tester.runAsync(() async {
        // The tile does not wait for neighbors that are not coming.
        await settle(provider, viewport, cover);
        expect(requested.toSet(), {
          for (final id in cover) '/${id.z - 2}/${id.x >> 2}/${id.y >> 2}.png',
        });
      });
    });

    testWidgets('a tile that comes into view takes the edge of the one '
        'that was there', (tester) async {
      final provider = providerOf(world(), []);
      final center = WebMercator.unproject(2176.5 / 4096, 1436.5 / 4096);
      final alone = MapViewport(
        MapCamera(center: center, zoom: 12),
        const Size(200, 200),
      );
      await tester.runAsync(() async {
        await settle(provider, alone, [se]);
        final first = provider.gridFor(se);

        await settle(provider, aroundCorner, [nw, ne, sw, se]);
        // What was built on the first grid stays valid.
        expect(identical(provider.gridFor(se), first), isTrue);
        expectSideBySide(provider.gridFor(sw), first);
        expectOneBelowTheOther(provider.gridFor(ne), first);
        expectSideBySide(provider.gridFor(nw), provider.gridFor(ne));
        expectOneBelowTheOther(provider.gridFor(nw), provider.gridFor(sw));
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
