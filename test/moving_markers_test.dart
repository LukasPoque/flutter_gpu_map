import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/render/marker_renderer.dart';
import 'package:flutter_gpu_map/src/render/vector_tile_renderer.dart';
import 'package:flutter_scene/scene.dart' show Scene;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// A map without a GPU, for a renderer.
class _Host implements MapLayerHost {
  _Host(this.controller);

  @override
  final MapController controller;

  @override
  Scene get scene => throw UnimplementedError();

  @override
  MapTerrainSurface? get terrain => null;

  @override
  http.Client? get httpClient => null;

  @override
  List<MapCutout> cutoutsAbove(MapLayerRenderer renderer) => const [];

  @override
  bool hasCuttableBelow(MapLayerRenderer renderer) => false;

  int frames = 0;

  @override
  void requestFrame() => frames++;

  @override
  void layerMetadataChanged() {}

  final events = <MapEvent>[];

  @override
  void report(MapEvent event) => events.add(event);
}

const _berlin = LatLng(52.52, 13.40);
const _size = Size(800, 600);

TileId _tileOf(LatLng place, int zoom) {
  final p = WebMercator.project(place);
  final n = 1 << zoom;
  return TileId(zoom, (p.x * n).floor(), (p.y * n).floor());
}

/// Runs [body] with errors of the map's materials, which cannot load
/// without a GPU, kept out of the test's errors.
Future<void> _withoutMaterials(Future<void> Function() body) async {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if ('${details.context}'.contains('material')) return;
    previous?.call(details);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
}

void main() {
  group('MapPin', () {
    test('compares its turn, lying flat, z order, opacity and id', () {
      const pin = MapPin(position: _berlin);
      expect(pin.rotation, isNull);
      expect(pin.flat, isFalse);
      expect(pin.zIndex, 0);
      expect(pin.opacity, 1);
      for (final other in const [
        MapPin(position: _berlin, rotation: 0),
        MapPin(position: _berlin, flat: true),
        MapPin(position: _berlin, zIndex: 1),
        MapPin(position: _berlin, opacity: 0.5),
        MapPin(position: _berlin, id: 7),
      ]) {
        expect(other, isNot(pin));
      }
      // Built again, equal.
      final again = MapPin(
        position: const LatLng(52.52, 13.40),
        rotation: 45,
        flat: true,
        zIndex: 2,
        opacity: 0.5,
        id: 'bus 12',
      );
      const same = MapPin(
        position: _berlin,
        rotation: 45,
        flat: true,
        zIndex: 2,
        opacity: 0.5,
        id: 'bus 12',
      );
      expect(again, same);
      expect(again.hashCode, same.hashCode);
      expect('$again', contains('rotation: 45'));
    });
  });

  group('MarkerLayer', () {
    test('without clusters draws its markers without tiles', () {
      const plain = MarkerLayer(markers: [MapPin(position: _berlin)]);
      const clustered = MarkerLayer(
        markers: [MapPin(position: _berlin)],
        cluster: MapClustering(),
      );
      final fast = plain.createRenderer();
      final tiled = clustered.createRenderer();
      expect(fast, isA<MarkerRenderer>());
      expect(tiled, isA<VectorTileRenderer>());
      // Clusters that come or go need the other renderer.
      expect(fast.canUpdate(clustered), isFalse);
      expect(tiled.canUpdate(plain), isFalse);
      expect(fast.canUpdate(const MarkerLayer(markers: [])), isTrue);
      expect(
        tiled.canUpdate(
          const MarkerLayer(markers: [], cluster: MapClustering()),
        ),
        isTrue,
      );
      expect(
        VectorTileRenderer(
          const VectorTileLayer(),
        ).canUpdate(const VectorTileLayer()),
        isTrue,
      );
      expect(plain.glideDuration, const Duration(milliseconds: 300));
    });

    testWidgets('with clusters turns, lays down, orders and fades in tiles', (
      tester,
    ) async {
      final layer = MarkerLayer(
        markers: const [
          MapPin(position: _berlin, label: 'Plain'),
          MapPin(
            position: LatLng(52.5201, 13.4002),
            rotation: 90,
            label: 'Bus',
            zIndex: 2,
          ),
          // Further north, but drawn over the plain pin: a higher z order.
          MapPin(position: LatLng(52.5203, 13.4001), label: 'Top', zIndex: 1),
          MapPin(
            position: LatLng(52.5202, 13.4004),
            icon: MarkerIcon.dot(),
            flat: true,
            rotation: 45,
            opacity: 0.5,
          ),
        ],
        cluster: const MapClustering(maxZoom: 12),
      );
      final style = layer.effectiveStyle;
      final byId = {
        for (final s in style.layers.whereType<SymbolStyle>()) s.id: s,
      };
      expect(
        byId.keys,
        containsAll([
          'markers-center',
          'markers-bottom',
          'markers-bottom-map',
          'markers-center-flat',
        ]),
      );
      expect(byId.containsKey('markers-center-map'), isFalse);
      final turned = byId['markers-bottom-map']!;
      expect(turned.iconRotationAlignment, SymbolAlignment.map);
      expect(turned.iconPitchAlignment, SymbolAlignment.viewport);
      expect(iconKindOf(turned), LabelQuadKind.screenTurnedWithMap);
      final flat = byId['markers-center-flat']!;
      expect(iconKindOf(flat), LabelQuadKind.ground);
      expect(iconKindOf(byId['markers-bottom']!), LabelQuadKind.screen);
      // Lying markers are listed after standing ones: drawn under them.
      final ids = style.layers.map((s) => s.id).toList();
      expect(
        ids.indexOf('markers-center-flat'),
        greaterThan(ids.indexOf('markers-bottom-map')),
      );

      final features = layer.data.features;
      expect(features[1].properties['turn'], 'map');
      expect(features[1].properties['rotation'], 90);
      expect(features[3].properties['turn'], 'flat');
      expect(features[3].properties['opacity'], 0.5);
      expect(features[0].properties.containsKey('opacity'), isFalse);
      // A higher z order sorts after, whatever the latitude.
      expect(
        features[1].properties['sort'] as double,
        greaterThan(features[0].properties['sort'] as double),
      );

      // Where the clusters have fallen apart: icons of quads of their own,
      // turned by the material.
      final id = _tileOf(_berlin, 16);
      final bytes = await tester.runAsync(() => layer.data.tile(id));
      final mesh = buildTileMesh(
        TileBuildJob(bytes: bytes!, tile: id, styleZoom: 16, style: style),
      );
      expect(mesh.labels, hasLength(4));
      final atlas = await tester.runAsync(
        () => buildLabelAtlas(
          mesh.labels,
          style,
          16,
          pixelRatio: 1,
          sprites: style.images,
          maxOverlapping: 100,
        ),
      );
      final sprites = {for (final s in atlas!.sprites) s.text: s};
      expect(sprites['Plain']!.icon, isNull);
      final bus = sprites['Bus']!.icon!;
      expect(bus.kind, LabelQuadKind.screenTurnedWithMap);
      expect(bus.rotate, 90);
      // A pin turns about its tip.
      expect(bus.anchorY, bus.height);
      expect(sprites['Bus']!.anchorY, lessThanOrEqualTo(0));
      final dot = sprites['']!.icon!;
      expect(dot.kind, LabelQuadKind.ground);
      expect(dot.rotate, 45);
      expect(dot.opacity, 0.5);
      // Of the standing pins that are not turned, the one with the higher z
      // order is drawn later, though it is further north; the lying dot is
      // drawn first, under all of them.
      final order = atlas.sprites.map((s) => s.text).toList();
      expect(order.indexOf('Top'), greaterThan(order.indexOf('Plain')));
      expect(order.first, '');
    });
  });

  group('MarkerRenderer', () {
    testWidgets('finds markers by taps and areas, and gives them back', (
      tester,
    ) async {
      await _withoutMaterials(() async {
        final controller = MapController(
          camera: const MapCamera(center: _berlin, zoom: 15),
        )..attach(_size, minZoom: 0, maxZoom: 22, maxPitch: 60);
        addTearDown(controller.dispose);
        final tapped = <MapPin>[];
        final pins = [
          const MapPin(position: _berlin, label: 'Here', id: 'a'),
          const MapPin(
            position: LatLng(52.521, 13.40),
            icon: MarkerIcon.dot(),
            flat: true,
            id: 'b',
          ),
        ];
        var layer = MarkerLayer(markers: pins, onMarkerTap: tapped.add);
        final renderer = layer.createRenderer() as MarkerRenderer;
        final host = _Host(controller);
        renderer.attach(host);
        MapFrame frame() => MapFrame(
          viewport: controller.viewport!,
          deltaSeconds: 0.05,
          pixelRatio: 2,
        );
        expect(renderer.isLoading, isTrue);
        renderer.frame(frame());
        // The picture of the icons and texts is made in the background.
        await tester.runAsync(() async {
          for (var i = 0; i < 50 && renderer.markerSet.length == 0; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            renderer.frame(frame());
          }
        });
        expect(renderer.markerSet.length, 2);
        expect(host.events.whereType<MapLayerReady>(), hasLength(1));
        expect(renderer.layerLabels.tiles, isEmpty, reason: 'not drawn');

        final viewport = controller.viewport!;
        final at = controller.latLngToScreen(_berlin)!;
        // On the pin, a little above its tip.
        final hit = renderer.hitTest(viewport, at - const Offset(0, 15));
        expect(hit, isA<MapFeatureHit>());
        hit as MapFeatureHit;
        expect(hit.overlay, isTrue);
        expect(hit.properties['label'], 'Here');
        expect(layer.markerOf(hit.feature!), pins[0]);
        layer.handleTap(hit, controller);
        expect(tapped.single, pins[0]);
        // Beside it: nothing.
        expect(renderer.hitTest(viewport, at + const Offset(60, 0)), isNull);
        // The flat dot to the north.
        final north = controller.latLngToScreen(pins[1].position)!;
        final dot = renderer.hitTest(viewport, north) as MapFeatureHit?;
        expect(layer.markerOf(dot!.feature!), pins[1]);

        final everything = renderer.featuresIn(viewport, Offset.zero & _size);
        expect(everything, hasLength(2));
        expect(
          renderer.featuresIn(
            viewport,
            Rect.fromCenter(center: north, width: 4, height: 4),
          ),
          hasLength(1),
        );

        // The pin moves: it glides there, and is drawn there meanwhile.
        layer = MarkerLayer(
          markers: [
            const MapPin(position: LatLng(52.5205, 13.4005), id: 'a'),
            pins[1],
          ],
        );
        renderer.updateLayer(layer);
        renderer.frame(frame());
        expect(renderer.markerSet.isGliding, isTrue);
        expect(renderer.isLoading, isTrue);
        for (var i = 0; i < 10; i++) {
          renderer.frame(frame());
        }
        expect(renderer.markerSet.isGliding, isFalse);
        expect(
          renderer.markerSet.shownPositionOf(0).latitude,
          closeTo(52.5205, 1e-9),
        );
        // A label the picture does not hold yet needs a new one; until
        // then the markers stay as they are.
        renderer.updateLayer(
          MarkerLayer(
            markers: [
              const MapPin(
                position: LatLng(52.5205, 13.4005),
                label: 'New',
                id: 'a',
              ),
              pins[1],
            ],
          ),
        );
        renderer.frame(frame());
        expect(renderer.markerSet.pinAt(0).label, isNull);
        await tester.runAsync(() async {
          for (var i = 0; i < 50; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            renderer.frame(frame());
            if (renderer.markerSet.pinAt(0).label != null) break;
          }
        });
        expect(renderer.markerSet.pinAt(0).label, 'New');
        expect(renderer.isLoading, isFalse);
        renderer.dispose();
      });
    });

    testWidgets('jumps when the platform asks for less motion', (tester) async {
      await _withoutMaterials(() async {
        final controller = MapController(
          camera: const MapCamera(center: _berlin, zoom: 15),
        )..attach(_size, minZoom: 0, maxZoom: 22, maxPitch: 60);
        addTearDown(controller.dispose);
        final renderer =
            const MarkerLayer(
                  markers: [MapPin(position: _berlin)],
                ).createRenderer()
                as MarkerRenderer;
        renderer.attach(_Host(controller));
        MapFrame frame() => MapFrame(
          viewport: controller.viewport!,
          deltaSeconds: 0.016,
          pixelRatio: 1,
        );
        await tester.runAsync(() async {
          for (var i = 0; i < 50 && renderer.markerSet.length == 0; i++) {
            renderer.frame(frame());
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        controller.reduceMotion = true;
        renderer.updateLayer(
          const MarkerLayer(markers: [MapPin(position: LatLng(52.53, 13.41))]),
        );
        renderer.frame(frame());
        expect(renderer.markerSet.isGliding, isFalse);
        expect(
          renderer.markerSet.shownPositionOf(0).latitude,
          closeTo(52.53, 1e-9),
        );
        renderer.dispose();
      });
    });

    testWidgets('a dropped pin is put down, not glided', (tester) async {
      final controller = MapController(
        camera: const MapCamera(center: _berlin, zoom: 14),
      )..attach(_size, minZoom: 0, maxZoom: 22, maxPitch: 60);
      addTearDown(controller.dispose);
      const pin = MapPin(position: _berlin, draggable: true, rotation: 30);
      LatLng? droppedAt;
      final layer = MarkerLayer(
        markers: const [pin],
        onMarkerDragEnd: (_, position) => droppedAt = position,
      );
      final hit = MapFeatureHit(
        layer: layer,
        position: _berlin,
        altitude: 0,
        distance: 1,
        overlay: true,
        styleLayer: const SymbolStyle(id: 'markers'),
        geometryType: GeometryType.point,
        feature: MapFeature.point(_berlin, id: 0),
      );
      final anchor = controller.latLngToScreen(_berlin)!;
      final drag = layer.dragFor(hit, controller, anchor)!;
      // The picture under the finger is turned as the pin is.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(children: [drag.preview!(anchor)]),
        ),
      );
      final turn = tester.widget<Transform>(find.byType(Transform));
      expect(turn.transform.getRotation().entry(1, 0), closeTo(0.5, 1e-9));
      expect(MarkerLayer.dropped[pin], isNull);
      drag.end(anchor + const Offset(50, 0));
      expect(droppedAt, isNotNull);
      expect(MarkerLayer.dropped[pin], isTrue);
      MarkerLayer.dropped[pin] = null;
    });
  });

  test('a picture icon keeps its pixels in the picture of the markers', () {
    // The icon of an image paints it into its size in logical pixels: on a
    // canvas of 3 pixels per logical pixel, all its pixels are used.
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 30, 30),
      ui.Paint()..color = const ui.Color(0xFF00FF00),
    );
    final image = recorder.endRecording().toImageSync(30, 30);
    final icon = MarkerIcon.image(image, size: 10);
    expect(icon.painter.size, const Size(10, 10));
    image.dispose();
  });
}
