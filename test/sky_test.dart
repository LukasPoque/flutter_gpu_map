import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/widgets/map_sky.dart';
import 'package:flutter_scene/scene.dart'
    show GradientSkySource, Scene, SkySource;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const light = Color(0xFFF8F4F0);
  const dark = Color(0xFF1B1D23);
  const space = Color(0xFF0B1220);

  group('MapSun', () {
    test('points north, east and up', () {
      final north = const MapSun(azimuth: 0, elevation: 0).direction;
      expect(north.x, closeTo(0, 1e-9));
      expect(north.y, closeTo(0, 1e-9));
      expect(north.z, closeTo(1, 1e-9));
      final east = const MapSun(azimuth: 90, elevation: 0).direction;
      expect(east.x, closeTo(1, 1e-9));
      expect(east.z, closeTo(0, 1e-9));
      final up = const MapSun(azimuth: 200, elevation: 90).direction;
      expect(up.y, closeTo(1, 1e-9));
      expect(up.x, closeTo(0, 1e-9));
      expect(up.z, closeTo(0, 1e-9));
    });

    test('has a direction of length 1', () {
      final d = const MapSun(azimuth: 135, elevation: 30).direction;
      expect(d.x * d.x + d.y * d.y + d.z * d.z, closeTo(1, 1e-9));
    });
  });

  group('MapSky', () {
    test('equal skies are equal', () {
      expect(const MapSky(), const MapSky());
      expect(
        const MapSky(sun: MapSun(azimuth: 10)),
        const MapSky(sun: MapSun(azimuth: 10)),
      );
      expect(const MapSky(sun: MapSun()), isNot(const MapSky()));
      expect(
        const MapSky(zenithColor: Color(0xFF000000)),
        isNot(const MapSky()),
      );
      expect(const MapSky().isCustom, isFalse);
    });
  });

  group('SkyColors', () {
    test('a light map gets a day sky, a dark map a night sky', () {
      final day = SkyColors(const MapSky(), land: light, space: space);
      final night = SkyColors(const MapSky(), land: dark, space: space);
      // The day sky is blue and bright at the horizon.
      expect(day.zenith.z, greaterThan(day.zenith.x));
      expect(day.horizon.length, greaterThan(day.zenith.length));
      // The night sky is dark all over.
      expect(night.zenith.length, lessThan(0.05));
      expect(night.horizon.length, lessThan(0.2));
      expect(SkyColors.isDark(dark), isTrue);
      expect(SkyColors.isDark(light), isFalse);
    });

    test('the colors of the sky are used when given', () {
      final colors = SkyColors(
        const MapSky(
          zenithColor: Color(0xFFFF0000),
          horizonColor: Color(0xFF00FF00),
        ),
        land: light,
        space: space,
      );
      expect(SkyColors.toColor(colors.zenith).toARGB32(), 0xFFFF0000);
      expect(SkyColors.toColor(colors.horizon).toARGB32(), 0xFF00FF00);
    });

    test('runs from the land over the horizon to the zenith', () {
      final colors = SkyColors(const MapSky(), land: light, space: space);
      expect(colors.at(0), colors.horizon);
      expect(colors.at(1), colors.zenith);
      expect(colors.at(-1), colors.ground);
      expect(SkyColors.toColor(colors.ground).toARGB32(), light.toARGB32());
      // Out of range is the end of the range.
      expect(colors.at(3), colors.zenith);
      expect(colors.at(-3), colors.ground);
    });

    test('the haze is the sky where the map ends', () {
      final colors = SkyColors(const MapSky(), land: dark, space: space);
      // An eye right above the ground sees the map end at the horizon.
      expect(colors.haze(height: 0, reach: 1000), colors.horizon);
      // Straight down there is only land.
      expect(colors.haze(height: 1000, reach: 1000), colors.ground);
      // In between it lies between the two, nearer the horizon from lower.
      final low = colors.haze(height: 10, reach: 1000);
      final high = colors.haze(height: 500, reach: 1000);
      expect(
        (low - colors.horizon).length,
        lessThan((high - colors.horizon).length),
      );
      expect(colors.haze(height: 5, reach: 0), colors.ground);
    });

    test('turns into space as the map turns into a globe', () {
      const sky = MapSky(sun: MapSun());
      final flat = SkyColors(sky, land: light, space: space);
      final half = SkyColors(sky, land: light, space: space, globe: 0.5);
      final round = SkyColors(sky, land: light, space: space, globe: 1);
      expect(flat.sunScale, 1);
      expect(half.sunScale, 0.5);
      expect(round.sunScale, 0);
      for (final color in [round.zenith, round.horizon, round.ground]) {
        expect(SkyColors.toColor(color).toARGB32(), space.toARGB32());
      }
      expect(half.zenith.length, lessThan(flat.zenith.length));
      // More than a globe is a globe.
      final beyond = SkyColors(sky, land: light, space: space, globe: 4);
      expect(beyond.zenith, round.zenith);
    });
  });

  group('GpuMap', () {
    final offline = MockClient((_) async => http.Response('', 404));

    Future<MapController> pump(
      WidgetTester tester, {
      MapSky? sky = const MapSky(),
      double? maxPitch,
    }) async {
      final controller = MapController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GpuMap(
            controller: controller,
            sky: sky,
            maxPitch: maxPitch,
            layers: [VectorTileLayer(httpClient: offline)],
          ),
        ),
      );
      return controller;
    }

    testWidgets('tilts to 80 degrees under a sky', (tester) async {
      final controller = await pump(tester);
      expect(controller.maxPitch, 80);
      controller.moveTo(pitch: 89);
      expect(controller.camera.pitch, 80);
    });

    testWidgets('tilts to 60 degrees without a sky', (tester) async {
      final controller = await pump(tester, sky: null);
      expect(controller.maxPitch, 60);
    });

    testWidgets('keeps a tilt limit that was given', (tester) async {
      expect((await pump(tester, maxPitch: 45)).maxPitch, 45);
      expect((await pump(tester, sky: null, maxPitch: 70)).maxPitch, 70);
    });

    testWidgets('draws as far as the haze of its sky reaches', (tester) async {
      final usual = (await pump(tester)).viewport!;
      expect(usual.fadeDistance, closeTo(usual.distance * 5, 1e-6));
      expect(usual.horizonDistance, closeTo(usual.distance * 9, 1e-6));

      final far = (await pump(
        tester,
        sky: const MapSky(hazeStart: 8, hazeEnd: 20),
      )).viewport!;
      expect(far.fadeDistance, closeTo(far.distance * 8, 1e-6));
      expect(far.horizonDistance, closeTo(far.distance * 20, 1e-6));

      // Without a sky there is no haze, and the map ends where it always
      // did.
      final none = (await pump(tester, sky: null)).viewport!;
      expect(none.horizonDistance, closeTo(none.distance * 9, 1e-6));
    });
  });

  group('haze', () {
    test('starts at 5 and ends at 9 camera distances', () {
      const sky = MapSky();
      expect(sky.hazeStart, 5);
      expect(sky.hazeEnd, 9);
      const own = MapSky.custom(_noSky);
      expect(own.hazeStart, 5);
      expect(own.hazeEnd, 9);
    });

    test('is part of what a sky is', () {
      expect(const MapSky(hazeEnd: 12), const MapSky(hazeEnd: 12));
      expect(const MapSky(hazeEnd: 12), isNot(const MapSky()));
      expect(const MapSky(hazeStart: 3), isNot(const MapSky()));
      expect(
        const MapSky(hazeStart: 3).hashCode,
        isNot(const MapSky().hashCode),
      );
    });

    test('has to end after it starts', () {
      expect(() => MapSky(hazeStart: 9, hazeEnd: 9), throwsAssertionError);
      expect(() => MapSky(hazeStart: 0), throwsAssertionError);
      expect(
        () => MapSky.custom(_noSky, hazeStart: 6, hazeEnd: 5),
        throwsAssertionError,
      );
    });

    test('sets where a view fades and where it ends', () {
      const camera = MapCamera(center: LatLng(47.42, 10.98), zoom: 14);
      const size = Size(800, 600);
      final usual = MapViewport(camera, size);
      final far = MapViewport(camera, size, hazeStart: 10, hazeEnd: 30);
      expect(far.distance, usual.distance);
      expect(far.fadeDistance, closeTo(usual.distance * 10, 1e-6));
      expect(far.horizonDistance, closeTo(usual.distance * 30, 1e-6));
      // Looking straight down neither reaches its horizon.
      expect(far.farDistance, closeTo(usual.farDistance, 1e-6));

      // Tilted to the horizon, the view ends where the haze does, and more
      // tiles are in it.
      const tilted = MapCamera(
        center: LatLng(47.42, 10.98),
        zoom: 14,
        pitch: 80,
      );
      final near = MapViewport(tilted, size);
      final wide = MapViewport(tilted, size, hazeStart: 10, hazeEnd: 30);
      expect(near.farDistance, closeTo(near.distance * 9, 1e-6));
      expect(wide.farDistance, closeTo(wide.distance * 30, 1e-6));
      expect(
        wide.coverTiles(minZoom: 0, maxZoom: 14, maxTiles: 500).length,
        greaterThan(
          near.coverTiles(minZoom: 0, maxZoom: 14, maxTiles: 500).length,
        ),
      );
    });

    test('a view that reaches further may hold more tiles', () {
      const tilted = MapCamera(
        center: LatLng(47.42, 10.98),
        zoom: 14,
        pitch: 80,
      );
      const size = Size(1600, 1000);
      int tiles(double hazeEnd, {int limit = 10}) => MapViewport(
        tilted,
        size,
        hazeStart: hazeEnd / 2,
        hazeEnd: hazeEnd,
      ).coverTiles(minZoom: 0, maxZoom: 14, maxTiles: limit).length;
      // The usual reach keeps the limit it was given...
      expect(tiles(9), 10);
      expect(tiles(4), lessThanOrEqualTo(10));
      // ...three times the reach has three times the room, nearest first...
      expect(tiles(27), 30);
      // ...and no reach has more than four times.
      expect(tiles(90), 40);
    });
  });
}

SkySource _noSky(Scene scene) => GradientSkySource();
