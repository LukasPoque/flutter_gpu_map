import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const berlin = LatLng(52.52, 13.405);
  const red = Color(0xFFFF0000);
  const background = Color(0xFF336699);

  Widget mapWith(MapController controller) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: SizedBox(
        width: 400,
        height: 300,
        child: GpuMap(
          controller: controller,
          layers: const [],
          backgroundColor: background,
          children: const [
            MapMarker(
              position: berlin,
              child: SizedBox(
                width: 40,
                height: 40,
                child: ColoredBox(color: red),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<Color> pixel(ui.Image image, int x, int y) async {
    final data = (await image.toByteData())!;
    final i = (y * image.width + x) * 4;
    return Color.fromARGB(
      data.getUint8(i + 3),
      data.getUint8(i),
      data.getUint8(i + 1),
      data.getUint8(i + 2),
    );
  }

  testWidgets('a snapshot is the map, as large as it is on the screen', (
    tester,
  ) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(mapWith(controller));
    await tester.pump();
    await tester.runAsync(() async {
      final image = await controller.snapshot(pixelRatio: 1);
      expect(image.width, 400);
      expect(image.height, 300);
      expect(await pixel(image, 390, 10), background);
      // The marker is a widget over the map: not in it.
      expect(await pixel(image, 200, 150), isNot(red));
      final both = await controller.snapshot(pixelRatio: 2, withChildren: true);
      expect(both.width, 800);
      expect(await pixel(both, 400, 300), red);
      image.dispose();
      both.dispose();
    });
  });

  test('there is no snapshot of a map that is not on the screen', () {
    expect(MapController().snapshot(), throwsStateError);
  });
}
