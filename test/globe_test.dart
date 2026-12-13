import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const size = Size(800, 600);
  const earth = WebMercator.earthRadius;

  MapViewport view(
    LatLng center,
    double zoom, {
    double pitch = 0,
    double bearing = 0,
    MapProjection projection = MapProjection.globe,
  }) => MapViewport(
    MapCamera(center: center, zoom: zoom, pitch: pitch, bearing: bearing),
    size,
    projection: projection,
  );

  group('MapGlobe', () {
    test('the map is flat close up, round from afar, and changes between', () {
      const berlin = LatLng(52.5, 13.4);
      MapGlobe at(double zoom) => MapGlobe.of(
        MapCamera(center: berlin, zoom: zoom),
        MapProjection.globe,
      );
      expect(at(12).isFlat, isTrue);
      expect(at(MapGlobe.flatZoom).isFlat, isTrue);
      expect(at(MapGlobe.globeZoom).mix, 1);
      expect(at(1).mix, 1);
      final between = at(5.75).mix;
      expect(between, greaterThan(0));
      expect(between, lessThan(1));
      // Always flat when the app asks for the flat map.
      expect(
        MapGlobe.of(
          const MapCamera(center: berlin, zoom: 1),
          MapProjection.mercator,
        ).isFlat,
        isTrue,
      );
    });

    test('nothing moves where the camera looks', () {
      for (final mix in [0.3, 1.0]) {
        final globe = MapGlobe(mix: mix, latitude: 48);
        final (x, y, z) = globe.bend(0, 0, 0);
        expect(x.abs() + y.abs() + z.abs(), lessThan(1e-6));
      }
    });

    test('the globe has one size wherever it is turned to', () {
      expect(MapGlobe(mix: 1, latitude: 0).radius, earth);
      expect(MapGlobe(mix: 1, latitude: 70).radius, earth);
      // Close up it is as large as the flat map says the Earth is there.
      expect(
        MapGlobe(mix: 1e-9, latitude: 60).radius,
        closeTo(earth / math.cos(math.pi / 3), 1),
      );
    });

    test('places lie where they are on a sphere', () {
      // Looking at 0°N 0°E.
      final globe = MapGlobe(mix: 1, latitude: 0);
      // A quarter turn east along the equator: on the edge, to the east.
      var (x, y, z) = globe.bend(math.pi / 2 * earth, 0, 0);
      expect(x, closeTo(earth, 1));
      expect(y, closeTo(-earth, 1));
      expect(z.abs(), lessThan(1));
      // Half a turn: straight through the Earth.
      (x, y, z) = globe.bend(math.pi * earth, 0, 0);
      expect(x.abs(), lessThan(1));
      expect(y, closeTo(-2 * earth, 1));
      // 60°N on the meridian of the camera.
      final north = (0.5 - WebMercator.yFromLat(60)) * WebMercator.worldSize;
      (x, y, z) = globe.bend(0, 0, north);
      expect(x.abs(), lessThan(1));
      expect(z, closeTo(earth * math.sin(math.pi / 3), 1));
      expect(y, closeTo(earth * (math.cos(math.pi / 3) - 1), 1));
    });

    test('heights stand out from the globe in proportion', () {
      final globe = MapGlobe(mix: 1, latitude: 0);
      // On the flat map heights at 60°N are stretched twofold.
      final north = (0.5 - WebMercator.yFromLat(60)) * WebMercator.worldSize;
      final ground = globe.bend(0, 0, north);
      final peak = globe.bend(0, 2000, north);
      final rise = math.sqrt(
        math.pow(peak.$1 - ground.$1, 2) +
            math.pow(peak.$2 - ground.$2, 2) +
            math.pow(peak.$3 - ground.$3, 2),
      );
      expect(rise, closeTo(1000, 1e-3));
    });

    test('a place found on the sphere is the place that was bent there', () {
      final globe = MapGlobe(mix: 1, latitude: 35);
      for (final (x, z) in [(0.0, 0.0), (2e6, -1e6), (-5e6, 3e6), (8e6, 0.0)]) {
        final (east, up, north) = globe.direction(x, z);
        final back = globe.flatten(east, up, north);
        expect(back.x, closeTo(x, 1e-3));
        expect(back.z, closeTo(z, 1e-3));
      }
    });

    test('a ray from above meets the near side, or misses', () {
      final globe = MapGlobe(mix: 1, latitude: 20);
      final hit = globe.hit(0, 5e6, 0, 0, -1, 0)!;
      expect(hit.x.abs() + hit.z.abs(), lessThan(1e-3));
      expect(globe.hit(0, 5e6, 0, 1, 0, 0), isNull);
      expect(globe.hit(0, 5e6, 0, 0, 1, 0), isNull);
    });

    test('the far side is hidden once the map is round', () {
      final globe = MapGlobe(mix: 1, latitude: 0);
      const eye = 2e7;
      expect(globe.isHidden(0, 0, 0, eye, 0), isFalse);
      expect(globe.isHidden(math.pi / 4 * earth, 0, 0, eye, 0), isFalse);
      // Beyond the horizon and on the other side.
      expect(globe.isHidden(math.pi * 0.6 * earth, 0, 0, eye, 0), isTrue);
      expect(globe.isHidden(math.pi * 0.99 * earth, 0, 0, eye, 0), isTrue);
      // What the flat map repeats beyond half a turn.
      expect(globe.isHidden(math.pi * 1.2 * earth, 0, 0, eye, 0), isTrue);
      // Nothing is hidden while the map is nearly flat.
      expect(
        MapGlobe(
          mix: 0.3,
          latitude: 0,
        ).isHidden(math.pi * 0.9 * earth, 0, 0, eye, 0),
        isFalse,
      );
    });
  });

  group('a viewport on the globe', () {
    const rome = LatLng(41.9, 12.5);

    test('the middle of the screen is the camera center', () {
      for (final zoom in [1.5, 3.0, 5.5, 6.2]) {
        final viewport = view(rome, zoom, pitch: 30, bearing: 40);
        final center = viewport.screenToLatLng(const Offset(400, 300))!;
        expect(center.latitude, closeTo(rome.latitude, 1e-6));
        expect(center.longitude, closeTo(rome.longitude, 1e-6));
        final back = viewport.latLngToScreen(rome)!;
        expect(back.dx, closeTo(400, 1e-6));
        expect(back.dy, closeTo(300, 1e-6));
      }
    });

    test(
      'places and screen points go back and forth, round and in between',
      () {
        // Fully a globe, in the change to the flat map, and tilted.
        for (final (zoom, pitch) in [
          (2.0, 0.0),
          (3.0, 45.0),
          (5.6, 0.0),
          (6.0, 50.0),
        ]) {
          final viewport = view(rome, zoom, pitch: pitch, bearing: 20);
          expect(viewport.globe.isFlat, isFalse);
          for (final point in const [
            Offset(400, 300),
            Offset(300, 250),
            Offset(520, 380),
            Offset(350, 420),
          ]) {
            final place = viewport.screenToLatLng(point);
            expect(place, isNotNull, reason: 'zoom $zoom at $point');
            final back = viewport.latLngToScreen(place!)!;
            expect(back.dx, closeTo(point.dx, 0.5), reason: 'zoom $zoom');
            expect(back.dy, closeTo(point.dy, 0.5), reason: 'zoom $zoom');
          }
        }
      },
    );

    test('beside the globe there is no place', () {
      final viewport = view(rome, 1);
      expect(viewport.screenToLatLng(const Offset(5, 5)), isNull);
      expect(viewport.screenToLatLng(const Offset(400, 300)), isNotNull);
    });

    test('places on the far side are not on screen', () {
      final viewport = view(rome, 2);
      expect(viewport.latLngToScreen(const LatLng(45, 20)), isNotNull);
      // New Zealand, from above Rome.
      expect(viewport.latLngToScreen(const LatLng(-41, 174)), isNull);
    });

    test('on the flat map nothing changes', () {
      final globe = view(rome, 12);
      final flat = view(rome, 12, projection: MapProjection.mercator);
      const point = Offset(123, 456);
      expect(globe.globe.isFlat, isTrue);
      expect(
        globe.screenToLatLng(point)!.latitude,
        flat.screenToLatLng(point)!.latitude,
      );
      // And a flat map stays flat however far out.
      final far = view(rome, 1.5, projection: MapProjection.mercator);
      expect(far.globe.isFlat, isTrue);
      expect(far.screenToLatLng(const Offset(5, 300)), isNotNull);
    });

    test('the tiles of the near side are chosen, each once', () {
      final viewport = view(const LatLng(0, 0), 2);
      final cover = viewport.coverTiles(minZoom: 0, maxZoom: 14);
      final ids = [for (final tile in cover) tile.id];
      expect(ids.toSet().length, greaterThanOrEqualTo(4));
      // Everything in sight is of the zoom of the view.
      expect(ids.every((id) => id.z == 2), isTrue);
      // The tile on the far side (180° away) is left out.
      final lons = {for (final id in ids) id.x};
      expect(lons, containsAll([1, 2]));
      // No tile is drawn in two copies of the world.
      final drawn = <(TileId, int)>{
        for (final tile in cover) (tile.id, tile.wrap),
      };
      expect(drawn.length, cover.length);
    });

    test(
      'across the antimeridian tiles of both copies of the world are used',
      () {
        final viewport = view(const LatLng(0, 179), 3);
        final cover = viewport.coverTiles(minZoom: 0, maxZoom: 14);
        final wraps = {for (final tile in cover) tile.wrap};
        expect(wraps.length, greaterThan(1));
        // Tiles from both sides of the line.
        final columns = {for (final tile in cover) tile.id.x};
        expect(columns, containsAll([0, 7]));
      },
    );

    test('towards the poles coarser tiles do', () {
      final cover = view(
        const LatLng(60, 0),
        5,
      ).coverTiles(minZoom: 0, maxZoom: 14);
      // Far north the flat map's tiles are small on the globe: tiles of a
      // lower zoom are taken there.
      final byRow = <int, int>{};
      for (final tile in cover) {
        byRow[tile.id.z] = (byRow[tile.id.z] ?? 0) + 1;
      }
      expect(byRow.keys.reduce(math.min), lessThan(5));
      expect(cover.length, lessThan(96));
    });

    test('what is in view reaches to the horizon when the globe fits', () {
      final bounds = view(const LatLng(10, 20), 1).visibleBounds;
      expect(bounds.northeast.latitude, greaterThan(60));
      expect(bounds.southwest.latitude, lessThan(-40));
      expect(
        bounds.northeast.longitude - bounds.southwest.longitude,
        greaterThan(120),
      );
      // Closer in it is what the screen shows.
      final close = view(const LatLng(10, 20), 5).visibleBounds;
      expect(close.northeast.latitude, lessThan(40));
      expect(close.southwest.latitude, greaterThan(-20));
    });

    test('the far plane holds the near side of the globe', () {
      final viewport = view(rome, 2);
      expect(
        viewport.farDistance,
        greaterThanOrEqualTo(viewport.distance + earth),
      );
      // Close up it is what it always was.
      final near = view(rome, 14, pitch: 30);
      final flat = view(
        rome,
        14,
        pitch: 30,
        projection: MapProjection.mercator,
      );
      expect(near.farDistance, flat.farDistance);
    });
  });

  group('dragging the globe', () {
    MapController controller(LatLng center, double zoom) => MapController(
      camera: MapCamera(center: center, zoom: zoom),
    )..attach(size, minZoom: 0, maxZoom: 22, maxPitch: 60);

    test('the place that was grabbed stays under the pointer', () {
      for (final zoom in [2.0, 4.0, 5.8]) {
        final map = controller(const LatLng(40, 10), zoom);
        const from = Offset(420, 340), to = Offset(330, 370);
        final grabbed = map.viewport!.screenToLatLng(from)!;
        map.drag(from, to);
        final now = map.viewport!.latLngToScreen(grabbed)!;
        expect(now.dx, closeTo(to.dx, 3), reason: 'zoom $zoom');
        expect(now.dy, closeTo(to.dy, 3), reason: 'zoom $zoom');
      }
    });

    test('a pointer beside the globe drags nothing', () {
      final map = controller(const LatLng(40, 10), 1);
      final before = map.camera.center;
      map.drag(const Offset(5, 5), const Offset(100, 100));
      expect(map.camera.center.latitude, before.latitude);
      expect(map.camera.center.longitude, before.longitude);
    });

    test('zooming keeps the place under the pointer', () {
      final map = controller(const LatLng(40, 10), 3);
      const focal = Offset(480, 250);
      final place = map.viewport!.screenToLatLng(focal)!;
      map.zoomBy(0.5, focal: focal);
      final now = map.viewport!.latLngToScreen(place)!;
      expect(now.dx, closeTo(focal.dx, 6));
      expect(now.dy, closeTo(focal.dy, 6));
    });
  });

  test('tiles shown on the globe are cut finely enough to bend', () {
    expect(globeTileCells(0), greaterThanOrEqualTo(32));
    expect(globeTileCells(4), greaterThanOrEqualTo(16));
    expect(globeTileCells(6), greaterThan(0));
    // From here on the map is always flat.
    expect(globeTileCells(7), 0);
    expect(MapGlobe.flatZoom, lessThan(7));
  });
}
