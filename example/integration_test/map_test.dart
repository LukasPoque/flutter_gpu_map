// Runs the map on a real GPU and moves it with fingers, mouse and keys:
//
//   flutter test integration_test -d windows
//
// Everything on it is data of the test, so no network is needed.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _center = LatLng(52.5163, 13.3777);
const _green = Color(0xFF00AA00);
const _red = Color(0xFFFF0000);
const _background = Color(0xFF102030);

final _square = MapData([
  MapFeature.polygon(const [
    LatLng(52.5190, 13.3730),
    LatLng(52.5190, 13.3824),
    LatLng(52.5136, 13.3824),
    LatLng(52.5136, 13.3730),
  ]),
]);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late MapController map;
  late List<Object> hits;

  Future<void> show(
    WidgetTester tester, {
    double zoom = 14,
    double pitch = 0,
    List<MapPin> pins = const [],
  }) async {
    map = MapController();
    hits = [];
    final rendered = map.events.firstWhere((event) => event is MapRendered);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery.fromView(
          view: tester.view,
          child: GpuMap(
            controller: map,
            initialCamera: MapCamera(center: _center, zoom: zoom, pitch: pitch),
            backgroundColor: _background,
            showAttribution: false,
            layers: [
              DataLayer(
                data: _square,
                styles: const [
                  FillStyle(id: 'square', color: ZoomColor(_green)),
                ],
                onTap: hits.add,
              ),
              MarkerLayer(markers: pins, onMarkerTap: hits.add),
            ],
          ),
        ),
      ),
    );
    // Frames only come while they are asked for.
    var done = false;
    rendered.then((_) => done = true);
    for (var i = 0; i < 600 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(done, isTrue, reason: 'the map was never drawn completely');
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (i > 20 && !map.isMoving) break;
    }
  }

  Future<Color> colorAt(WidgetTester tester, Offset point) async {
    final image = await map.snapshot(pixelRatio: 1);
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final at = (point.dy.round() * image.width + point.dx.round()) * 4;
    image.dispose();
    return Color.fromARGB(
      255,
      data.getUint8(at),
      data.getUint8(at + 1),
      data.getUint8(at + 2),
    );
  }

  Matcher looksLike(Color color) => predicate<Color>(
    (c) =>
        (c.r - color.r).abs() < 0.03 &&
        (c.g - color.g).abs() < 0.03 &&
        (c.b - color.b).abs() < 0.03,
    'looks like $color',
  );

  testWidgets('draws areas, markers and the background', (tester) async {
    await show(
      tester,
      pins: const [
        MapPin(
          position: _center,
          icon: MarkerIcon.dot(color: _red, size: 40),
        ),
      ],
    );
    final middle = tester.getCenter(find.byType(GpuMap));
    expect(await colorAt(tester, middle), looksLike(_red));
    expect(
      await colorAt(tester, middle + const Offset(50, 0)),
      looksLike(_green),
    );
    expect(await colorAt(tester, const Offset(5, 5)), looksLike(_background));
  });

  testWidgets('a drag moves the place under the finger', (tester) async {
    await show(tester);
    final start = tester.getCenter(find.byType(GpuMap));
    final place = map.screenToLatLng(start)!;
    final finger = await tester.startGesture(start);
    for (var i = 0; i < 10; i++) {
      await finger.moveBy(const Offset(-10, -5));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final under = map.latLngToScreen(place)!;
    expect((under - start - const Offset(-100, -50)).distance, lessThan(25));
    await finger.up();
    await settle(tester);
    expect(map.camera.center.longitude, greaterThan(_center.longitude));
  });

  testWidgets('the wheel zooms around the mouse', (tester) async {
    await show(tester);
    final at = tester.getCenter(find.byType(GpuMap)) + const Offset(120, 60);
    final place = map.screenToLatLng(at)!;
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
    for (var i = 0; i < 4; i++) {
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await settle(tester);
    expect(map.camera.zoom, greaterThan(14.2));
    expect((map.latLngToScreen(place)! - at).distance, lessThan(1));
  });

  testWidgets('two fingers zoom and turn', (tester) async {
    await show(tester);
    final middle = tester.getCenter(find.byType(GpuMap));
    final a = await tester.startGesture(middle - const Offset(60, 0));
    final b = await tester.startGesture(
      middle + const Offset(60, 0),
      pointer: 7,
    );
    for (var i = 0; i < 15; i++) {
      await a.moveBy(const Offset(-6, -5));
      await b.moveBy(const Offset(6, 5));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await settle(tester);
    expect(map.camera.zoom, greaterThan(14.4));
    expect(map.camera.bearing.abs(), greaterThan(5));
  });

  testWidgets('two fingers side by side tilt', (tester) async {
    await show(tester);
    final middle = tester.getCenter(find.byType(GpuMap));
    final a = await tester.startGesture(middle - const Offset(40, 0));
    final b = await tester.startGesture(
      middle + const Offset(40, 0),
      pointer: 7,
    );
    for (var i = 0; i < 20; i++) {
      await a.moveBy(const Offset(0, -6));
      await b.moveBy(const Offset(0, -6));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await settle(tester);
    expect(map.camera.pitch, greaterThan(10));
  });

  testWidgets('taps find a marker, an area, and nothing', (tester) async {
    const pin = MapPin(position: _center, icon: MarkerIcon.pin(size: 40));
    await show(tester, pins: const [pin]);
    final middle = tester.getCenter(find.byType(GpuMap));
    Future<void> tap(Offset at) async {
      hits.clear();
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    await tap(middle - const Offset(0, 15));
    expect(hits, [pin]);
    await tap(middle + const Offset(60, 20));
    expect(hits.single, isA<MapFeatureHit>());
    await tap(const Offset(8, 8));
    expect(hits, isEmpty);
  });

  testWidgets('the keyboard moves the map that was clicked', (tester) async {
    await show(tester);
    final mouse = await tester.startGesture(
      tester.getCenter(find.byType(GpuMap)),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(map.camera.center.longitude, greaterThan(_center.longitude));
  }, skip: defaultTargetPlatform == TargetPlatform.android);

  testWidgets('markers glide when the list is built again', (tester) async {
    const icon = MarkerIcon.dot(color: _red, size: 40);
    await show(
      tester,
      pins: const [MapPin(id: 1, position: _center, icon: icon)],
    );
    final middle = tester.getCenter(find.byType(GpuMap));
    final there = middle + const Offset(80, 0);
    final to = map.screenToLatLng(there)!;
    final widget = tester.widget<GpuMap>(find.byType(GpuMap));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery.fromView(
          view: tester.view,
          child: GpuMap(
            controller: map,
            initialCamera: widget.initialCamera,
            backgroundColor: _background,
            showAttribution: false,
            layers: [
              widget.layers.first,
              MarkerLayer(
                markers: [MapPin(id: 1, position: to, icon: icon)],
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(await colorAt(tester, there), looksLike(_red));
    expect(await colorAt(tester, middle), looksLike(_green));
  });
}
