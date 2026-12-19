import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/widgets/map_gestures.dart';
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
              layers: [
                VectorTileLayer(httpClient: offline, style: MapStyles.osm()),
              ],
              children: children,
            ),
          ),
        ),
      );

  MapController controllerAtBerlin() {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  group('a draggable MapMarker', () {
    testWidgets('reports its new place and leaves the map where it is', (
      tester,
    ) async {
      final controller = controllerAtBerlin();
      const key = Key('pin');
      LatLng? started, ended;
      final moves = <LatLng>[];
      await tester.pumpWidget(
        mapWith(controller, [
          MapMarker(
            position: berlin,
            draggable: true,
            onDragStart: (p) => started = p,
            onDrag: moves.add,
            onDragEnd: (p) => ended = p,
            child: const SizedBox(key: key, width: 30, height: 30),
          ),
        ]),
      );
      await tester.pump();
      final camera = controller.camera;
      final center = tester.getCenter(find.byKey(key));
      final mapTopLeft = tester.getTopLeft(find.byType(GpuMap));

      await tester.dragFrom(center, const Offset(100, 50));
      await tester.pumpAndSettle();

      expect(controller.camera, camera, reason: 'the map did not pan');
      expect(started, berlin);
      expect(moves, isNotEmpty);
      final expected = controller.screenToLatLng(
        center - mapTopLeft + const Offset(100, 50),
      )!;
      expect(ended!.latitude, closeTo(expected.latitude, 1e-6));
      expect(ended!.longitude, closeTo(expected.longitude, 1e-6));
      expect(moves.last, ended);
    });

    testWidgets('follows the finger while it is dragged', (tester) async {
      final controller = controllerAtBerlin();
      const key = Key('pin');
      await tester.pumpWidget(
        mapWith(controller, [
          const MapMarker(
            position: berlin,
            draggable: true,
            child: SizedBox(key: key, width: 30, height: 30),
          ),
        ]),
      );
      await tester.pump();
      final start = tester.getCenter(find.byKey(key));
      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(30, 0));
      await gesture.moveBy(const Offset(30, 20));
      await tester.pump();
      final during = tester.getCenter(find.byKey(key));
      expect(during.dx, closeTo(start.dx + 60, 0.5));
      expect(during.dy, closeTo(start.dy + 20, 0.5));
      await gesture.up();
      await tester.pump();
      // The app did not take the new place: the marker is back where it is.
      expect(tester.getCenter(find.byKey(key)), start);
    });

    testWidgets('a marker that is not draggable lets the map pan', (
      tester,
    ) async {
      final controller = controllerAtBerlin();
      const key = Key('pin');
      await tester.pumpWidget(
        mapWith(controller, [
          const MapMarker(
            position: berlin,
            child: SizedBox(key: key, width: 30, height: 30),
          ),
        ]),
      );
      await tester.pump();
      final camera = controller.camera;
      await tester.dragFrom(
        tester.getCenter(find.byKey(key)),
        const Offset(100, 0),
      );
      await tester.pumpAndSettle();
      expect(controller.camera, isNot(camera));
    });
  });

  group('dragging something the map draws', () {
    testWidgets('a drag that starts on it moves it, not the map', (
      tester,
    ) async {
      final controller = MapController(
        camera: const MapCamera(center: berlin, zoom: 14),
      );
      addTearDown(controller.dispose);
      final updates = <Offset>[];
      Offset? end;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 400,
              child: MapGestures(
                controller: controller,
                enabled: true,
                // Only the top left quarter holds something to drag.
                dragAt: (point) => point.dx < 200 && point.dy < 200
                    ? MapLayerDrag(update: updates.add, end: (p) => end = p)
                    : null,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      controller.attach(
        const Size(400, 400),
        minZoom: 0,
        maxZoom: 22,
        maxPitch: 60,
      );
      final topLeft = tester.getTopLeft(find.byType(MapGestures));
      final camera = controller.camera;
      await tester.dragFrom(
        topLeft + const Offset(50, 50),
        const Offset(80, 40),
      );
      await tester.pumpAndSettle();
      expect(controller.camera, camera);
      expect(updates, isNotEmpty);
      expect(end!.dx, closeTo(130, 1));
      expect(end!.dy, closeTo(90, 1));

      // Elsewhere the map pans as usual.
      await tester.dragFrom(
        topLeft + const Offset(300, 300),
        const Offset(50, 0),
      );
      await tester.pumpAndSettle();
      expect(controller.camera, isNot(camera));
    });
  });

  group('a draggable MapPin', () {
    test('is dragged by its anchor, wherever the finger took it', () {
      final controller = MapController(
        camera: const MapCamera(center: berlin, zoom: 14),
      )..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60);
      addTearDown(controller.dispose);
      final moved = <(MapPin, LatLng)>[];
      MapPin? started, ended;
      const pin = MapPin(position: berlin, draggable: true, label: 'Me');
      final layer = MarkerLayer(
        markers: const [
          MapPin(position: LatLng(52.5, 13.3)),
          pin,
        ],
        onMarkerDragStart: (marker) => started = marker,
        onMarkerDrag: (marker, at) => moved.add((marker, at)),
        onMarkerDragEnd: (marker, at) => ended = marker,
      );
      expect(layer.handlesDrags, isTrue);
      final hit = MapFeatureHit(
        layer: layer,
        position: berlin,
        altitude: 0,
        distance: 1,
        overlay: true,
        styleLayer: const SymbolStyle(
          id: 'markers',
          sourceLayer: '',
          textProperties: [],
        ),
        geometryType: GeometryType.point,
        properties: const {},
        feature: layer.data.features[1],
      );
      // The finger took the pin 10 px right of and 20 px above its anchor.
      final anchor = controller.latLngToScreen(berlin)!;
      final drag = layer.dragFor(
        hit,
        controller,
        anchor + const Offset(10, -20),
      )!;
      expect(started, pin);
      drag.update(anchor + const Offset(110, -20));
      final there = controller.screenToLatLng(anchor + const Offset(100, 0))!;
      expect(moved.single.$1, pin);
      expect(moved.single.$2.latitude, closeTo(there.latitude, 1e-9));
      expect(moved.single.$2.longitude, closeTo(there.longitude, 1e-9));
      drag.end(anchor + const Offset(110, -20));
      expect(ended, pin);
      expect(drag.preview, isNotNull);
    });

    test('a pin that is not draggable, or a cluster, is not dragged', () {
      final controller = MapController()
        ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60);
      addTearDown(controller.dispose);
      final layer = MarkerLayer(
        markers: const [MapPin(position: berlin)],
        onMarkerDragEnd: (_, _) {},
      );
      final hit = MapFeatureHit(
        layer: layer,
        position: berlin,
        altitude: 0,
        distance: 1,
        styleLayer: const SymbolStyle(
          id: 'markers',
          sourceLayer: '',
          textProperties: [],
        ),
        geometryType: GeometryType.point,
        properties: const {},
        feature: layer.data.features.single,
      );
      expect(layer.dragFor(hit, controller, Offset.zero), isNull);
      expect(const MarkerLayer(markers: []).handlesDrags, isFalse);
    });

    test('draggable is part of what a pin is', () {
      expect(
        const MapPin(position: berlin, draggable: true),
        isNot(const MapPin(position: berlin)),
      );
    });
  });

  group('MapPopup', () {
    Widget popupMap(MapController controller, LatLng position) =>
        mapWith(controller, [
          MapPopup(
            position: position,
            child: const SizedBox(key: Key('popup'), width: 200, height: 100),
          ),
        ]);

    testWidgets('stands above its place, pointing at it', (tester) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(popupMap(controller, berlin));
      await tester.pump();
      final map = tester.getRect(find.byType(GpuMap));
      final popup = tester.getRect(find.byKey(const Key('popup')));
      expect(popup.bottomCenter.dx, closeTo(map.center.dx, 0.5));
      expect(popup.bottom, closeTo(map.center.dy, 0.5));
    });

    testWidgets('stays inside the map near its edges', (tester) async {
      final controller = controllerAtBerlin();
      // A place 20 px from the right edge and 30 px below the top.
      await tester.pumpWidget(popupMap(controller, berlin));
      await tester.pump();
      final place = controller.screenToLatLng(const Offset(780, 30))!;
      await tester.pumpWidget(popupMap(controller, place));
      await tester.pump();
      final map = tester.getRect(find.byType(GpuMap));
      final popup = tester.getRect(find.byKey(const Key('popup')));
      expect(popup.right, lessThanOrEqualTo(map.right));
      expect(popup.top, greaterThanOrEqualTo(map.top));
    });

    testWidgets('is not shown when its place is out of view', (tester) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(
        popupMap(controller, const LatLng(-33.87, 151.21)),
      );
      await tester.pump();
      final popup = find.byKey(const Key('popup'));
      if (popup.evaluate().isNotEmpty) {
        final rect = tester.getRect(popup);
        final map = tester.getRect(find.byType(GpuMap));
        expect(rect.overlaps(map), isFalse);
      }
    });
  });
}
