import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/labels/label_placer.dart';
import 'package:flutter_gpu_map/src/labels/marker_atlas.dart';
import 'package:flutter_gpu_map/src/labels/marker_set.dart';
import 'package:flutter_gpu_map/src/render/marker_renderer.dart';
import 'package:flutter_gpu_map/src/render/vector_tile_renderer.dart';
import 'package:flutter_scene/scene.dart' show Scene;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// Loaded ground at a height of 500 scene units everywhere.
class _Plateau implements ViewportTerrain {
  const _Plateau();

  @override
  double get centerElevation => 500;

  @override
  double get minHeight => 0;

  @override
  double get maxHeight => 500;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) => 500;
}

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

/// Pictures without a GPU: every icon 20 by 30 logical pixels, every text
/// 50 by 20.
class _AnyCells implements MarkerCells {
  @override
  MarkerCell? iconCell(MarkerIcon icon) =>
      const MarkerCell(0, 0, 0.2, 0.3, 20, 30);

  @override
  MarkerCell? textCell(String text) => const MarkerCell(0.5, 0, 1, 0.2, 50, 20);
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

/// Places the markers of [renderer] as the map does after the frames of
/// its layers: without a GPU the renderer draws nothing and hands nothing
/// to the placement, and a marker the placement does not show takes no tap.
void _placeMarkers(MarkerRenderer renderer, MapViewport viewport) {
  final set = renderer.markerSet;
  var dx = set.originX - viewport.centerX;
  dx -= dx.roundToDouble();
  LabelPlacer().place([
    LayerLabels()..add(
      set,
      dx * WebMercator.worldSize,
      -(set.originY - viewport.centerY) * WebMercator.worldSize,
    ),
  ], viewport);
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
        _placeMarkers(renderer, viewport);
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

  group('MarkerRenderer, more', () {
    /// A renderer of [layer] on a map without a GPU, with its picture made.
    Future<(MarkerRenderer, MapController, _Host, MapFrame Function())> started(
      WidgetTester tester,
      MarkerLayer layer, {
      double pixelRatio = 2,
    }) async {
      final controller = MapController(
        camera: const MapCamera(center: _berlin, zoom: 15),
      )..attach(_size, minZoom: 0, maxZoom: 22, maxPitch: 60);
      addTearDown(controller.dispose);
      final renderer = layer.createRenderer() as MarkerRenderer;
      final host = _Host(controller);
      renderer.attach(host);
      MapFrame frame() => MapFrame(
        viewport: controller.viewport!,
        deltaSeconds: 0.05,
        pixelRatio: pixelRatio,
      );
      renderer.frame(frame());
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && renderer.markerSet.length == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          renderer.frame(frame());
        }
      });
      return (renderer, controller, host, frame);
    }

    /// Runs [body] with the lines `debugPrint` prints kept in [lines].
    Future<void> printing(
      List<String> lines,
      Future<void> Function() body,
    ) async {
      final previous = debugPrint;
      debugPrint = (message, {wrapWidth}) => lines.add(message ?? '');
      try {
        await body();
      } finally {
        debugPrint = previous;
      }
    }

    testWidgets('a marker the placement does not show takes no tap', (
      tester,
    ) async {
      await _withoutMaterials(() async {
        const pin = MapPin(position: _berlin);
        final (renderer, controller, _, _) = await started(
          tester,
          const MarkerLayer(markers: [pin]),
        );
        final viewport = controller.viewport!;
        final at = controller.latLngToScreen(_berlin)! - const Offset(0, 15);
        // Not placed yet: not shown, so not drawn.
        expect(renderer.markerSet.shown[0], 0);
        expect(renderer.hitTest(viewport, at), isNull);
        expect(renderer.featuresIn(viewport, Offset.zero & _size), isEmpty);
        _placeMarkers(renderer, viewport);
        expect(renderer.hitTest(viewport, at), isA<MapFeatureHit>());
        expect(
          renderer.featuresIn(viewport, Offset.zero & _size),
          hasLength(1),
        );
        renderer.dispose();
      });
    });

    testWidgets('a tap while the set waits for a new picture names the '
        'marker that is drawn there', (tester) async {
      await _withoutMaterials(() async {
        const a = MapPin(position: _berlin, id: 'a');
        const b = MapPin(position: LatLng(52.521, 13.40), id: 'b');
        final (renderer, controller, _, frame) = await started(
          tester,
          const MarkerLayer(markers: [a, b]),
        );
        expect(renderer.markerSet.length, 2);
        _placeMarkers(renderer, controller.viewport!);
        // A new marker comes first in the list, with an icon the picture
        // does not hold: the set keeps showing a and b meanwhile.
        const c = MapPin(
          position: LatLng(52.519, 13.40),
          icon: MarkerIcon.dot(color: ui.Color(0xFF00FF00)),
          id: 'c',
        );
        final layer = MarkerLayer(markers: const [c, a, b]);
        renderer.updateLayer(layer);
        renderer.frame(frame());
        expect(renderer.markerSet.pinAt(1), b, reason: 'still the old set');
        // The user taps the pin of b, which is drawn there.
        final at = controller.latLngToScreen(b.position)!;
        final hit =
            renderer.hitTest(controller.viewport!, at - const Offset(0, 15))
                as MapFeatureHit;
        expect(hit.layer, same(layer));
        // GpuMap gives the hit to `hit.layer.handleTap`, which asks
        // `markerOf`: the pin the user tapped is b.
        expect(layer.markerOf(hit.feature!), b);
        renderer.dispose();
      });
    });

    testWidgets('a list changed in place, as the docs of onMarkerDragEnd '
        'show, moves the marker', (tester) async {
      await _withoutMaterials(() async {
        final pins = [const MapPin(position: _berlin, draggable: true)];
        void dropped(MapPin marker, LatLng position) {}
        final (renderer, _, _, frame) = await started(
          tester,
          MarkerLayer(markers: pins, onMarkerDragEnd: dropped),
        );
        expect(renderer.markerSet.length, 1);
        const there = LatLng(52.53, 13.41);
        // `onMarkerDragEnd: (marker, position) => setState(() {
        //   pins[pins.indexOf(marker)] = MapPin(position: position, ...);
        // })`, and the build makes the layer again with `pins`.
        pins[pins.indexOf(pins.first)] = const MapPin(
          position: there,
          draggable: true,
        );
        renderer.updateLayer(
          MarkerLayer(markers: pins, onMarkerDragEnd: dropped),
        );
        for (var i = 0; i < 10; i++) {
          renderer.frame(frame());
        }
        // The layer with clusters takes the change (it compares a copy of
        // the list), and so does the one without.
        expect(renderer.markerSet.pinAt(0).position, there);
        renderer.dispose();
      });
    });

    testWidgets('more icons than one picture holds: the markers whose icons '
        'fit show, the picture is made once, and it is said once', (
      tester,
    ) async {
      final lines = <String>[];
      await printing(lines, () async {
        await _withoutMaterials(() async {
          // Photos of 64 logical pixels on a screen of 3 pixels per logical
          // pixel: 400 fit into 4096 by 4096 pixels.
          final pins = [
            for (var i = 0; i < 450; i++)
              MapPin(
                position: LatLng(52.52 + i * 1e-5, 13.40),
                icon: MarkerIcon.dot(size: 64, color: ui.Color(0xFF000000 | i)),
              ),
          ];
          final (renderer, controller, host, frame) = await started(
            tester,
            MarkerLayer(markers: pins),
            pixelRatio: 3,
          );
          final builds = host.frames;
          await tester.runAsync(() async {
            for (var i = 0; i < 20; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              renderer.frame(frame());
            }
          });
          expect(renderer.markerSet.length, 450);
          expect(renderer.waitsForMarkers, isFalse);
          expect(host.frames, builds, reason: 'no picture made again');
          // The first ones fit; the last ones are left out: not drawn, not
          // hit, and they keep no label away.
          final viewport = controller.viewport!;
          _placeMarkers(renderer, viewport);
          final set = renderer.markerSet;
          expect(set.sprites.first.icon, isNotNull);
          expect(set.sprites.last.icon, isNull);
          expect(set.shown.last, 0);
          final last = controller.latLngToScreen(pins.last.position)!;
          final hit = renderer.hitTest(viewport, last) as MapFeatureHit?;
          expect(hit == null || hit.feature!.id != 449, isTrue);
          // A text more makes a new picture, but says nothing again.
          renderer.updateLayer(
            MarkerLayer(
              markers: [
                ...pins.take(449),
                MapPin(position: pins.last.position, label: 'More'),
              ],
            ),
          );
          await tester.runAsync(() async {
            for (var i = 0; i < 100 && set.pinAt(449).label == null; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              renderer.frame(frame());
            }
          });
          expect(set.pinAt(449).label, 'More');
          renderer.dispose();
        });
      });
      expect(lines.where((line) => line.contains('flutter_gpu_map')), [
        allOf(contains('50 markers are left out'), contains('icons')),
      ]);
    });

    testWidgets('texts that do not fit are said once, not with every '
        'picture', (tester) async {
      final lines = <String>[];
      await printing(lines, () async {
        await _withoutMaterials(() async {
          final pins = [
            for (var i = 0; i < 3000; i++)
              MapPin(
                position: LatLng(52.52 + i * 1e-6, 13.40),
                label: 'A long name of a place $i',
              ),
          ];
          final (renderer, _, _, frame) = await started(
            tester,
            MarkerLayer(markers: pins, labelSize: 40),
            pixelRatio: 3,
          );
          expect(renderer.markerSet.length, 3000);
          // Another text: another picture, and the same texts left out.
          renderer.updateLayer(
            MarkerLayer(
              markers: [
                ...pins.skip(1),
                const MapPin(position: _berlin, label: 'New'),
              ],
              labelSize: 40,
            ),
          );
          await tester.runAsync(() async {
            for (
              var i = 0;
              i < 100 && renderer.markerSet.pinAt(2999).label != 'New';
              i++
            ) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              renderer.frame(frame());
            }
          });
          expect(renderer.markerSet.pinAt(2999).label, 'New');
          renderer.dispose();
        });
      });
      expect(lines.where((line) => line.contains('flutter_gpu_map')), [
        allOf(contains('without their texts'), contains('4096')),
      ]);
    });

    testWidgets('after one picture failed, new markers still show', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      await _withoutMaterials(() async {
        final previous = FlutterError.onError;
        FlutterError.onError = (details) {
          if ('${details.context}'.contains('pictures of markers')) {
            errors.add(details);
            return;
          }
          previous?.call(details);
        };
        // An icon whose picture the app released too early.
        final image = (await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawRect(
            const Rect.fromLTWH(0, 0, 4, 4),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
          return recorder.endRecording().toImage(4, 4);
        }))!;
        final icon = MarkerIcon.image(image, size: 4);
        image.dispose();
        final broken = MarkerLayer(
          markers: [MapPin(position: _berlin, icon: icon)],
        );
        final (renderer, _, _, frame) = await started(tester, broken);
        expect(errors, hasLength(1), reason: 'the picture failed');
        // Nothing to wait for. (`isLoading` also waits for the material, which
        // does not load without a GPU.)
        expect(renderer.waitsForMarkers, isFalse);
        // The same markers again are not tried again.
        renderer.updateLayer(MarkerLayer(markers: broken.markers));
        await tester.runAsync(() async {
          for (var i = 0; i < 5; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            renderer.frame(frame());
          }
        });
        expect(errors, hasLength(1));
        // The app gives the layer markers with a sound icon.
        renderer.updateLayer(
          const MarkerLayer(markers: [MapPin(position: _berlin)]),
        );
        await tester.runAsync(() async {
          for (var i = 0; i < 50 && renderer.markerSet.length == 0; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            renderer.frame(frame());
          }
        });
        expect(renderer.markerSet.length, 1);
        renderer.dispose();
      });
    });
  });

  group('MarkerLayer with clusters, more', () {
    /// The sprites of the tile of [layer] around Berlin at zoom 16, in the
    /// order they are drawn.
    Future<List<LabelSprite>> spritesOf(
      WidgetTester tester,
      MarkerLayer layer,
    ) async {
      final style = layer.effectiveStyle;
      final id = _tileOf(_berlin, 16);
      final bytes = await tester.runAsync(() => layer.data.tile(id));
      final mesh = buildTileMesh(
        TileBuildJob(bytes: bytes!, tile: id, styleZoom: 16, style: style),
      );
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
      return atlas!.sprites;
    }

    testWidgets('the z order holds across kinds of markers without '
        'clusters, within one kind with them', (tester) async {
      const pins = [
        MapPin(position: _berlin, label: 'Low'),
        // A bus turned with the map, in front of everything else.
        MapPin(
          position: LatLng(52.5201, 13.4002),
          label: 'High',
          rotation: 90,
          zIndex: 5,
        ),
        // A dot, behind everything else.
        MapPin(
          position: LatLng(52.5202, 13.4001),
          label: 'Dot',
          icon: MarkerIcon.dot(),
          zIndex: -5,
        ),
      ];
      // Without clusters: by z order, whatever the kind.
      final set = MarkerSet()..update(pins, _AnyCells());
      expect(
        [for (final i in set.drawOrder) pins[i].label],
        ['Dot', 'Low', 'High'],
      );
      // With clusters each kind is a symbol layer of its own, and the
      // layers keep their order: turned pins, then upright pins, then dots.
      final sprites = await spritesOf(
        tester,
        const MarkerLayer(markers: pins, cluster: MapClustering(maxZoom: 12)),
      );
      expect(sprites.map((s) => s.text), ['High', 'Low', 'Dot']);
    });

    testWidgets('a marker of opacity 0 is left out of the tiles', (
      tester,
    ) async {
      const pins = [
        MapPin(position: _berlin, label: 'Ghost', opacity: 0),
        MapPin(position: LatLng(52.5201, 13.4002), label: 'Seen'),
      ];
      final layer = MarkerLayer(
        markers: pins,
        cluster: const MapClustering(maxZoom: 12),
      );
      final sprites = await spritesOf(tester, layer);
      // Not drawn, so not hit, and it keeps no label away.
      expect(sprites.map((s) => s.text), ['Seen']);
      // Its feature is not in the data, and the others keep their place in
      // the list as their id.
      expect(layer.data.features, hasLength(1));
      expect(layer.markerOf(layer.data.features.single), pins[1]);
      // Nor is it counted in a cluster.
      final far = MarkerLayer(
        markers: const [
          MapPin(position: _berlin, opacity: 0),
          MapPin(position: _berlin),
        ],
        cluster: const MapClustering(minPoints: 2),
      );
      expect(far.data.features, hasLength(1));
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

  testWidgets('a marker added to a resting map stands on the terrain', (
    tester,
  ) async {
    await _withoutMaterials(() async {
      final controller = MapController(
        camera: const MapCamera(center: _berlin, zoom: 15),
      );
      final viewport = MapViewport(
        controller.camera,
        _size,
        terrain: const _Plateau(),
      );
      MarkerLayer layerOf(List<LatLng> places) => MarkerLayer(
        glideDuration: Duration.zero,
        markers: [for (final place in places) MapPin(position: place)],
      );
      final layer = layerOf([_berlin]);
      final renderer = layer.createRenderer() as MarkerRenderer;
      renderer.attach(_Host(controller));
      void frame() => renderer.frame(
        MapFrame(viewport: viewport, deltaSeconds: 0.016, pixelRatio: 1),
      );
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && renderer.markerSet.length == 0; i++) {
          frame();
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      frame();
      expect(renderer.markerSet.heightOf(0), 500);

      // Nothing but the list changes: one jumps, one is new.
      renderer.updateLayer(
        layerOf(const [LatLng(52.521, 13.40), LatLng(52.52, 13.402)]),
      );
      frame();
      expect(renderer.markerSet.length, 2);
      expect(renderer.markerSet.heightOf(0), 500);
      expect(renderer.markerSet.heightOf(1), 500);
      renderer.dispose();
      controller.dispose();
    });
  });
}
