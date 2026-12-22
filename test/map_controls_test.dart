import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/widgets/map_attribution.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const berlin = LatLng(52.52, 13.405);
  final offline = MockClient((_) async => http.Response('', 404));

  Widget mapWith(MapController controller, List<Widget> children) =>
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 800,
            height: 600,
            child: GpuMap(
              controller: controller,
              maxZoom: 18,
              layers: [
                VectorTileLayer(httpClient: offline, style: MapStyles.osm()),
              ],
              children: children,
            ),
          ),
        ),
      );

  MapController controllerAt(MapCamera camera) {
    final controller = MapController(camera: camera);
    addTearDown(controller.dispose);
    return controller;
  }

  group('MapCompass', () {
    testWidgets('builds with the bearing and turns the map north', (
      tester,
    ) async {
      final controller = controllerAt(
        const MapCamera(center: berlin, zoom: 14, bearing: 45, pitch: 30),
      );
      late VoidCallback reset;
      double? seen;
      await tester.pumpWidget(
        mapWith(controller, [
          MapCompass(
            builder: (context, bearing, resetNorth) {
              seen = bearing;
              reset = resetNorth;
              return const SizedBox(width: 40, height: 40);
            },
          ),
        ]),
      );
      expect(seen, 45);
      controller.rotateBy(10);
      await tester.pump();
      expect(seen, 55);
      reset();
      await tester.pumpAndSettle();
      expect(controller.camera.bearing, 0);
      expect(seen, 0);
      // The tilt stays.
      expect(controller.camera.pitch, 30);
    });

    testWidgets('can hide itself while north is up', (tester) async {
      final controller = controllerAt(const MapCamera(center: berlin, zoom: 3));
      const key = Key('needle');
      await tester.pumpWidget(
        mapWith(controller, [
          MapCompass(
            hideWhenNorth: true,
            builder: (context, bearing, resetNorth) =>
                const SizedBox(key: key, width: 40, height: 40),
          ),
        ]),
      );
      expect(find.byKey(key), findsNothing);
      controller.rotateBy(20);
      await tester.pump();
      expect(find.byKey(key), findsOneWidget);
    });
  });

  group('MapScaleBar', () {
    // At 52.52° north and zoom 14 a logical pixel is 2.907 m of ground:
    // 100 pixels are 291 m or 954 ft.
    const camera = MapCamera(center: berlin, zoom: 14);

    Future<List<MapScale>> scalesOf(
      WidgetTester tester,
      MapScaleUnits units, {
      double maxWidth = 100,
    }) async {
      late List<MapScale> scales;
      await tester.pumpWidget(
        mapWith(controllerAt(camera), [
          MapScaleBar(
            units: units,
            maxWidth: maxWidth,
            builder: (context, all) {
              scales = all;
              return const SizedBox();
            },
          ),
        ]),
      );
      return scales;
    }

    testWidgets('is a round distance no longer than the bar may be', (
      tester,
    ) async {
      final perPixel = WebMercator.metersPerPixel(berlin.latitude, 14);
      final scale = (await scalesOf(tester, MapScaleUnits.metric)).single;
      expect(scale.label, '200 m');
      expect(scale.meters, 200);
      expect(scale.width, closeTo(200 / perPixel, 1e-6));
      expect(scale.width, lessThanOrEqualTo(100));
    });

    testWidgets('switches to kilometers, feet, miles and nautical miles', (
      tester,
    ) async {
      String label(List<MapScale> scales) => scales.single.label;
      expect(
        label(await scalesOf(tester, MapScaleUnits.metric, maxWidth: 400)),
        '1 km',
      );
      final imperial = (await scalesOf(tester, MapScaleUnits.imperial)).single;
      expect(imperial.label, '500 ft');
      expect(imperial.meters, closeTo(152.4, 1e-9));
      expect(
        label(await scalesOf(tester, MapScaleUnits.imperial, maxWidth: 400)),
        '2000 ft',
      );
      expect(
        label(await scalesOf(tester, MapScaleUnits.imperial, maxWidth: 1000)),
        '1 mi',
      );
      expect(
        label(await scalesOf(tester, MapScaleUnits.nautical, maxWidth: 400)),
        '0.5 nmi',
      );
      expect(
        label(await scalesOf(tester, MapScaleUnits.nautical, maxWidth: 1000)),
        '1 nmi',
      );
    });

    testWidgets('shows metric and imperial together', (tester) async {
      final both = await scalesOf(tester, MapScaleUnits.both);
      expect(both.map((s) => s.label), ['200 m', '500 ft']);
    });
  });

  group('MapZoomButtons', () {
    testWidgets('zoom in and out, and say where the limits are', (
      tester,
    ) async {
      final controller = controllerAt(
        const MapCamera(center: berlin, zoom: 17),
      );
      late MapZoomActions actions;
      await tester.pumpWidget(
        mapWith(controller, [
          MapZoomButtons(
            builder: (context, zoom) {
              actions = zoom;
              return const SizedBox();
            },
          ),
        ]),
      );
      expect(actions.canZoomIn, isTrue);
      actions.zoomIn();
      await tester.pumpAndSettle();
      expect(controller.camera.zoom, 18);
      expect(actions.canZoomIn, isFalse, reason: 'maxZoom is 18');
      expect(actions.canZoomOut, isTrue);
      actions.zoomOut();
      await tester.pumpAndSettle();
      expect(controller.camera.zoom, 17);
    });
  });

  group('the credit line on a narrow map', () {
    const long =
        'Map data: © OpenStreetMap contributors, SRTM | '
        'Map style: © OpenTopoMap (CC-BY-SA)';

    Widget stackOf(double width, Widget child) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: width,
          height: 300,
          child: Stack(fit: StackFit.expand, children: [child]),
        ),
      ),
    );

    testWidgets('is a button that opens the credits', (tester) async {
      await tester.pumpWidget(stackOf(360, const MapAttribution(long)));
      expect(find.text(long), findsNothing);
      expect(find.byKey(MapAttribution.buttonKey), findsOneWidget);
      await tester.tap(find.byKey(MapAttribution.buttonKey));
      await tester.pump();
      expect(find.text(long), findsOneWidget);
      await tester.tap(find.byKey(MapAttribution.buttonKey));
      await tester.pump();
      expect(find.text(long), findsNothing);
    });

    testWidgets('is the full line on a wide map', (tester) async {
      await tester.pumpWidget(stackOf(800, const MapAttribution(long)));
      expect(find.text(long), findsOneWidget);
      expect(find.byKey(MapAttribution.buttonKey), findsNothing);
    });

    test('names what several layers share once', () {
      expect(
        uniqueCredits([
          'Cesium ion · Google · Google, Airbus',
          null,
          '',
          'Cesium ion · Scan: Someone',
        ]),
        {'Cesium ion', 'Google', 'Google, Airbus', 'Scan: Someone'},
      );
    });

    testWidgets('an app can draw the credits itself', (tester) async {
      final controller = controllerAt(const MapCamera(center: berlin, zoom: 3));
      List<String>? credits;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GpuMap(
            controller: controller,
            layers: const [],
            attributionBuilder: (context, all) {
              credits = all;
              return const SizedBox();
            },
          ),
        ),
      );
      // No layer, no credits; the builder is still asked.
      expect(credits, isEmpty);
    });
  });
}
