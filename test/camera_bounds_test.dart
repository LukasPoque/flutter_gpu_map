import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/camera/camera_bounds.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const size = Size(800, 600);
  // About 27 by 22 km; at zoom 12 a view of 800 by 600 pixels is about a
  // third of it wide.
  const city = LatLngBounds(
    southwest: LatLng(52.4, 13.2),
    northeast: LatLng(52.6, 13.6),
  );
  const berlin = LatLng(52.52, 13.405);
  // A tenth of a millimeter of the world, in normalized Mercator.
  const tolerance = 1e-11;

  // Normalized Mercator under a point of the screen, on the flat map.
  ({double x, double y}) mercatorAt(MapViewport view, Offset point) {
    final s = view.screenToScene(point)!;
    return (
      x: view.centerX + s.x / WebMercator.worldSize,
      y: view.centerY - s.z / WebMercator.worldSize,
    );
  }

  // The area of [bounds] in normalized Mercator, the east edge unwrapped
  // across the antimeridian.
  ({double west, double east, double north, double south}) areaOf(
    LatLngBounds bounds,
  ) {
    final west = WebMercator.xFromLng(bounds.west);
    var east = WebMercator.xFromLng(bounds.east);
    if (east < west) east += 1;
    return (
      west: west,
      east: east,
      north: WebMercator.yFromLat(bounds.north),
      south: WebMercator.yFromLat(bounds.south),
    );
  }

  // The edges of the box around the corners of the widget, as the camera
  // of [controller] shows it looking straight down, on the flat map; x in
  // the copy of the world nearest to [bounds].
  ({double west, double east, double north, double south}) viewOf(
    MapController controller,
    LatLngBounds bounds,
  ) {
    final size = controller.size!;
    final view = MapViewport(
      controller.camera.copyWith(pitch: 0),
      size,
      padding: controller.padding,
      projection: MapProjection.mercator,
    );
    final area = areaOf(bounds);
    var west = double.infinity, east = -double.infinity;
    var north = double.infinity, south = -double.infinity;
    for (final corner in [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ]) {
      final p = mercatorAt(view, corner);
      var x = p.x;
      double away(double v) => v < area.west
          ? area.west - v
          : v > area.east
          ? v - area.east
          : 0;
      for (final other in [p.x + 1, p.x - 1]) {
        if (away(other) < away(x)) x = other;
      }
      west = math.min(west, x);
      east = math.max(east, x);
      north = math.min(north, p.y);
      south = math.max(south, p.y);
    }
    return (west: west, east: east, north: north, south: south);
  }

  void expectInside(
    MapController controller,
    LatLngBounds bounds, {
    String reason = '',
  }) {
    final view = viewOf(controller, bounds);
    final area = areaOf(bounds);
    expect(
      view.west,
      greaterThanOrEqualTo(area.west - tolerance),
      reason: 'west $reason',
    );
    expect(
      view.east,
      lessThanOrEqualTo(area.east + tolerance),
      reason: 'east $reason',
    );
    expect(
      view.north,
      greaterThanOrEqualTo(area.north - tolerance),
      reason: 'north $reason',
    );
    expect(
      view.south,
      lessThanOrEqualTo(area.south + tolerance),
      reason: 'south $reason',
    );
  }

  MapController bounded({
    LatLngBounds? bounds = city,
    CameraBoundsMode mode = CameraBoundsMode.view,
    MapCamera camera = const MapCamera(center: berlin, zoom: 12),
    EdgeInsets padding = EdgeInsets.zero,
    Size size = size,
    double maxZoom = 22,
    MapProjection projection = MapProjection.mercator,
  }) {
    final controller = MapController(camera: camera)
      ..projection = projection
      ..padding = padding
      ..attach(
        size,
        minZoom: 0,
        maxZoom: maxZoom,
        maxPitch: 60,
        bounds: bounds,
        boundsMode: mode,
      );
    addTearDown(controller.dispose);
    return controller;
  }

  group('the reach of a view', () {
    test('is half the widget each way without padding, north up', () {
      final reach = ViewReach(size, EdgeInsets.zero, 0);
      expect(reach.west, 400);
      expect(reach.east, 400);
      expect(reach.north, 300);
      expect(reach.south, 300);
    });

    test('follows the padding: the whole widget, from the camera center', () {
      // The center is drawn at (500, 150).
      final reach = ViewReach(
        size,
        const EdgeInsets.only(left: 200, bottom: 300),
        0,
      );
      expect(reach.west, 500);
      expect(reach.east, 300);
      expect(reach.north, 150);
      expect(reach.south, 450);
    });

    test('turns with the bearing', () {
      // East up: the right of the screen is south, its top is east.
      final east = ViewReach(
        size,
        const EdgeInsets.only(left: 200, bottom: 300),
        90,
      );
      expect(east.east, closeTo(150, 1e-9));
      expect(east.west, closeTo(450, 1e-9));
      expect(east.south, closeTo(300, 1e-9));
      expect(east.north, closeTo(500, 1e-9));
      // Turned by 45 degrees, the box around the widget is wider.
      final turned = ViewReach(size, EdgeInsets.zero, 45);
      final diagonal = (400 + 300) / math.sqrt2;
      expect(turned.west, closeTo(diagonal, 1e-9));
      expect(turned.east, closeTo(diagonal, 1e-9));
      expect(turned.north, closeTo(diagonal, 1e-9));
      expect(turned.south, closeTo(diagonal, 1e-9));
    });
  });

  group('the area of the camera', () {
    test('unwraps an area across the antimeridian', () {
      const fiji = LatLngBounds(
        southwest: LatLng(-20, 170),
        northeast: LatLng(-10, -170),
      );
      final area = CameraArea(fiji);
      expect(area.west, closeTo(350 / 360, 1e-12));
      expect(area.east, closeTo(370 / 360, 1e-12));
      expect(area.allAround, isFalse);
      // The same area with its east edge past 180.
      final past = CameraArea(
        const LatLngBounds(
          southwest: LatLng(-20, 170),
          northeast: LatLng(-10, 190),
        ),
      );
      expect(past.west, closeTo(area.west, 1e-12));
      expect(past.east, closeTo(area.east, 1e-12));
    });

    test('of 360 degrees keeps the longitude free', () {
      final area = CameraArea(
        const LatLngBounds(
          southwest: LatLng(-60, -180),
          northeast: LatLng(60, 180),
        ),
      );
      expect(area.allAround, isTrue);
      final kept = area.keep(
        0.999,
        0.5,
        3,
        ViewReach(size, EdgeInsets.zero, 0),
      );
      expect(kept.x, 0.999);
    });

    test('needs the highest zoom when it has no width', () {
      final area = CameraArea(
        const LatLngBounds(southwest: berlin, northeast: berlin),
      );
      expect(
        area.fitZoom(ViewReach(size, EdgeInsets.zero, 0)),
        double.infinity,
      );
    });
  });

  group('a view kept in its area', () {
    test('is the default of the controller and of the map', () {
      expect(MapController().boundsMode, CameraBoundsMode.view);
      expect(const GpuMap().cameraBoundsMode, CameraBoundsMode.view);
    });

    test('a camera outside moves until the view touches the edges', () {
      final controller = bounded();
      controller.moveTo(center: const LatLng(48.1, 11.5));
      expectInside(controller, city);
      final view = viewOf(controller, city);
      final area = areaOf(city);
      expect(view.west, closeTo(area.west, tolerance));
      expect(view.south, closeTo(area.south, tolerance));
      expect(controller.camera.zoom, 12);

      controller.moveTo(center: const LatLng(60, 20));
      expect(viewOf(controller, city).east, closeTo(area.east, tolerance));
      expect(viewOf(controller, city).north, closeTo(area.north, tolerance));
    });

    test('inside, the camera is kept exactly as given', () {
      final controller = bounded();
      controller.moveTo(center: const LatLng(52.5, 13.4), zoom: 12.5);
      expect(controller.camera.center, const LatLng(52.5, 13.4));
      expect(controller.camera.zoom, 12.5);
    });

    test('never shows past the area, at any bearing and from anywhere', () {
      final controller = bounded();
      for (final bearing in const [0.0, 30.0, 90.0, 135.0, 180.0, -60.0]) {
        for (final center in const [
          LatLng(52.4, 13.2),
          LatLng(52.6, 13.6),
          LatLng(52.4, 13.6),
          LatLng(52.6, 13.2),
          LatLng(70, -100),
          LatLng(-30, 150),
        ]) {
          controller.moveTo(center: center, bearing: bearing, zoom: 12);
          expectInside(controller, city, reason: '$bearing $center');
          expect(controller.camera.bearing, closeTo(bearing, 1e-9));
        }
      }
    });

    test('tilting moves neither the center nor the zoom', () {
      final controller = bounded();
      controller.moveTo(center: const LatLng(52.4, 13.2));
      final flat = controller.camera;
      controller.pitchBy(55);
      expect(controller.camera.pitch, 55);
      expect(controller.camera.center, flat.center);
      expect(controller.camera.zoom, flat.zoom);
    });

    test('zooms in where the area is smaller than the view', () {
      const block = LatLngBounds(
        southwest: LatLng(52.5, 13.4),
        northeast: LatLng(52.51, 13.41),
      );
      final controller = bounded(bounds: block);
      controller.moveTo(zoom: 10);
      expect(controller.camera.zoom, greaterThan(15));
      expectInside(controller, block);
      // The view is as wide as the area: it fits exactly.
      final view = viewOf(controller, block);
      final area = areaOf(block);
      expect(view.west, closeTo(area.west, tolerance));
      expect(view.east, closeTo(area.east, tolerance));
      expect(controller.effectiveMinZoom, controller.camera.zoom);
    });

    test('an area smaller than the view at the highest zoom lies in the '
        'middle of the widget', () {
      const spot = LatLngBounds(
        southwest: LatLng(52.5, 13.4),
        northeast: LatLng(52.5001, 13.4001),
      );
      for (final padding in const [
        EdgeInsets.zero,
        EdgeInsets.only(bottom: 300, left: 100),
      ]) {
        final controller = bounded(bounds: spot, maxZoom: 14, padding: padding);
        controller.moveTo(center: const LatLng(40, 0), zoom: 3);
        expect(controller.camera.zoom, 14);
        final middle = controller.screenToLatLng(const Offset(400, 300))!;
        expect(middle.latitude, closeTo(52.50005, 1e-9), reason: '$padding');
        expect(middle.longitude, closeTo(13.40005, 1e-9), reason: '$padding');
      }
    });

    test(
      'with padding the whole widget stays inside, the covered part too',
      () {
        // A sheet over the lower half and a panel on the left: the camera
        // center is drawn at (500, 150).
        const padding = EdgeInsets.only(left: 200, bottom: 300);
        final controller = bounded(padding: padding);
        final perPixel = 1 / (WebMercator.tileSize * math.pow(2.0, 12));
        final area = areaOf(city);
        for (final center in const [
          LatLng(40, 0),
          LatLng(60, 30),
          LatLng(52.5, 13.4),
        ]) {
          controller.moveTo(center: center);
          expectInside(controller, city, reason: '$center');
        }
        // Far to the south west: the bottom of the widget is on the south
        // edge, the center 450 pixels north of it.
        controller.moveTo(center: const LatLng(40, 0));
        final p = WebMercator.project(controller.camera.center);
        expect(p.y, closeTo(area.south - 450 * perPixel, tolerance));
        expect(p.x, closeTo(area.west + 500 * perPixel, tolerance));
      },
    );

    test('turning near the limit zooms in a little and keeps the view '
        'inside', () {
      final controller = bounded();
      controller.moveTo(zoom: 0);
      final fit = controller.camera.zoom;
      expect(fit, controller.effectiveMinZoom);
      controller.rotateBy(40, focal: const Offset(600, 200));
      expect(controller.camera.zoom, greaterThan(fit));
      expect(controller.camera.zoom, lessThan(fit + 1));
      expectInside(controller, city);
      // Zooming out stops at the limit of the new bearing.
      controller.zoomBy(-1, focal: const Offset(100, 100));
      expect(
        controller.camera.zoom,
        closeTo(controller.effectiveMinZoom, 1e-12),
      );
      expectInside(controller, city);
    });

    test('the zoom does not go below where the view fits', () {
      final controller = bounded();
      controller.moveTo(zoom: 0);
      final fit = controller.camera.zoom;
      // Wider than tall: the width decides.
      final width = areaOf(city).east - areaOf(city).west;
      expect(fit, closeTo(math.log(800 / (512 * width)) / math.ln2, 1e-9));
      controller.zoomBy(-0.5);
      expect(controller.camera.zoom, fit);
      controller.zoomBy(-0.5, focal: const Offset(20, 580));
      expect(controller.camera.zoom, fit);
      expectInside(controller, city);
    });

    test('the scroll wheel stops at the limit', () {
      final controller = bounded();
      controller.moveTo(zoom: 11);
      controller.zoomSmoothlyBy(-3, focal: const Offset(700, 500));
      for (var i = 0; i < 200 && controller.isAnimating; i++) {
        controller.tick(0.016);
        expectInside(controller, city);
      }
      expect(controller.isAnimating, isFalse);
      expect(
        controller.camera.zoom,
        closeTo(controller.effectiveMinZoom, 1e-3),
      );
    });

    // The right edge of the widget on the east edge of the area, at zoom 12.
    MapController onEastEdge() {
      final controller = bounded();
      final perPixel = 1 / (WebMercator.tileSize * math.pow(2.0, 12));
      controller.moveTo(
        center: WebMercator.unproject(
          areaOf(city).east - 400 * perPixel,
          WebMercator.yFromLat(52.5),
        ),
      );
      return controller;
    }

    test('zooming out around a point keeps the ground under it where the '
        'area allows', () {
      final controller = onEastEdge();
      const focal = Offset(800, 300);
      final east = areaOf(city).east;
      expect(mercatorAt(controller.viewport!, focal).x, closeTo(east, 1e-11));
      // Half a level out around the right edge: the view grows to the
      // west only, and the right edge can stay where it is.
      controller.zoomBy(-0.5, focal: focal);
      expect(controller.camera.zoom, 11.5);
      expect(mercatorAt(controller.viewport!, focal).x, closeTo(east, 1e-9));
      expectInside(controller, city);
    });

    test('the scroll wheel at the edge keeps the view on the edge', () {
      final controller = onEastEdge();
      controller.zoomSmoothlyBy(-1, focal: const Offset(790, 300));
      for (var i = 0; i < 200 && controller.isAnimating; i++) {
        controller.tick(0.016);
        expectInside(controller, city);
      }
      // Zoomed out around a point 10 pixels from the right edge, the view
      // reaches past the edge at every step and is kept on it.
      expect(viewOf(controller, city).east, closeTo(areaOf(city).east, 1e-9));
    });

    test('turning around a point at the edge moves the view no further '
        'than the area asks', () {
      final controller = onEastEdge();
      // Turned around the left edge, the turned widget reaches 40 pixels
      // past the east edge of the area: it is moved back onto it, not
      // further.
      controller.rotateBy(10, focal: const Offset(0, 300));
      expect(viewOf(controller, city).east, closeTo(areaOf(city).east, 1e-9));
      expectInside(controller, city);
    });

    test('a fling against the edge ends there', () {
      final controller = bounded();
      final area = areaOf(city);
      final perPixel = 1 / (WebMercator.tileSize * math.pow(2.0, 12));
      // The east edge of the view 20 pixels from the east edge.
      controller.moveTo(
        center: WebMercator.unproject(
          area.east - 420 * perPixel,
          WebMercator.yFromLat(52.5),
        ),
      );
      // The finger threw the map to the left: the view goes east.
      controller.fling(const Offset(-3000, 0));
      var ticks = 0;
      while (controller.isAnimating && ticks < 100) {
        controller.tick(0.016);
        ticks++;
      }
      expect(ticks, lessThan(5), reason: 'it stops at the edge');
      expect(viewOf(controller, city).east, closeTo(area.east, tolerance));
      expectInside(controller, city);
    });

    test('a fling along the edge goes on along it', () {
      final controller = bounded();
      controller.moveTo(center: const LatLng(52.5, 20));
      final before = controller.camera.center;
      // To the left and down: the view goes east, against the edge, and
      // north, along it.
      controller.fling(const Offset(-2000, 1000));
      controller.tick(0.016);
      controller.tick(0.016);
      controller.tick(0.016);
      expect(controller.isAnimating, isTrue);
      expect(controller.camera.center.latitude, greaterThan(before.latitude));
      expect(controller.camera.center.longitude, before.longitude);
    });

    test('animateTo, flyTo, jumpTo and fitBounds end inside', () async {
      final controller = bounded();
      Future<void> run(Future<void> move) async {
        for (var i = 0; i < 200 && controller.isAnimating; i++) {
          controller.tick(0.05);
          expectInside(controller, city);
        }
        await move;
      }

      await run(controller.animateTo(center: const LatLng(40, 0), zoom: 8));
      expectInside(controller, city, reason: 'animateTo');
      await run(
        controller.flyTo(center: const LatLng(60, 30), zoom: 13, bearing: 30),
      );
      expectInside(controller, city, reason: 'flyTo');
      controller.jumpTo(const MapCamera(center: LatLng(0, 0), zoom: 1));
      expectInside(controller, city, reason: 'jumpTo');
      await run(
        controller.fitBounds(
          const LatLngBounds(
            southwest: LatLng(47, 6),
            northeast: LatLng(55, 15),
          ),
        ),
      );
      expectInside(controller, city, reason: 'fitBounds');
    });

    test(
      'an animation that brings a padding keeps in with it at the end',
      () async {
        final controller = bounded();
        const sheet = EdgeInsets.only(bottom: 400);
        final done = controller.animateTo(
          center: const LatLng(52.4, 13.4),
          padding: sheet,
          duration: const Duration(milliseconds: 300),
        );
        for (var i = 0; i < 10 && controller.isAnimating; i++) {
          controller.tick(0.05);
        }
        await done;
        expect(controller.padding, sheet);
        expectInside(controller, city);
        // On the south edge: the end was kept in with the new padding.
        final view = viewOf(controller, city);
        expect(view.south, closeTo(areaOf(city).south, tolerance));
      },
    );

    test('clamping again changes nothing', () {
      final controller = bounded(
        padding: const EdgeInsets.only(left: 120, top: 40),
      );
      var heard = 0;
      controller.addListener(() => heard++);
      for (final camera in const [
        MapCamera(center: LatLng(48.1, 11.5), zoom: 12, bearing: 33),
        MapCamera(center: LatLng(60, 30), zoom: 3, bearing: -100),
        MapCamera(center: LatLng(52.45, 13.3), zoom: 14),
      ]) {
        controller.jumpTo(camera);
        final kept = controller.camera;
        heard = 0;
        controller.jumpTo(kept);
        expect(controller.camera, kept);
        expect(heard, 0, reason: '$camera');
      }
    });

    test('a new area, mode, size or padding moves the camera back in', () {
      final controller = bounded(mode: CameraBoundsMode.center);
      controller.moveTo(center: const LatLng(52.4, 13.2));
      // Only the center is kept in: the view reaches past the corner.
      expect(controller.camera.center, const LatLng(52.4, 13.2));
      expect(viewOf(controller, city).west, lessThan(areaOf(city).west));

      void attach({
        LatLngBounds? bounds = city,
        CameraBoundsMode mode = CameraBoundsMode.view,
        Size size = size,
      }) => controller.attach(
        size,
        minZoom: 0,
        maxZoom: 22,
        maxPitch: 60,
        bounds: bounds,
        boundsMode: mode,
      );

      attach();
      expect(controller.boundsMode, CameraBoundsMode.view);
      expectInside(controller, city, reason: 'mode');

      const smaller = LatLngBounds(
        southwest: LatLng(52.45, 13.3),
        northeast: LatLng(52.55, 13.5),
      );
      attach(bounds: smaller);
      expectInside(controller, smaller, reason: 'area');

      attach(bounds: smaller, size: const Size(1600, 1200));
      expectInside(controller, smaller, reason: 'size');

      controller.padding = const EdgeInsets.only(top: 500, left: 700);
      expectInside(controller, smaller, reason: 'padding');
    });

    test('an area across the antimeridian', () {
      const fiji = LatLngBounds(
        southwest: LatLng(-20, 170),
        northeast: LatLng(-10, -170),
      );
      final controller = bounded(
        bounds: fiji,
        camera: const MapCamera(center: LatLng(-15, 179), zoom: 7),
      );
      // Inside, on both sides of the antimeridian.
      expect(controller.camera.center, const LatLng(-15, 179));
      controller.moveTo(center: const LatLng(-15, -175));
      expect(controller.camera.center, const LatLng(-15, -175));
      // Dragged east across the antimeridian, the map goes on.
      controller.moveTo(center: const LatLng(-15, 179.9));
      controller.drag(const Offset(400, 300), const Offset(200, 300));
      expect(controller.camera.center.longitude, lessThan(-179));
      expectInside(controller, fiji);
      // From outside, to the nearest edge, the longitude wrapped.
      for (final (center, edge) in const [
        (LatLng(-15, 160), 'west'),
        (LatLng(-15, -160), 'east'),
        (LatLng(-15, 0), 'any'),
      ]) {
        controller.moveTo(center: center);
        expectInside(controller, fiji, reason: '$center');
        final longitude = controller.camera.center.longitude;
        expect(longitude, inInclusiveRange(-180, 180));
        final view = viewOf(controller, fiji);
        final area = areaOf(fiji);
        if (edge == 'west') expect(view.west, closeTo(area.west, tolerance));
        if (edge == 'east') expect(view.east, closeTo(area.east, tolerance));
      }
      // Turned, it stays inside as well.
      controller.moveTo(center: const LatLng(-25, 165), bearing: 70);
      expectInside(controller, fiji);
    });

    test('an area all around the world keeps only the latitude', () {
      const band = LatLngBounds(
        southwest: LatLng(-60, -180),
        northeast: LatLng(60, 180),
      );
      final controller = bounded(
        bounds: band,
        camera: const MapCamera(center: LatLng(0, 179.9), zoom: 8),
      );
      expect(controller.camera.center, const LatLng(0, 179.9));
      controller.moveTo(center: const LatLng(80, -179.9));
      expect(controller.camera.center.longitude, closeTo(-179.9, 1e-9));
      final view = viewOf(controller, band);
      expect(view.north, closeTo(areaOf(band).north, tolerance));
    });

    test('on the globe the view of the flat map is kept inside', () {
      const europe = LatLngBounds(
        southwest: LatLng(35, -10),
        northeast: LatLng(70, 40),
      );
      final controller = bounded(
        bounds: europe,
        projection: MapProjection.globe,
        camera: const MapCamera(center: LatLng(50, 10), zoom: 1),
      );
      // The area is wider than a view at zoom 3.5 is: still a globe.
      final zoom = controller.camera.zoom;
      expect(zoom, greaterThan(3));
      expect(zoom, lessThan(5));
      final view = controller.viewport!;
      expect(view.globe.isFlat, isFalse);
      expectInside(controller, europe);
      // Places on the globe are found and drags keep in.
      expect(view.screenToLatLng(const Offset(400, 300)), isNotNull);
      for (var i = 0; i < 10; i++) {
        controller.drag(const Offset(400, 300), const Offset(500, 380));
      }
      expectInside(controller, europe);
      // A city keeps the zoom above the globe.
      final cities = bounded(projection: MapProjection.globe);
      cities.moveTo(zoom: 2);
      expect(cities.camera.zoom, greaterThan(6.5));
      expect(cities.viewport!.globe.isFlat, isTrue);
    });
  });

  group('center mode', () {
    test('keeps the center in an area across the antimeridian', () {
      for (final bounds in const [
        LatLngBounds(southwest: LatLng(-20, 170), northeast: LatLng(-10, 190)),
        LatLngBounds(southwest: LatLng(-20, 170), northeast: LatLng(-10, -170)),
      ]) {
        final controller = bounded(
          bounds: bounds,
          mode: CameraBoundsMode.center,
          camera: const MapCamera(center: LatLng(-15, 175), zoom: 7),
        );
        // Inside, on both sides of the antimeridian: kept as given.
        expect(controller.camera.center, const LatLng(-15, 175));
        controller.moveTo(center: const LatLng(-15, -175));
        expect(controller.camera.center, const LatLng(-15, -175));
        // Outside: to the nearest edge.
        controller.moveTo(center: const LatLng(-15, 160));
        expect(controller.camera.center, const LatLng(-15, 170));
        controller.moveTo(center: const LatLng(-15, -160));
        expect(controller.camera.center.longitude, closeTo(-170, 1e-9));
        controller.moveTo(center: const LatLng(-30, 179));
        expect(controller.camera.center, const LatLng(-20, 179));
      }
    });

    test('keeps the center in the area, at its nearest edge across the '
        'antimeridian', () {
      // An area east of the antimeridian: a center just west of it is
      // nearest to the west edge, -180, not to the east edge.
      final controller = bounded(
        bounds: const LatLngBounds(
          southwest: LatLng(-20, -180),
          northeast: LatLng(-10, -170),
        ),
        mode: CameraBoundsMode.center,
        camera: const MapCamera(center: LatLng(-15, -175), zoom: 7),
      );
      controller.moveTo(center: const LatLng(-15, 179));
      expect(controller.camera.center.longitude.abs(), closeTo(180, 1e-9));
    });

    test('keeps only the center inside, as before', () {
      final controller = bounded(mode: CameraBoundsMode.center);
      controller.moveTo(center: const LatLng(48.1, 11.5), zoom: 3);
      expect(controller.camera.center, const LatLng(52.4, 13.2));
      expect(controller.camera.zoom, 3);
      expect(controller.effectiveMinZoom, lessThan(1));
    });
  });

  group('GpuMap.cameraBoundsMode', () {
    final offline = MockClient((_) async => http.Response('', 404));

    Widget map(
      MapController controller, {
      LatLngBounds? bounds = city,
      CameraBoundsMode mode = CameraBoundsMode.view,
      EdgeInsets? padding,
    }) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 800,
          height: 600,
          child: GpuMap(
            controller: controller,
            cameraBounds: bounds,
            cameraBoundsMode: mode,
            padding: padding,
            layers: [VectorTileLayer(httpClient: offline)],
          ),
        ),
      ),
    );

    MapController controllerAt(LatLng center, {double zoom = 12}) {
      final controller = MapController(
        camera: MapCamera(center: center, zoom: zoom),
      );
      addTearDown(controller.dispose);
      return controller;
    }

    testWidgets('changes of the area, the mode and the padding keep the '
        'view inside', (tester) async {
      final controller = controllerAt(const LatLng(48.1, 11.5));
      await tester.pumpWidget(map(controller, bounds: null));
      expect(controller.camera.center, const LatLng(48.1, 11.5));
      await tester.pumpWidget(map(controller));
      expectInside(controller, city);
      await tester.pumpWidget(map(controller, mode: CameraBoundsMode.center));
      expect(controller.boundsMode, CameraBoundsMode.center);
      controller.moveTo(center: const LatLng(52.4, 13.2));
      expect(controller.camera.center, const LatLng(52.4, 13.2));
      await tester.pumpWidget(map(controller));
      expectInside(controller, city);
      await tester.pumpWidget(
        map(controller, padding: const EdgeInsets.only(bottom: 300)),
      );
      expectInside(controller, city);
    });

    testWidgets('a camera moved by a new area is reported after the build', (
      tester,
    ) async {
      final controller = controllerAt(const LatLng(48.1, 11.5));
      final heard = <MapCamera>[];
      Widget reporting({LatLngBounds? bounds}) => Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 800,
          height: 600,
          child: GpuMap(
            controller: controller,
            cameraBounds: bounds,
            onCameraChanged: heard.add,
            layers: [VectorTileLayer(httpClient: offline)],
          ),
        ),
      );
      await tester.pumpWidget(reporting());
      expect(heard, isEmpty);
      await tester.pumpWidget(reporting(bounds: city));
      expect(tester.takeException(), isNull);
      expect(heard, [controller.camera]);
      expectInside(controller, city);
      // The same area again moves nothing and reports nothing.
      await tester.pumpWidget(reporting(bounds: city));
      expect(heard, hasLength(1));
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets('a controller disposed before it was told is left alone', (
      tester,
    ) async {
      final controller = MapController(
        camera: const MapCamera(center: LatLng(48.1, 11.5), zoom: 12),
      );
      controller.attach(
        size,
        minZoom: 0,
        maxZoom: 22,
        maxPitch: 60,
        bounds: city,
      );
      controller.dispose();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('a drag against the edge stops there, without jitter', (
      tester,
    ) async {
      final controller = controllerAt(const LatLng(52.5, 13.5));
      await tester.pumpWidget(map(controller));
      final area = areaOf(city);
      final gesture = await tester.startGesture(const Offset(600, 300));
      await gesture.moveBy(const Offset(-60, 0));
      var last = viewOf(controller, city).east;
      // To the left in small steps: the map goes east, up to the edge.
      for (var i = 0; i < 80; i++) {
        await gesture.moveBy(const Offset(-7, 1));
        await tester.pump(const Duration(milliseconds: 16));
        final east = viewOf(controller, city).east;
        expect(east, greaterThanOrEqualTo(last - tolerance), reason: 'step $i');
        expect(east, lessThanOrEqualTo(area.east + tolerance));
        last = east;
      }
      expect(last, closeTo(area.east, tolerance));
      // Back to the right: the map follows at once.
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewOf(controller, city).east, lessThan(area.east - 1e-6));
      await gesture.up();
      await tester.pumpAndSettle();
      expectInside(controller, city);
    });

    testWidgets('a fling ends at the edge', (tester) async {
      final controller = controllerAt(const LatLng(52.5, 13.5));
      await tester.pumpWidget(map(controller));
      await tester.fling(find.byType(GpuMap), const Offset(-300, 0), 3000);
      await tester.pump();
      // It runs into the edge within a few frames and stops there.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.isAnimating, isFalse);
      expect(
        viewOf(controller, city).east,
        closeTo(areaOf(city).east, tolerance),
      );
    });

    testWidgets('pinching and the wheel stop zooming out at the limit', (
      tester,
    ) async {
      final controller = controllerAt(berlin, zoom: 11);
      await tester.pumpWidget(map(controller));
      // The wheel, far out.
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(700, 500)));
      for (var i = 0; i < 4; i++) {
        await tester.sendEventToBinding(mouse.scroll(const Offset(0, 300)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(controller.isAnimating, isFalse);
      expect(
        controller.camera.zoom,
        closeTo(controller.effectiveMinZoom, 1e-3),
      );
      expectInside(controller, city);

      // Two fingers that close in.
      controller.moveTo(zoom: 11.5);
      final a = await tester.startGesture(const Offset(200, 300), pointer: 5);
      final b = await tester.startGesture(const Offset(600, 300), pointer: 6);
      for (var i = 0; i < 10; i++) {
        await a.moveBy(const Offset(15, 2));
        await b.moveBy(const Offset(-15, 2));
        await tester.pump(const Duration(milliseconds: 16));
        expectInside(controller, city);
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(
        controller.camera.zoom,
        closeTo(controller.effectiveMinZoom, 1e-9),
      );
      expectInside(controller, city);
    });

    testWidgets('the keyboard pans and turns inside', (tester) async {
      final controller = controllerAt(const LatLng(52.5, 13.5));
      await tester.pumpWidget(map(controller));
      await tester.tap(find.byType(GpuMap), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expectInside(controller, city);
      }
      expect(
        viewOf(controller, city).east,
        closeTo(areaOf(city).east, tolerance),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expectInside(controller, city);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(controller.camera.bearing, closeTo(45, 1e-6));
    });
  });

  group('the world limits with padding', () {
    // A sheet over the lower half: the camera center is drawn at y 150.
    const sheet = EdgeInsets.only(bottom: 300);

    MapController attached(EdgeInsets padding, MapCamera camera) {
      final controller = MapController(camera: camera)
        ..projection = MapProjection.mercator
        ..padding = padding
        ..attach(size, minZoom: 0, maxZoom: 22, maxPitch: 60);
      addTearDown(controller.dispose);
      return controller;
    }

    test('at the lowest zoom the widget shows the whole height of the '
        'world', () {
      final controller = attached(
        sheet,
        const MapCamera(center: LatLng(0, 0), zoom: 0),
      );
      final view = controller.viewport!;
      expect(
        controller.camera.zoom,
        closeTo(controller.effectiveMinZoom, 1e-12),
      );
      expect(mercatorAt(view, const Offset(400, 0)).y, closeTo(0, 1e-9));
      expect(mercatorAt(view, const Offset(400, 600)).y, closeTo(1, 1e-9));
    });

    test('the lowest zoom is the same with and without padding', () {
      final plain = attached(
        EdgeInsets.zero,
        const MapCamera(center: LatLng(0, 0), zoom: 0),
      );
      final padded = attached(
        sheet,
        const MapCamera(center: LatLng(0, 0), zoom: 0),
      );
      expect(padded.effectiveMinZoom, plain.effectiveMinZoom);
    });

    test('the top and the bottom of the widget stop at the edges of the '
        'world', () {
      for (final padding in const [
        sheet,
        EdgeInsets.only(top: 200),
        EdgeInsets.only(top: 100, bottom: 250, left: 300),
      ]) {
        final controller = attached(
          padding,
          const MapCamera(center: LatLng(0, 0), zoom: 2),
        );
        controller.moveTo(center: const LatLng(85, 0));
        var view = controller.viewport!;
        expect(
          mercatorAt(view, const Offset(400, 0)).y,
          closeTo(0, 1e-9),
          reason: 'north, $padding',
        );
        controller.moveTo(center: const LatLng(-85, 0));
        view = controller.viewport!;
        expect(
          mercatorAt(view, const Offset(400, 600)).y,
          closeTo(1, 1e-9),
          reason: 'south, $padding',
        );
      }
    });

    test('without padding nothing changes', () {
      final controller = attached(
        EdgeInsets.zero,
        const MapCamera(center: LatLng(0, 0), zoom: 2),
      );
      controller.moveTo(center: const LatLng(85, 10));
      // Half the height above the center.
      final half = 300 * WebMercator.unitsPerPixel(2) / WebMercator.worldSize;
      expect(
        WebMercator.project(controller.camera.center).y,
        closeTo(half, 1e-12),
      );
    });

    test('a new padding moves the camera back into the world', () {
      final controller = attached(
        EdgeInsets.zero,
        const MapCamera(center: LatLng(-85, 0), zoom: 2),
      );
      controller.padding = sheet;
      final view = controller.viewport!;
      expect(
        mercatorAt(view, const Offset(400, 600)).y,
        lessThanOrEqualTo(1 + 1e-9),
      );
    });
  });
}
