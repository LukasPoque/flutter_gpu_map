import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/puck_mesh.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const berlin = LatLng(52.52, 13.405);

  group('the mesh of the location', () {
    // Scene units: a meter is 1.5 units, a pixel 2 units.
    PuckMesh mesh({double? accuracy, double? heading}) => buildPuckMesh(
      accuracy: accuracy,
      heading: heading,
      unitsPerMeter: 1.5,
      unitsPerPixel: 2,
      style: const UserLocationStyle(),
      heightAt: (x, z) => 0.01 * x,
    );

    // The distance from the middle of the vertices of one color.
    List<double> reach(PuckMesh mesh, bool Function(double alpha) which) => [
      for (var i = 0; i < mesh.positions.length ~/ 3; i++)
        if (which(mesh.colors[i * 4 + 3]))
          math.sqrt(
            mesh.positions[i * 3] * mesh.positions[i * 3] +
                mesh.positions[i * 3 + 2] * mesh.positions[i * 3 + 2],
          ),
    ];

    test('the dot is as large in pixels as the style says', () {
      final dot = mesh();
      final largest = reach(dot, (_) => true).reduce(math.max);
      // A dot of 18 px: 9 px of radius, 2 units each.
      expect(largest, closeTo(18, 1e-3));
      expect(dot.indices.length % 3, 0);
      expect(dot.positions.length ~/ 3, dot.colors.length ~/ 4);
    });

    test('the accuracy circle is as large in meters as the accuracy', () {
      final withCircle = mesh(accuracy: 40);
      final largest = reach(withCircle, (_) => true).reduce(math.max);
      expect(largest, closeTo(40 * 1.5, 1e-3));
    });

    test('an accuracy smaller than the dot draws no circle', () {
      expect(mesh(accuracy: 2).positions.length, mesh().positions.length);
    });

    test('the cone points where the heading says', () {
      // East is +x, north is +z.
      ({double x, double z}) tip(double heading) {
        final cone = mesh(heading: heading);
        final plain = mesh();
        // The vertices of the cone come before those of the dot.
        final n = cone.positions.length ~/ 3 - plain.positions.length ~/ 3;
        var x = 0.0, z = 0.0;
        for (var i = 0; i < n; i++) {
          x += cone.positions[i * 3];
          z += cone.positions[i * 3 + 2];
        }
        return (x: x / n, z: z / n);
      }

      final east = tip(90), north = tip(0), south = tip(180);
      expect(east.x, greaterThan(0));
      expect(east.z.abs(), lessThan(east.x * 1e-6 + 1e-6));
      expect(north.z, greaterThan(0));
      expect(south.z, lessThan(0));
    });

    test('lies on the ground', () {
      final withCircle = mesh(accuracy: 40);
      for (var i = 0; i < withCircle.positions.length ~/ 3; i++) {
        final x = withCircle.positions[i * 3];
        expect(withCircle.positions[i * 3 + 1], closeTo(0.01 * x, 1e-3));
      }
    });
  });

  group('following the location', () {
    MapController attached() =>
        MapController(camera: const MapCamera(center: berlin, zoom: 15))
          ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60);

    test('a mode tells its listeners', () {
      final controller = attached();
      var heard = 0;
      controller.addListener(() => heard++);
      controller.followMode = MapFollowMode.position;
      expect(controller.followMode, MapFollowMode.position);
      expect(heard, 1);
    });

    test('moves the center and, with the heading, turns the map', () {
      final controller = attached()..followMode = MapFollowMode.heading;
      controller.follow(const LatLng(48.85, 2.35), heading: 70);
      expect(controller.camera.center, const LatLng(48.85, 2.35));
      expect(controller.camera.bearing, 70);
      expect(controller.camera.zoom, 15);
      controller.followMode = MapFollowMode.position;
      controller.follow(const LatLng(48.86, 2.36), heading: 120);
      expect(controller.camera.bearing, 70, reason: 'no turning');
    });

    test('a drag of the map ends it', () {
      final controller = attached()..followMode = MapFollowMode.position;
      controller.drag(const Offset(400, 300), const Offset(450, 300));
      expect(controller.followMode, MapFollowMode.none);
    });

    test('zooming keeps following, around the location', () {
      final controller = attached()..followMode = MapFollowMode.position;
      controller.zoomBy(1, focal: const Offset(100, 100));
      expect(controller.followMode, MapFollowMode.position);
      expect(controller.camera.center, berlin);
    });

    test('turning the map leaves the heading but keeps the position', () {
      final controller = attached()..followMode = MapFollowMode.heading;
      controller.rotateBy(20, focal: const Offset(100, 100));
      expect(controller.followMode, MapFollowMode.position);
      expect(controller.camera.center, berlin);
    });
  });

  group('UserLocationLayer', () {
    test('compares by value', () {
      const a = UserLocationLayer(
        location: MapUserLocation(position: berlin, accuracy: 10),
      );
      const b = UserLocationLayer(
        location: MapUserLocation(position: berlin, accuracy: 10),
      );
      expect(a.location, b.location);
      expect(
        const MapUserLocation(position: berlin, heading: 3),
        isNot(const MapUserLocation(position: berlin)),
      );
    });
  });

  group('MapLocateButton', () {
    testWidgets('goes from following the place to the heading and back', (
      tester,
    ) async {
      final controller = MapController(
        camera: const MapCamera(center: berlin, zoom: 15),
      );
      addTearDown(controller.dispose);
      late MapFollowMode mode;
      late VoidCallback press;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GpuMap(
            controller: controller,
            layers: [
              VectorTileLayer(
                httpClient: MockClient((_) async => http.Response('', 404)),
                style: MapStyles.osm(),
              ),
            ],
            children: [
              MapLocateButton(
                builder: (context, current, onPressed) {
                  mode = current;
                  press = onPressed;
                  return const SizedBox();
                },
              ),
            ],
          ),
        ),
      );
      expect(mode, MapFollowMode.none);
      press();
      await tester.pump();
      expect(mode, MapFollowMode.position);
      press();
      await tester.pump();
      expect(mode, MapFollowMode.heading);
      press();
      await tester.pump();
      expect(mode, MapFollowMode.position);
    });
  });
}
