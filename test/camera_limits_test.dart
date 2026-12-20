import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/widgets/map_gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Tells when its state is made.
class _Counted extends StatefulWidget {
  const _Counted({required this.onInit});

  final VoidCallback onInit;

  @override
  State<_Counted> createState() => _CountedState();
}

class _CountedState extends State<_Counted> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  final offline = MockClient((_) async => http.Response('', 404));
  const berlin = LatLng(52.52, 13.405);

  Future<MapController> pump(
    WidgetTester tester, {
    MapInteractions interactions = MapInteractions.all,
    bool interactive = true,
    LatLngBounds? bounds,
    CameraBoundsMode boundsMode = CameraBoundsMode.view,
    ValueChanged<MapCamera>? onIdle,
    ValueChanged<LatLng?>? onTap,
    MapController? controller,
  }) async {
    final own =
        controller ??
        MapController(camera: const MapCamera(center: berlin, zoom: 12));
    if (controller == null) addTearDown(own.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 800,
            height: 600,
            child: GpuMap(
              controller: own,
              interactive: interactive,
              interactions: interactions,
              cameraBounds: bounds,
              cameraBoundsMode: boundsMode,
              onCameraIdle: onIdle,
              onTap: onTap,
              layers: [VectorTileLayer(httpClient: offline)],
            ),
          ),
        ),
      ),
    );
    return own;
  }

  Future<void> scroll(WidgetTester tester, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final center = tester.getCenter(find.byType(GpuMap));
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  Future<void> doubleTap(WidgetTester tester) async {
    final center = tester.getCenter(find.byType(GpuMap));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(center);
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
  }

  group('interactions', () {
    testWidgets('every gesture moves the camera by default', (tester) async {
      final controller = await pump(tester);
      await tester.drag(find.byType(GpuMap), const Offset(-150, 0));
      await tester.pumpAndSettle();
      expect(controller.camera.center.longitude, greaterThan(13.405));
      await scroll(tester, -200);
      expect(controller.camera.zoom, greaterThan(12));
      final zoom = controller.camera.zoom;
      await doubleTap(tester);
      expect(controller.camera.zoom, closeTo(zoom + 1, 1e-6));
    });

    testWidgets('dragging can be turned off', (tester) async {
      final controller = await pump(
        tester,
        interactions: const MapInteractions(drag: false),
      );
      await tester.drag(find.byType(GpuMap), const Offset(-150, 0));
      await tester.pumpAndSettle();
      expect(controller.camera.center, berlin);
      // The rest still works.
      await scroll(tester, -200);
      expect(controller.camera.zoom, greaterThan(12));
    });

    testWidgets('the scroll wheel can be turned off', (tester) async {
      final controller = await pump(
        tester,
        interactions: const MapInteractions(scrollZoom: false),
      );
      await scroll(tester, -200);
      expect(controller.camera.zoom, 12);
      await tester.drag(find.byType(GpuMap), const Offset(-150, 0));
      await tester.pumpAndSettle();
      expect(controller.camera.center.longitude, greaterThan(13.405));
    });

    testWidgets('without double tap zoom a tap is reported at once', (
      tester,
    ) async {
      var taps = 0;
      final controller = await pump(
        tester,
        interactions: const MapInteractions(doubleTapZoom: false),
        onTap: (_) => taps++,
      );
      await tester.tapAt(tester.getCenter(find.byType(GpuMap)));
      // No wait for a second tap.
      await tester.pump();
      expect(taps, 1);
      await doubleTap(tester);
      expect(controller.camera.zoom, 12);
      expect(taps, 3);
    });

    testWidgets('none of them', (tester) async {
      final controller = await pump(tester, interactions: MapInteractions.none);
      await tester.drag(find.byType(GpuMap), const Offset(-150, 0));
      await scroll(tester, -200);
      await doubleTap(tester);
      expect(controller.camera, const MapCamera(center: berlin, zoom: 12));
      // From code the camera still moves.
      controller.moveTo(zoom: 14);
      expect(controller.camera.zoom, 14);
    });

    test('compare by value', () {
      expect(const MapInteractions(), MapInteractions.all);
      expect(const MapInteractions(rotate: false), isNot(MapInteractions.all));
      expect(
        const MapInteractions(tilt: false).hashCode,
        const MapInteractions(tilt: false).hashCode,
      );
    });
  });

  // The behavior before the whole view was kept in: only the center.
  group('camera bounds, center mode', () {
    const city = LatLngBounds(
      southwest: LatLng(52.4, 13.2),
      northeast: LatLng(52.6, 13.6),
    );

    testWidgets('the center stays inside, from code and by gestures', (
      tester,
    ) async {
      final controller = await pump(
        tester,
        bounds: city,
        boundsMode: CameraBoundsMode.center,
      );
      expect(controller.bounds, city);
      expect(controller.boundsMode, CameraBoundsMode.center);
      controller.moveTo(center: const LatLng(48.1, 11.5));
      expect(controller.camera.center, const LatLng(52.4, 13.2));
      controller.moveTo(center: const LatLng(60, 13.4));
      expect(controller.camera.center, const LatLng(52.6, 13.4));
      // Inside it moves freely.
      controller.moveTo(center: const LatLng(52.45, 13.5));
      expect(controller.camera.center, const LatLng(52.45, 13.5));

      // Dragged far to the west, the map stops at the east edge.
      controller.moveTo(center: const LatLng(52.5, 13.59), zoom: 10);
      for (var i = 0; i < 4; i++) {
        await tester.drag(find.byType(GpuMap), const Offset(-380, 0));
        await tester.pumpAndSettle();
      }
      expect(controller.camera.center.longitude, closeTo(13.6, 1e-9));
      expect(controller.camera.center.latitude, closeTo(52.5, 1e-3));

      // An animation ends inside as well.
      controller.flyTo(
        center: const LatLng(40, 0),
        duration: const Duration(milliseconds: 200),
      );
      await tester.pumpAndSettle();
      expect(controller.camera.center, const LatLng(52.4, 13.2));
    });

    testWidgets('a camera outside is brought in, and let go again', (
      tester,
    ) async {
      final controller = MapController(
        camera: const MapCamera(center: LatLng(48.1, 11.5), zoom: 12),
      );
      addTearDown(controller.dispose);
      await pump(
        tester,
        bounds: city,
        boundsMode: CameraBoundsMode.center,
        controller: controller,
      );
      expect(controller.camera.center, const LatLng(52.4, 13.2));
      await pump(tester, controller: controller);
      expect(controller.bounds, isNull);
      controller.moveTo(center: const LatLng(48.1, 11.5));
      expect(controller.camera.center, const LatLng(48.1, 11.5));
    });
  });

  group('onCameraIdle', () {
    testWidgets('is called once the camera rests', (tester) async {
      final idles = <MapCamera>[];
      final controller = await pump(tester, onIdle: idles.add);
      await tester.pump(const Duration(milliseconds: 200));
      expect(idles, isEmpty, reason: 'nothing moved yet');

      controller.moveTo(zoom: 13);
      controller.moveTo(zoom: 13.5);
      expect(idles, isEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      expect(idles.single.zoom, 13.5);
      // And not again while nothing moves.
      await tester.pump(const Duration(seconds: 1));
      expect(idles, hasLength(1));
    });

    testWidgets('waits for an animation to end', (tester) async {
      final idles = <MapCamera>[];
      final controller = await pump(tester, onIdle: idles.add);
      controller.animateTo(
        zoom: 15,
        duration: const Duration(milliseconds: 600),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(controller.isMoving, isTrue);
        expect(idles, isEmpty);
      }
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      expect(idles.single.zoom, closeTo(15, 1e-9));
      expect(controller.isMoving, isFalse);
    });

    testWidgets('waits for the finger to lift', (tester) async {
      final idles = <MapCamera>[];
      final controller = await pump(tester, onIdle: idles.add);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(GpuMap)),
      );
      await gesture.moveBy(const Offset(-60, 0));
      await gesture.moveBy(const Offset(-60, 0));
      await tester.pump();
      expect(controller.camera.center.longitude, greaterThan(13.405));
      // The finger rests on the map: not idle.
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.isMoving, isTrue);
      expect(idles, isEmpty);
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      expect(idles, hasLength(1));
      expect(idles.single, controller.camera);
    });
  });

  group('a mouse press whose release never arrives', () {
    // In a browser on macOS, Ctrl + click and the right button open the
    // context menu on the press, and the menu takes the release away. The
    // web engine then reports the mouse as hovering without ever lifting
    // the pointer, and the next press as one more pointer.
    Future<void> pressAndLoseRelease(WidgetTester tester, Offset at) async {
      final lost = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(lost.hover(at));
      await tester.sendEventToBinding(lost.down(at));
      await tester.sendEventToBinding(
        PointerHoverEvent(
          kind: PointerDeviceKind.mouse,
          device: 1,
          position: at + const Offset(30, 10),
        ),
      );
      await tester.pump();
    }

    Future<void> dragWithMouse(
      WidgetTester tester,
      Offset from,
      Offset by,
    ) async {
      final mouse = TestPointer(2, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.down(from));
      for (var step = 1; step <= 8; step++) {
        await tester.sendEventToBinding(mouse.move(from + by * (step / 8)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.sendEventToBinding(mouse.up());
      await tester.pumpAndSettle();
    }

    testWidgets('does not turn the next drag into a pinch', (tester) async {
      final controller = await pump(tester);
      final center = tester.getCenter(find.byType(GpuMap));
      await pressAndLoseRelease(tester, center);

      await dragWithMouse(
        tester,
        center + const Offset(120, 40),
        const Offset(-160, 90),
      );
      expect(controller.camera.zoom, 12);
      expect(controller.camera.bearing, 0);
      expect(controller.camera.pitch, 0);
      // The map went with the pointer: to the left and down.
      expect(controller.camera.center.longitude, greaterThan(13.405));
      expect(controller.camera.center.latitude, greaterThan(52.52));
    });

    testWidgets('leaves no gesture under way', (tester) async {
      final idles = <MapCamera>[];
      final controller = await pump(tester, onIdle: idles.add);
      final center = tester.getCenter(find.byType(GpuMap));
      await pressAndLoseRelease(tester, center);
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.isMoving, isFalse);

      await dragWithMouse(tester, center, const Offset(-100, 0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.isMoving, isFalse);
      expect(idles, isNotEmpty);
    });

    testWidgets('is forgotten at the next press when no hover came', (
      tester,
    ) async {
      final controller = await pump(tester);
      final center = tester.getCenter(find.byType(GpuMap));
      final lost = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(lost.hover(center));
      await tester.sendEventToBinding(lost.down(center));
      await tester.pump();

      // The press that finds the lost one is given up with it...
      await dragWithMouse(tester, center, const Offset(-100, 0));
      expect(controller.camera.zoom, 12);
      expect(controller.camera.bearing, 0);
      // ...and the one after it drags the map.
      final before = controller.camera.center.longitude;
      await dragWithMouse(tester, center, const Offset(-100, 0));
      expect(controller.camera.zoom, 12);
      expect(controller.camera.bearing, 0);
      expect(controller.camera.center.longitude, greaterThan(before));
    });

    testWidgets('keeps the state of what the map shows', (tester) async {
      final controller = MapController(
        camera: const MapCamera(center: berlin, zoom: 12),
      );
      addTearDown(controller.dispose);
      var built = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MapGestures(
            controller: controller,
            enabled: true,
            child: _Counted(onInit: () => built++),
          ),
        ),
      );
      expect(built, 1);
      await pressAndLoseRelease(tester, const Offset(400, 300));
      // Past the short wait of the double tap recognizer that was let go.
      await tester.pump(const Duration(milliseconds: 100));
      expect(built, 1);
    });

    testWidgets('a press that is still held is not taken for a lost one', (
      tester,
    ) async {
      final controller = await pump(tester);
      final center = tester.getCenter(find.byType(GpuMap));
      final gesture = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(-60, 0));
      await gesture.moveBy(const Offset(-60, 0));
      await tester.pump();
      final moved = controller.camera.center.longitude;
      expect(moved, greaterThan(13.405));
      await gesture.moveBy(const Offset(-60, 0));
      await tester.pump();
      expect(controller.camera.center.longitude, greaterThan(moved));
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });
}
