import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/camera/scene_camera.dart';
import 'package:flutter_gpu_map/src/render/world_space.dart';
import 'package:flutter_scene/scene.dart' show Size2D;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const size = Size(800, 600);
  const berlin = LatLng(52.52, 13.405);
  // A sheet over the lower half of the map and a panel on the left.
  const padding = EdgeInsets.only(left: 200, bottom: 300);
  // The middle of what is left free: x 200..800, y 0..300.
  const middle = Offset(500, 150);

  void expectNear(LatLng a, LatLng b, [double tolerance = 1e-9]) {
    expect(a.latitude, closeTo(b.latitude, tolerance));
    expect(a.longitude, closeTo(b.longitude, tolerance));
  }

  group('a viewport with padding', () {
    test('draws the camera center in the middle of the free area', () {
      for (final pitch in [0.0, 30.0, 60.0]) {
        for (final bearing in [0.0, 45.0, -120.0]) {
          final viewport = MapViewport(
            MapCamera(center: berlin, zoom: 14, pitch: pitch, bearing: bearing),
            size,
            padding: padding,
          );
          expect(viewport.centerOnScreen, middle);
          expectNear(viewport.screenToLatLng(middle)!, berlin);
          final drawn = viewport.latLngToScreen(berlin)!;
          expect(drawn.dx, closeTo(middle.dx, 1e-6));
          expect(drawn.dy, closeTo(middle.dy, 1e-6));
        }
      }
    });

    test('keeps the scale and the camera of a view without padding', () {
      const camera = MapCamera(center: berlin, zoom: 14, pitch: 40);
      final plain = MapViewport(camera, size);
      final padded = MapViewport(camera, size, padding: padding);
      expect(padded.distance, plain.distance);
      expect(padded.eyeX, plain.eyeX);
      expect(padded.eyeY, plain.eyeY);
      expect(padded.eyeZ, plain.eyeZ);
      // The picture only moves: a point 100 px right of the center in one
      // is 100 px right of the center in the other.
      final place = plain.screenToLatLng(const Offset(500, 300))!;
      final there = padded.latLngToScreen(place)!;
      expect(there.dx, closeTo(middle.dx + 100, 1e-6));
      expect(there.dy, closeTo(middle.dy, 1e-6));
    });

    test('without padding, the middle of the widget is the center', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 3),
        size,
      );
      expect(viewport.centerOnScreen, const Offset(400, 300));
      expect(viewport.padding, EdgeInsets.zero);
    });

    test('padding wider than the map keeps the center on the map', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14),
        size,
        padding: const EdgeInsets.only(left: 900, bottom: 700),
      );
      final c = viewport.centerOnScreen;
      expect(c.dx, inInclusiveRange(0, size.width));
      expect(c.dy, inInclusiveRange(0, size.height));
    });

    test('covers the whole widget with tiles, also behind the padding', () {
      for (final pitch in [0.0, 45.0, 60.0]) {
        final viewport = MapViewport(
          MapCamera(center: berlin, zoom: 14, pitch: pitch, bearing: 30),
          size,
          padding: padding,
        );
        final tiles = viewport.coverTiles(minZoom: 0, maxZoom: 14);
        for (final corner in const [
          Offset(1, 1),
          Offset(799, 1),
          Offset(1, 599),
          Offset(799, 599),
        ]) {
          final place = viewport.screenToLatLng(corner);
          if (place == null) continue;
          final p = WebMercator.project(place);
          final covered = tiles.any((t) {
            final n = 1 << t.id.z;
            final x = p.x * n - t.id.x - t.wrap * n, y = p.y * n - t.id.y;
            return x >= 0 && x <= 1 && y >= 0 && y <= 1;
          });
          expect(covered, isTrue, reason: 'pitch $pitch, corner $corner');
        }
      }
    });

    test('sees spheres up to the edges of the widget, not beyond', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14),
        size,
        padding: padding,
      );
      ({double x, double z}) under(Offset point) {
        final s = viewport.screenToScene(point)!;
        return (x: s.x, z: s.z);
      }

      final radius = viewport.unitsPerPixel * 2;
      // Inside, near each edge.
      for (final p in const [
        Offset(10, 300),
        Offset(790, 300),
        Offset(400, 10),
        Offset(400, 590),
      ]) {
        final s = under(p);
        expect(
          viewport.isSphereVisible(s.x, 0, s.z, radius),
          isTrue,
          reason: '$p',
        );
      }
      // Well outside, beyond each edge.
      for (final p in const [
        Offset(-40, 300),
        Offset(840, 300),
        Offset(400, -40),
        Offset(400, 640),
      ]) {
        final s = under(p);
        expect(
          viewport.isSphereVisible(s.x, 0, s.z, radius),
          isFalse,
          reason: '$p',
        );
      }
    });

    test('the scene camera draws what the viewport computes', () {
      for (final pitch in [0.0, 50.0]) {
        final viewport = MapViewport(
          MapCamera(center: berlin, zoom: 15, pitch: pitch, bearing: 20),
          size,
          padding: padding,
        );
        final camera = sceneCameraOf(viewport, near: 1, far: 1e6);
        final center = camera.worldToScreen(
          toWorld(0, viewport.centerElevation, 0),
          Size2D(size.width, size.height),
        )!;
        expect(center.x, closeTo(middle.dx, 1e-3));
        expect(center.y, closeTo(middle.dy, 1e-3));
        // Any other ground point too.
        final ground = viewport.screenToScene(const Offset(700, 80))!;
        final drawn = camera.worldToScreen(
          toWorld(ground.x, ground.y, ground.z),
          Size2D(size.width, size.height),
        )!;
        expect(drawn.x, closeTo(700, 1e-3));
        expect(drawn.y, closeTo(80, 1e-3));
      }
    });
  });

  group('a controller with padding', () {
    MapController attached() =>
        MapController(camera: const MapCamera(center: berlin, zoom: 14))
          ..attach(size, minZoom: 0, maxZoom: 22, maxPitch: 60);

    test('applies it to the viewport and tells its listeners', () {
      final controller = attached();
      var heard = 0;
      controller.addListener(() => heard++);
      controller.padding = padding;
      expect(controller.padding, padding);
      expect(heard, 1);
      expect(controller.viewport!.centerOnScreen, middle);
      expectNear(controller.screenToLatLng(middle)!, berlin);
      controller.padding = padding;
      expect(heard, 1, reason: 'the same padding again changes nothing');
    });

    test('animates to a new padding with the camera', () async {
      final controller = attached();
      final done = controller.animateTo(
        padding: padding,
        duration: const Duration(seconds: 1),
        curve: Curves.linear,
      );
      // Frames are at most a tenth of a second apart.
      for (var i = 0; i < 5; i++) {
        controller.tick(0.1);
      }
      expect(controller.padding.left, closeTo(100, 1e-9));
      expect(controller.padding.bottom, closeTo(150, 1e-9));
      // Ten tenths add up to a little less than one second.
      for (var i = 0; i < 6; i++) {
        controller.tick(0.1);
      }
      await done;
      expect(controller.padding, padding);
      expectNear(controller.camera.center, berlin);
    });

    test('a move without padding keeps the padding', () async {
      final controller = attached()..padding = padding;
      final done = controller.animateTo(
        zoom: 15,
        duration: const Duration(milliseconds: 100),
      );
      controller.tick(0.1);
      await done;
      expect(controller.padding, padding);
    });

    test('flyTo arrives with the padding it was given', () async {
      final controller = attached();
      final done = controller.flyTo(
        center: const LatLng(48.85, 2.35),
        zoom: 12,
        padding: padding,
      );
      for (var i = 0; i < 100; i++) {
        controller.tick(0.1);
      }
      await done;
      expect(controller.padding, padding);
      expectNear(
        controller.screenToLatLng(middle)!,
        const LatLng(48.85, 2.35),
        1e-7,
      );
    });

    test('fitBounds fits into what the padding leaves free', () {
      final controller = attached()..padding = padding;
      const bounds = LatLngBounds(
        southwest: LatLng(52.4, 13.2),
        northeast: LatLng(52.6, 13.6),
      );
      controller.fitBounds(
        bounds,
        padding: const EdgeInsets.all(20),
        duration: Duration.zero,
      );
      for (final corner in [bounds.southwest, bounds.northeast]) {
        final p = controller.latLngToScreen(corner)!;
        // Inside x 220..780, y 20..280, with a pixel of rounding.
        expect(p.dx, inInclusiveRange(219, 781), reason: '$corner');
        expect(p.dy, inInclusiveRange(19, 281), reason: '$corner');
      }
      final sw = controller.latLngToScreen(bounds.southwest)!;
      final ne = controller.latLngToScreen(bounds.northeast)!;
      // Centered in the free area.
      expect((sw.dx + ne.dx) / 2, closeTo(500, 1));
      expect((sw.dy + ne.dy) / 2, closeTo(150, 1));
    });

    test('zooming without a focal point keeps the padded center', () {
      final controller = attached()..padding = padding;
      controller.zoomBy(2);
      expectNear(controller.screenToLatLng(middle)!, berlin, 1e-9);
    });

    test('momentum moves the map from the padded center', () {
      final controller = attached()..padding = padding;
      controller.fling(const Offset(0, 1000));
      controller.tick(0.016);
      // A drag downward moves the map down: the place in the middle of the
      // free area now lies north of where the camera was.
      expect(
        controller.screenToLatLng(middle)!.latitude,
        greaterThan(berlin.latitude),
      );
    });
  });

  group('GpuMap.padding', () {
    final offline = MockClient((_) async => http.Response('', 404));

    testWidgets('is handed to the controller and follows the widget', (
      tester,
    ) async {
      final controller = MapController(
        camera: const MapCamera(center: berlin, zoom: 14),
      );
      addTearDown(controller.dispose);
      Widget map(EdgeInsets padding) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 800,
            height: 600,
            child: GpuMap(
              controller: controller,
              padding: padding,
              layers: [
                VectorTileLayer(httpClient: offline, style: MapStyles.osm()),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(map(padding));
      expect(controller.padding, padding);
      await tester.pumpWidget(map(const EdgeInsets.only(top: 50)));
      expect(controller.padding, const EdgeInsets.only(top: 50));
    });
  });
}
