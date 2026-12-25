import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final offline = MockClient((_) async => http.Response('', 404));
  const berlin = LatLng(52.52, 13.405);
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  const others = TargetPlatformVariant({
    TargetPlatform.macOS,
    TargetPlatform.linux,
  });
  // Where the map lies in the window.
  const corner = Offset(60, 40);

  Future<MapController> pump(WidgetTester tester) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 12),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(left: corner.dx, top: corner.dy),
            child: SizedBox(
              width: 700,
              height: 500,
              child: GpuMap(
                controller: controller,
                layers: [VectorTileLayer(httpClient: offline)],
              ),
            ),
          ),
        ),
      ),
    );
    return controller;
  }

  /// Zooms by [scale] in ten steps with two fingers on a trackpad, while the
  /// mouse pointer is at [at] of the window. [panOf] is what the platform
  /// says the fingers have moved at a scale.
  Future<void> pinch(
    WidgetTester tester,
    Offset at,
    double scale,
    Offset Function(double scale) panOf,
  ) async {
    final pad = TestPointer(1, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(pad.panZoomStart(at));
    for (var i = 1; i <= 10; i++) {
      final now = 1 + (scale - 1) * i / 10;
      await tester.sendEventToBinding(
        pad.panZoomUpdate(at, pan: panOf(now), scale: now),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.sendEventToBinding(pad.panZoomEnd());
    await tester.pumpAndSettle();
  }

  // Windows reports how the content under the fingers has changed: zoomed
  // about the pointer, its top left corner has moved as well.
  for (final (name, at, scale) in [
    ('in, in the middle', const Offset(410, 290), 2.0),
    ('out, in the middle', const Offset(410, 290), 0.5),
    ('in, near a corner', const Offset(150, 90), 1.7),
    ('in, near the other corner', const Offset(700, 500), 1.7),
  ]) {
    testWidgets('a trackpad on Windows zooms $name about the pointer', (
      tester,
    ) async {
      final controller = await pump(tester);
      final place = controller.screenToLatLng(at - corner)!;
      await pinch(tester, at, scale, (scale) => at * (1 - scale));
      expect(controller.camera.zoom, isNot(closeTo(12, 0.3)));
      final now = controller.latLngToScreen(place)!;
      expect((now - (at - corner)).distance, lessThan(1));
    }, variant: windows);
  }

  testWidgets('two fingers still move the map on Windows', (tester) async {
    final controller = await pump(tester);
    const at = Offset(410, 290);
    final place = controller.screenToLatLng(at - corner)!;
    await pinch(tester, at, 1, (_) => const Offset(80, -30));
    expect(controller.camera.zoom, 12);
    final now = controller.latLngToScreen(place)!;
    expect(now.dx, closeTo(at.dx - corner.dx + 80, 1));
    expect(now.dy, closeTo(at.dy - corner.dy - 30, 1));
  }, variant: windows);

  testWidgets('a new move after a zoom is a move again', (tester) async {
    final controller = await pump(tester);
    const at = Offset(410, 290);
    await pinch(tester, at, 1.5, (scale) => at * (1 - scale));
    final zoom = controller.camera.zoom;
    final place = controller.screenToLatLng(at - corner)!;
    await pinch(tester, at, 1, (_) => const Offset(50, 0));
    expect(controller.camera.zoom, zoom);
    final now = controller.latLngToScreen(place)!;
    expect(now.dx, closeTo(at.dx - corner.dx + 50, 1));
  }, variant: windows);

  testWidgets('elsewhere fingers zoom and move at once', (tester) async {
    final controller = await pump(tester);
    const at = Offset(410, 290);
    final place = controller.screenToLatLng(at - corner)!;
    await pinch(tester, at, 2, (scale) => Offset(60 * (scale - 1), 0));
    expect(controller.camera.zoom, closeTo(13, 0.01));
    final now = controller.latLngToScreen(place)!;
    // The place goes along with the fingers.
    expect(now.dx, greaterThan(at.dx - corner.dx + 40));
    expect(now.dy, closeTo(at.dy - corner.dy, 1));
  }, variant: others);
}
