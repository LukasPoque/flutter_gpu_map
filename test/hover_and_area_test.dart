import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart';
import 'package:flutter_gpu_map/src/widgets/hover_tracker.dart';
import 'package:flutter_gpu_map/src/widgets/map_gestures.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feature_hit_test.dart' show tile, styleOf;

const _black = ZoomColor(Color(0xFF000000));

void main() {
  group('findFeaturesIn', () {
    const areas = FillStyle(id: 'areas', sourceLayer: 'areas', color: _black);
    const roads = LineStyle(
      id: 'roads',
      sourceLayer: 'roads',
      color: _black,
      width: ZoomDouble(4),
    );
    const places = CircleStyle(
      id: 'places',
      sourceLayer: 'places',
      radius: ZoomDouble(5),
    );
    const buildings = ExtrusionStyle(
      id: 'buildings',
      sourceLayer: 'areas',
      color: _black,
      heightProperty: 'height',
    );

    // A rectangle of the tile, in its units of 4096, as fractions.
    List<double> rect(double x0, double y0, double x1, double y1) => [
      x0 / 4096, y0 / 4096, //
      x1 / 4096, y0 / 4096,
      x1 / 4096, y1 / 4096,
      x0 / 4096, y1 / 4096,
    ];

    Set<String> namesIn(List<StyleLayer> layers, List<double> area) => {
      for (final found in findFeaturesIn(
        tile(),
        styleOf(layers),
        area: area,
        zoom: 14,
      ))
        '${found.layer.id}:${found.feature['kind'] ?? found.feature['name']}',
    };

    test('finds what lies in the area, of every kind', () {
      expect(namesIn([areas, roads, places], rect(0, 0, 4096, 4096)), {
        'areas:park',
        'areas:lake',
        'roads:Main Street',
        'places:Fountain',
        'places:Kiosk',
      });
    });

    test('finds an area that only touches the edge of the query', () {
      // The query lies inside the lake, no corner of the lake in it.
      expect(namesIn([areas], rect(2100, 2100, 2200, 2200)), {'areas:lake'});
      // The query crosses the edge of the park.
      expect(namesIn([areas], rect(900, 1200, 1100, 1300)), {'areas:park'});
    });

    test('a hole of an area is not the area', () {
      expect(namesIn([areas], rect(1450, 1450, 1550, 1550)), isEmpty);
    });

    test('finds a line that crosses the query without a point in it', () {
      expect(namesIn([roads], rect(1000, 2900, 1200, 3100)), {
        'roads:Main Street',
      });
      expect(namesIn([roads], rect(1000, 3200, 1200, 3400)), isEmpty);
    });

    test('finds only the points in the query', () {
      expect(namesIn([places], rect(0, 0, 1000, 1000)), {'places:Fountain'});
    });

    test('finds buildings by their footprint', () {
      expect(namesIn([buildings], rect(1900, 1900, 1950, 1950)), {
        'buildings:park',
        'buildings:lake',
      });
    });

    test('leaves out what the style hides', () {
      const hidden = FillStyle(
        id: 'areas',
        sourceLayer: 'areas',
        color: _black,
        minZoom: 16,
      );
      const parks = FillStyle(
        id: 'areas',
        sourceLayer: 'areas',
        color: _black,
        filter: Filter.eq('kind', 'park'),
      );
      expect(namesIn([hidden], rect(0, 0, 4096, 4096)), isEmpty);
      expect(namesIn([parks], rect(0, 0, 4096, 4096)), {'areas:park'});
    });

    test('works for a query that is not a rectangle', () {
      // A thin diagonal band from the top left to the bottom right corner:
      // the fountain lies on it, the kiosk far off.
      final band = [0.0, 0.0, 0.02, 0.0, 1.0, 0.98, 1.0, 1.0, 0.98, 1.0];
      expect(namesIn([places], band), {'places:Fountain'});
      expect(namesIn([areas], band), {'areas:park', 'areas:lake'});
    });
  });

  group('the hover of layers', () {
    const route = VectorTileLayer();
    const city = Tiles3DLayer(url: 'https://example.com/tileset.json');
    MapHit hitOn(MapLayer layer, double lat) => MapHit(
      layer: layer,
      position: LatLng(lat, 0),
      altitude: 0,
      distance: 10,
    );

    test('tells a layer where the pointer is over it, and when it left', () {
      final tracker = HoverTracker<MapLayer>();
      final calls = <(MapLayer, double?)>[];
      void report(MapLayer layer, MapHit? hit) =>
          calls.add((layer, hit?.position.latitude));

      tracker.update({route: hitOn(route, 1), city: null}, report);
      tracker.update({route: hitOn(route, 2), city: null}, report);
      tracker.update({route: null, city: hitOn(city, 3)}, report);
      tracker.update({route: null, city: null}, report);
      tracker.update({route: null, city: null}, report);
      expect(calls, [
        (route, 1.0),
        (route, 2.0),
        (route, null),
        (city, 3.0),
        (city, null),
      ]);
    });

    test('says goodbye to every layer when the pointer leaves the map', () {
      final tracker = HoverTracker<MapLayer>();
      final calls = <(MapLayer, double?)>[];
      tracker.update({route: hitOn(route, 1), city: hitOn(city, 2)}, (l, h) {});
      tracker.leave((layer, hit) => calls.add((layer, hit?.position.latitude)));
      expect(calls, unorderedEquals([(route, null), (city, null)]));
      tracker.leave((layer, hit) => calls.add((layer, null)));
      expect(calls, hasLength(2), reason: 'nothing more to leave');
    });

    test('takes the cursor of the topmost layer under the pointer', () {
      final tracker = HoverTracker<MapLayer>();
      final cursors = {
        route: SystemMouseCursors.click,
        city: SystemMouseCursors.help,
      };
      MouseCursor cursorOf(MapLayer layer) => cursors[layer]!;
      // Layers are listed bottom first.
      tracker.update({route: hitOn(route, 1), city: hitOn(city, 2)}, (_, _) {});
      expect(tracker.cursor(cursorOf), SystemMouseCursors.help);
      tracker.update({route: hitOn(route, 1), city: null}, (_, _) {});
      expect(tracker.cursor(cursorOf), SystemMouseCursors.click);
      tracker.update({route: null, city: null}, (_, _) {});
      expect(tracker.cursor(cursorOf), MouseCursor.defer);
    });
  });

  group('the layers', () {
    test('handle hover when they have a callback or a cursor', () {
      expect(const VectorTileLayer().handlesHover, isFalse);
      expect(VectorTileLayer(onHover: (_) {}).handlesHover, isTrue);
      expect(
        const VectorTileLayer(cursor: SystemMouseCursors.click).handlesHover,
        isTrue,
      );
      expect(
        Tiles3DLayer(
          url: 'https://e.test/t.json',
          onHover: (_) {},
        ).handlesHover,
        isTrue,
      );
    });

    test('a layer that takes taps shows a hand by default', () {
      expect(
        VectorTileLayer(onTap: (_) {}).hoverCursor,
        SystemMouseCursors.click,
      );
      expect(const VectorTileLayer().hoverCursor, MouseCursor.defer);
      expect(
        VectorTileLayer(
          onTap: (_) {},
          cursor: SystemMouseCursors.help,
        ).hoverCursor,
        SystemMouseCursors.help,
      );
    });

    test('pass a hover on as the kind of hit they make', () {
      MapFeatureHit? seen;
      var left = false;
      final layer = VectorTileLayer(
        onHover: (hit) => hit == null ? left = true : seen = hit,
      );
      final controller = MapController();
      final hit = MapFeatureHit(
        layer: layer,
        position: const LatLng(1, 2),
        altitude: 0,
        distance: 1,
        styleLayer: const FillStyle(id: 'a', sourceLayer: 'a'),
        geometryType: GeometryType.polygon,
        properties: const {'name': 'Park'},
      );
      layer.handleHover(hit, controller);
      expect(seen, same(hit));
      layer.handleHover(null, controller);
      expect(left, isTrue);
    });
  });

  group('the ground under a screen area', () {
    const size = Size(800, 600);
    const berlin = LatLng(52.52, 13.405);

    test('is the ground under its corners', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14, bearing: 30),
        size,
      );
      final ground = viewport.groundUnder(
        const Rect.fromLTWH(100, 50, 200, 100),
      );
      expect(ground, hasLength(4));
      final corner = viewport.screenToScene(const Offset(100, 50))!;
      expect(ground.first.x, closeTo(corner.x, 1e-6));
      expect(ground.first.z, closeTo(corner.z, 1e-6));
    });

    test('ends where the map ends, above the horizon', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14, pitch: 80),
        size,
      );
      final ground = viewport.groundUnder(Offset.zero & size);
      expect(ground, hasLength(4));
      for (final p in ground) {
        final d = viewport.distanceTo(p.x, viewport.centerElevation, p.z);
        expect(d, lessThanOrEqualTo(viewport.farDistance * 1.001));
      }
    });
  });

  group('MapController.renderedFeatures', () {
    test('asks the map, for the whole view or an area', () {
      final controller = MapController();
      Rect? asked;
      controller.featureQuerier = (area) {
        asked = area;
        return const [];
      };
      controller.attach(
        const Size(800, 600),
        minZoom: 0,
        maxZoom: 22,
        maxPitch: 60,
      );
      controller.renderedFeatures();
      expect(asked, const Rect.fromLTWH(0, 0, 800, 600));
      controller.renderedFeatures(area: const Rect.fromLTWH(10, 20, 30, 40));
      expect(asked, const Rect.fromLTWH(10, 20, 30, 40));
    });

    test('is empty before the map is there', () {
      expect(MapController().renderedFeatures(), isEmpty);
    });
  });

  group('MapGestures', () {
    testWidgets('tells where the mouse hovers, and when it leaves', (
      tester,
    ) async {
      final controller = MapController();
      addTearDown(controller.dispose);
      final seen = <Offset?>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 200,
              height: 200,
              child: MapGestures(
                controller: controller,
                enabled: true,
                onHover: seen.add,
                cursor: SystemMouseCursors.click,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      final topLeft = tester.getTopLeft(find.byType(MapGestures));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(topLeft + const Offset(50, 60));
      await mouse.moveTo(topLeft + const Offset(70, 80));
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(seen, [const Offset(50, 60), const Offset(70, 80), null]);
    });
  });
}
