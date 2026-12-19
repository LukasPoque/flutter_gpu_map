import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const berlin = LatLng(52.52, 13.405);
  final offline = MockClient((_) async => http.Response('', 404));

  MapController controllerAtBerlin() {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Widget mapWith(
    MapController controller, {
    MapInteractions interactions = MapInteractions.all,
    String? semanticsLabel,
    List<Widget> children = const [],
    Widget? before,
    bool disableAnimations = false,
  }) => MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          ?before,
          SizedBox(
            width: 800,
            height: 500,
            child: GpuMap(
              controller: controller,
              interactions: interactions,
              semanticsLabel: semanticsLabel,
              layers: [
                VectorTileLayer(httpClient: offline, style: MapStyles.osm()),
              ],
              children: children,
            ),
          ),
        ],
      ),
    ),
  );

  // A click with the mouse gives the map the keyboard (a finger does not).
  Future<void> focusMap(WidgetTester tester) async {
    await tester.tap(find.byType(GpuMap), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
  }

  group('the keyboard', () {
    testWidgets('pans with the arrows once the map has the focus', (
      tester,
    ) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(mapWith(controller));
      await focusMap(tester);
      final before = controller.camera.center;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(controller.camera.center.longitude, greaterThan(before.longitude));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(controller.camera.center.latitude, greaterThan(before.latitude));
    });

    testWidgets('zooms with plus and minus', (tester) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(mapWith(controller));
      await focusMap(tester);
      final zoom = controller.camera.zoom;
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pumpAndSettle();
      expect(controller.camera.zoom, closeTo(zoom + 1, 1e-6));
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.pumpAndSettle();
      expect(controller.camera.zoom, closeTo(zoom, 1e-6));
    });

    testWidgets('turns and tilts with Shift and the arrows', (tester) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(mapWith(controller));
      await focusMap(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(controller.camera.bearing, isNot(0));
      expect(controller.camera.pitch, greaterThan(0));
    });

    testWidgets('can be switched off', (tester) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(
        mapWith(
          controller,
          interactions: const MapInteractions(keyboard: false),
        ),
      );
      await focusMap(tester);
      final camera = controller.camera;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pumpAndSettle();
      expect(controller.camera, camera);
    });

    testWidgets('leaves the keys of a text field alone', (tester) async {
      final controller = controllerAtBerlin();
      final text = TextEditingController();
      addTearDown(text.dispose);
      await tester.pumpWidget(
        mapWith(
          controller,
          before: SizedBox(
            width: 300,
            height: 40,
            child: EditableText(
              controller: text,
              focusNode: FocusNode(),
              style: const TextStyle(),
              cursorColor: const Color(0xFF000000),
              backgroundCursorColor: const Color(0xFF000000),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      final camera = controller.camera;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.pumpAndSettle();
      expect(controller.camera, camera);
    });
  });

  group('accessibility', () {
    testWidgets('the map is one region that tells where it is', (tester) async {
      final semantics = tester.ensureSemantics();
      final controller = controllerAtBerlin();
      await tester.pumpWidget(mapWith(controller));
      final node = tester.getSemantics(find.byType(GpuMap));
      expect(node.label, contains('Map'));
      expect(node.value, contains('zoom 14'));
      semantics.dispose();
    });

    testWidgets('an app can describe the map itself', (tester) async {
      final semantics = tester.ensureSemantics();
      final controller = controllerAtBerlin();
      await tester.pumpWidget(
        mapWith(controller, semanticsLabel: 'Shops near you'),
      );
      expect(
        tester.getSemantics(find.byType(GpuMap)).label,
        contains('Shops near you'),
      );
      semantics.dispose();
    });

    testWidgets('a screen reader zooms with increase and decrease', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final controller = controllerAtBerlin();
      await tester.pumpWidget(mapWith(controller));
      final node = tester.getSemantics(find.byType(GpuMap));
      node.owner!.performAction(node.id, SemanticsAction.increase);
      await tester.pumpAndSettle();
      expect(controller.camera.zoom, closeTo(15, 1e-6));
      semantics.dispose();
    });

    testWidgets('a marker is a button with its label', (tester) async {
      final semantics = tester.ensureSemantics();
      final controller = controllerAtBerlin();
      await tester.pumpWidget(
        mapWith(
          controller,
          children: [
            MapMarker(
              position: berlin,
              semanticsLabel: 'Bakery',
              onTap: () {},
              child: const SizedBox(width: 30, height: 30),
            ),
          ],
        ),
      );
      expect(find.bySemanticsLabel('Bakery'), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Bakery')),
        isSemantics(label: 'Bakery', isButton: true, hasTapAction: true),
      );
      semantics.dispose();
    });

    testWidgets('the scale bar reads its distance', (tester) async {
      final semantics = tester.ensureSemantics();
      final controller = controllerAtBerlin();
      await tester.pumpWidget(
        mapWith(
          controller,
          children: [
            MapScaleBar(builder: (context, scales) => const SizedBox()),
          ],
        ),
      );
      expect(find.bySemanticsLabel(RegExp('Scale: .* m')), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a scale bar may stand in the map as a Positioned', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final controller = controllerAtBerlin();
      await tester.pumpWidget(
        mapWith(
          controller,
          children: [
            MapScaleBar(
              builder: (context, scales) => const Positioned(
                left: 12,
                bottom: 12,
                child: SizedBox(width: 80, height: 4),
              ),
            ),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp('Scale: .* m')), findsOneWidget);
      expect(
        tester.getTopLeft(find.byType(SizedBox).last),
        Offset(12, tester.getSize(find.byType(GpuMap)).height - 16),
      );
      semantics.dispose();
    });

    testWidgets('reduced motion moves the camera without animating', (
      tester,
    ) async {
      final controller = controllerAtBerlin();
      await tester.pumpWidget(mapWith(controller, disableAnimations: true));
      unawaited(controller.flyTo(center: const LatLng(48.85, 2.35), zoom: 12));
      await tester.pump();
      expect(controller.camera.center, const LatLng(48.85, 2.35));
      expect(controller.isAnimating, isFalse);
    });
  });
}

void unawaited(Future<void> future) {}
