import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

void main() {
  // No tiles: every request answers "no such tile".
  final offline = MockClient((_) async => http.Response('', 404));

  Widget app(Widget map) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: SizedBox(width: 800, height: 600, child: map)),
  );

  testWidgets('markers follow the camera', (tester) async {
    final controller = MapController(
      camera: const MapCamera(center: LatLng(52.52, 13.405), zoom: 14),
    );
    addTearDown(controller.dispose);
    const key = Key('marker');
    await tester.pumpWidget(
      app(
        GpuMap(
          controller: controller,
          layers: [
            VectorTileLayer(httpClient: offline, style: MapStyles.osm()),
          ],
          children: const [
            MapMarker(
              position: LatLng(52.52, 13.405),
              child: SizedBox(key: key, width: 20, height: 20),
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    final mapCenter = tester.getCenter(find.byType(GpuMap));
    expect(tester.getCenter(find.byKey(key)), mapCenter);
    expect(controller.size, const Size(800, 600));

    // Pan the map 100 px to the right: the marker goes with the ground.
    controller.drag(const Offset(400, 300), const Offset(500, 300));
    await tester.pump();
    final moved = tester.getCenter(find.byKey(key));
    expect(moved.dx, closeTo(mapCenter.dx + 100, 0.01));
    expect(moved.dy, closeTo(mapCenter.dy, 0.01));

    // A marker far outside the view is not built at all... or at least is
    // not on screen.
    controller.moveTo(center: const LatLng(-33.87, 151.21));
    await tester.pump();
    final marker = find.byKey(key);
    if (marker.evaluate().isNotEmpty) {
      final at = tester.getCenter(marker);
      expect(
        const Rect.fromLTWH(
          0,
          0,
          800,
          600,
        ).contains(at - (mapCenter - const Offset(400, 300))),
        isFalse,
      );
    }
  });

  testWidgets('a marker shows once a map that started without a size has one', (
    tester,
  ) async {
    // Android lays out the first frame before the view has a size.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size.zero;
    addTearDown(tester.view.reset);
    const key = Key('marker');
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: GpuMap(
          initialCamera: const MapCamera(
            center: LatLng(52.52, 13.405),
            zoom: 14,
          ),
          layers: [
            VectorTileLayer(httpClient: offline, style: MapStyles.osm()),
          ],
          children: const [
            MapMarker(
              position: LatLng(52.52, 13.405),
              child: SizedBox(key: key, width: 20, height: 20),
            ),
          ],
        ),
      ),
    );
    expect(find.byKey(key), findsNothing);

    // The view gets its size; nothing else changes, the camera least of all.
    tester.view.physicalSize = const Size(800, 600);
    await tester.pump();
    expect(tester.getCenter(find.byKey(key)), const Offset(400, 300));
  });

  testWidgets('camera animations run and gestures move the map', (
    tester,
  ) async {
    final controller = MapController(
      camera: const MapCamera(center: LatLng(52.52, 13.405), zoom: 14),
    );
    addTearDown(controller.dispose);
    final cameras = <MapCamera>[];
    LatLng? tapped;
    await tester.pumpWidget(
      app(
        GpuMap(
          controller: controller,
          layers: [VectorTileLayer(httpClient: offline)],
          onCameraChanged: cameras.add,
          onTap: (position) => tapped = position,
        ),
      ),
    );

    var done = false;
    controller
        .animateTo(zoom: 16, duration: const Duration(milliseconds: 300))
        .then((_) => done = true);
    await tester.pumpAndSettle();
    expect(done, isTrue);
    expect(controller.camera.zoom, closeTo(16, 1e-9));
    expect(cameras, isNotEmpty);

    final before = controller.camera.center;
    await tester.drag(find.byType(GpuMap), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(controller.camera.center.longitude, greaterThan(before.longitude));

    await tester.tapAt(tester.getCenter(find.byType(GpuMap)));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(tapped, isNotNull);
    expect(
      tapped!.longitude,
      closeTo(controller.camera.center.longitude, 1e-6),
    );
  });

  testWidgets('without Flutter GPU the map explains itself', (tester) async {
    // flutter_test has no Flutter GPU, like an app that did not enable it.
    await tester.pumpWidget(
      app(
        GpuMap(
          layers: [
            VectorTileLayer(
              httpClient: offline,
              style: MapStyles.openFreeMap(theme: MapTheme.dark),
            ),
          ],
        ),
      ),
    );
    expect(find.textContaining('Flutter GPU is not available'), findsOneWidget);
    final background = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(GpuMap),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(background.color, MapTheme.dark.land);
  });

  testWidgets('children can reach the controller', (tester) async {
    MapController? found;
    await tester.pumpWidget(
      app(
        GpuMap(
          initialCamera: const MapCamera(center: LatLng(1, 2), zoom: 3),
          layers: const [],
          children: [
            Builder(
              builder: (context) {
                found = GpuMap.controllerOf(context);
                return const SizedBox();
              },
            ),
          ],
        ),
      ),
    );
    expect(found, isNotNull);
    expect(found!.camera.center, const LatLng(1, 2));
    expect(found!.camera.zoom, 3);
  });
}
