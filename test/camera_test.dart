import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

void main() {
  const size = Size(800, 600);
  const berlin = LatLng(52.52, 13.405);

  group('MapViewport', () {
    test('the center of the screen is the camera center', () {
      for (final pitch in [0.0, 30.0, 60.0]) {
        for (final bearing in [0.0, 45.0, -120.0]) {
          final viewport = MapViewport(
            MapCamera(center: berlin, zoom: 14, pitch: pitch, bearing: bearing),
            size,
          );
          final center = viewport.screenToLatLng(const Offset(400, 300))!;
          expect(center.latitude, closeTo(berlin.latitude, 1e-9));
          expect(center.longitude, closeTo(berlin.longitude, 1e-9));
        }
      }
    });

    test('north is up and east is right without bearing', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14),
        size,
      );
      final right = viewport.screenToLatLng(const Offset(700, 300))!;
      final up = viewport.screenToLatLng(const Offset(400, 100))!;
      expect(right.longitude, greaterThan(berlin.longitude));
      expect(right.latitude, closeTo(berlin.latitude, 1e-9));
      expect(up.latitude, greaterThan(berlin.latitude));
      expect(up.longitude, closeTo(berlin.longitude, 1e-9));
    });

    test('a bearing of 90 degrees puts east up', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14, bearing: 90),
        size,
      );
      final up = viewport.screenToLatLng(const Offset(400, 100))!;
      expect(up.longitude, greaterThan(berlin.longitude));
      expect(up.latitude, closeTo(berlin.latitude, 1e-6));
    });

    test('screen and geographic coordinates round-trip', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 15.3, pitch: 50, bearing: 33),
        size,
      );
      for (final point in const [
        Offset(10, 590),
        Offset(400, 300),
        Offset(650, 200),
        Offset(123, 456),
      ]) {
        final position = viewport.screenToLatLng(point)!;
        final back = viewport.latLngToScreen(position)!;
        expect(back.dx, closeTo(point.dx, 1e-4));
        expect(back.dy, closeTo(point.dy, 1e-4));
      }
    });

    test('one zoom level doubles the scale', () {
      final a = MapViewport(const MapCamera(center: berlin, zoom: 10), size);
      final b = MapViewport(const MapCamera(center: berlin, zoom: 11), size);
      expect(a.unitsPerPixel / b.unitsPerPixel, closeTo(2, 1e-12));
      // 512-pixel tiles: the whole world is 512 px wide at zoom 0.
      expect(
        WebMercator.unitsPerPixel(0) * 512,
        closeTo(WebMercator.worldSize, 1e-6),
      );
    });

    test('points above the horizon have no location', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14, pitch: 85),
        size,
      );
      expect(viewport.screenToLatLng(const Offset(400, 5)), isNull);
      expect(viewport.screenToLatLng(const Offset(400, 590)), isNotNull);
    });

    test('a flat view is covered by tiles of its own zoom', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14.4),
        size,
      );
      final tiles = viewport.coverTiles(minZoom: 0, maxZoom: 14);
      expect(tiles, isNotEmpty);
      expect(tiles.every((t) => t.id.z == 14), isTrue);
      expect(tiles.length, lessThanOrEqualTo(12));
      // The tile under the center comes first.
      expect(tiles.first.id, TileId.fromLatLng(berlin, 14));
      // No duplicates.
      expect(tiles.toSet().length, tiles.length);
    });

    test('the cover stops at the deepest zoom of the source', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 18.7),
        size,
      );
      final tiles = viewport.coverTiles(minZoom: 0, maxZoom: 14);
      expect(tiles.every((t) => t.id.z == 14), isTrue);
      expect(tiles.length, lessThanOrEqualTo(4));
    });

    test('a tilted view uses coarser tiles in the distance', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 15, pitch: 75),
        size,
      );
      final tiles = viewport.coverTiles(minZoom: 0, maxZoom: 14);
      final zooms = tiles.map((t) => t.id.z).toSet();
      expect(zooms.length, greaterThan(1));
      expect(tiles.first.id.z, 14);
      expect(tiles.length, lessThanOrEqualTo(96));
      for (var i = 1; i < tiles.length; i++) {
        expect(tiles[i].distance, greaterThanOrEqualTo(tiles[i - 1].distance));
      }
    });

    test('transformAt places a model built in meters', () {
      const camera = MapCamera(center: LatLng(60, 25), zoom: 15);
      final viewport = MapViewport(camera, size);
      // At 60 degrees north a ground meter is two Mercator meters.
      final atCenter = viewport.transformAt(camera.center, altitude: 5);
      final top = atCenter.transformed3(Vector3(0, 10, 0));
      expect(top.x, closeTo(0, 1e-9));
      expect(top.y, closeTo(30, 1e-6));
      expect(top.z, closeTo(0, 1e-9));

      // North of the center is +z. In the model it is -z, as in the engine,
      // and a heading of 90 degrees turns it to the east.
      final north = viewport.transformAt(const LatLng(60.001, 25), heading: 90);
      final origin = north.transformed3(Vector3.zero());
      expect(origin.z, greaterThan(100));
      expect(origin.x, closeTo(0, 1e-6));
      final nose = north.transformed3(Vector3(0, 0, -1)) - origin;
      expect(nose.x, closeTo(2, 1e-3));
      expect(nose.z, closeTo(0, 1e-3));
      final right = north.transformed3(Vector3(1, 0, 0)) - origin;
      expect(right.x, closeTo(0, 1e-3));
      expect(right.z, closeTo(-2, 1e-3));
    });

    test('the world repeats across the antimeridian', () {
      final viewport = MapViewport(
        const MapCamera(center: LatLng(0, 179.9), zoom: 3),
        size,
      );
      final wraps = viewport
          .coverTiles(minZoom: 0, maxZoom: 14)
          .map((t) => t.wrap)
          .toSet();
      expect(wraps, containsAll([0, 1]));
    });
  });

  group('MapController', () {
    MapController attached({MapCamera? camera}) =>
        MapController(camera: camera ?? const MapCamera(center: berlin))
          ..attach(size, minZoom: 0, maxZoom: 22, maxPitch: 60);

    test('zooming keeps the focal point in place', () {
      final controller = attached(
        camera: const MapCamera(center: berlin, zoom: 12, bearing: 20),
      );
      const focal = Offset(620, 140);
      final before = controller.screenToLatLng(focal)!;
      controller.zoomBy(1.7, focal: focal);
      final after = controller.screenToLatLng(focal)!;
      expect(controller.camera.zoom, closeTo(13.7, 1e-12));
      expect(after.latitude, closeTo(before.latitude, 1e-7));
      expect(after.longitude, closeTo(before.longitude, 1e-7));
    });

    test('rotating keeps the focal point in place', () {
      final controller = attached(
        camera: const MapCamera(center: berlin, zoom: 12, pitch: 40),
      );
      const focal = Offset(200, 450);
      final before = controller.screenToLatLng(focal)!;
      controller.rotateBy(75, focal: focal);
      final after = controller.screenToLatLng(focal)!;
      expect(controller.camera.bearing, closeTo(75, 1e-9));
      expect(after.latitude, closeTo(before.latitude, 1e-7));
      expect(after.longitude, closeTo(before.longitude, 1e-7));
    });

    test('dragging moves the ground with the pointer', () {
      final controller = attached();
      const from = Offset(300, 300), to = Offset(420, 260);
      final grabbed = controller.screenToLatLng(from)!;
      controller.drag(from, to);
      final dropped = controller.latLngToScreen(grabbed)!;
      expect(dropped.dx, closeTo(to.dx, 1e-3));
      expect(dropped.dy, closeTo(to.dy, 1e-3));
    });

    test('limits are enforced', () {
      final controller = attached();
      controller.moveTo(zoom: 99, pitch: 89, bearing: 540);
      expect(controller.camera.zoom, 22);
      expect(controller.camera.pitch, 60);
      expect(controller.camera.bearing, closeTo(180, 1e-9));
      controller.moveTo(zoom: -5);
      // Never zoomed out further than one world per screen height.
      expect(controller.camera.zoom, greaterThan(0));
    });

    test('listeners hear about camera changes', () {
      final controller = attached();
      var calls = 0;
      controller.addListener(() => calls++);
      controller.moveTo(zoom: 5);
      expect(calls, 1);
      controller.moveTo(zoom: 5);
      expect(calls, 1, reason: 'nothing changed');
    });

    test('animateTo arrives at its target', () async {
      final controller = attached();
      const paris = LatLng(48.8566, 2.3522);
      var done = false;
      final future = controller
          .animateTo(
            center: paris,
            zoom: 9,
            duration: const Duration(milliseconds: 500),
          )
          .then((_) => done = true);
      expect(controller.isAnimating, isTrue);
      for (var i = 0; i < 40 && controller.isAnimating; i++) {
        controller.tick(1 / 60);
      }
      await future;
      expect(done, isTrue);
      expect(controller.camera.zoom, closeTo(9, 1e-9));
      expect(controller.camera.center.latitude, closeTo(paris.latitude, 1e-9));
      expect(
        controller.camera.center.longitude,
        closeTo(paris.longitude, 1e-9),
      );
    });

    test('flyTo zooms out on the way and arrives', () async {
      final controller = attached(
        camera: const MapCamera(center: berlin, zoom: 13),
      );
      const tokyo = LatLng(35.6762, 139.6503);
      final future = controller.flyTo(center: tokyo, zoom: 13);
      var lowest = 13.0;
      for (var i = 0; i < 2000 && controller.isAnimating; i++) {
        controller.tick(1 / 60);
        if (controller.camera.zoom < lowest) lowest = controller.camera.zoom;
      }
      await future;
      expect(lowest, lessThan(6));
      expect(controller.camera.zoom, closeTo(13, 1e-6));
      expect(controller.camera.center.latitude, closeTo(tokyo.latitude, 1e-6));
      expect(
        controller.camera.center.longitude,
        closeTo(tokyo.longitude, 1e-6),
      );
    });

    test('a new move interrupts a running animation', () async {
      final controller = attached();
      final future = controller.animateTo(zoom: 5);
      controller.tick(0.05);
      controller.moveTo(zoom: 8);
      await future;
      expect(controller.isAnimating, isFalse);
      expect(controller.camera.zoom, 8);
    });

    test('fitBounds shows the whole area', () {
      final controller = attached();
      final bounds = LatLngBounds(
        southwest: const LatLng(47.3, 5.9),
        northeast: const LatLng(55.1, 15.0),
      );
      controller.fitBounds(bounds, duration: Duration.zero);
      final visible = controller.visibleBounds!;
      expect(visible.south, lessThan(bounds.south));
      expect(visible.north, greaterThan(bounds.north));
      expect(visible.west, lessThan(bounds.west));
      expect(visible.east, greaterThan(bounds.east));
      expect(controller.camera.zoom, greaterThan(4));
    });

    test('fitBounds stays at a lowest zoom beyond 18', () {
      const room = LatLng(52.52, 13.4);
      final controller = MapController()
        ..attach(const Size(800, 600), minZoom: 19, maxZoom: 22, maxPitch: 60);
      controller.fitBounds(
        const LatLngBounds(southwest: LatLng(52.51, 13.3), northeast: room),
        duration: Duration.zero,
      );
      expect(controller.camera.zoom, 19);
    });

    test('a highest zoom at which the world is smaller than the map', () {
      final controller = MapController()
        ..attach(const Size(800, 1400), minZoom: 0, maxZoom: 1, maxPitch: 60);
      expect(controller.camera.zoom, 1);
      expect(controller.effectiveMinZoom, 1);
      controller.zoomSmoothlyBy(-1);
      expect(controller.camera.zoom, 1);
    });

    test('a fling coasts and then stops', () {
      final controller = attached();
      final start = controller.camera.center;
      controller.fling(const Offset(900, 0));
      expect(controller.isAnimating, isTrue);
      for (var i = 0; i < 600 && controller.isAnimating; i++) {
        controller.tick(1 / 60);
      }
      expect(controller.isAnimating, isFalse);
      // The ground followed the finger to the right: the center moved west.
      expect(controller.camera.center.longitude, lessThan(start.longitude));
    });
  });
}
