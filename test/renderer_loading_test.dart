import 'dart:async';
import 'dart:ui' show Color, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/render/contour_renderer.dart';
import 'package:flutter_gpu_map/src/render/raster_tile_renderer.dart';
import 'package:flutter_gpu_map/src/render/vector_tile_renderer.dart';
import 'package:flutter_scene/scene.dart' show Scene;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A map for one renderer, without a scene.
class LoadingHost implements MapLayerHost {
  LoadingHost(this.httpClient);

  @override
  final controller = MapController();

  @override
  final http.Client? httpClient;

  final events = <MapEvent>[];
  int frames = 0;

  @override
  Scene get scene => throw UnsupportedError('no scene in tests');

  @override
  MapTerrainSurface? get terrain => null;

  @override
  List<MapCutout> cutoutsAbove(MapLayerRenderer renderer) => const [];

  @override
  bool hasCuttableBelow(MapLayerRenderer renderer) => false;

  @override
  void requestFrame() => frames++;

  @override
  void layerMetadataChanged() {}

  @override
  void report(MapEvent event) => events.add(event);

  /// Draws a frame of [renderer].
  void draw(MapLayerRenderer renderer, [double seconds = 0.016]) =>
      renderer.frame(
        MapFrame(
          viewport: MapViewport(controller.camera, const Size(800, 600)),
          deltaSeconds: seconds,
          pixelRatio: 1,
        ),
      );
}

/// Keeps the errors of materials, which cannot load without a GPU, out of
/// the test's errors.
void withoutMaterials() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if ('${details.context}'.contains('material')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

const _tileJson = '{"tiles": ["https://tiles.test/{z}/{x}/{y}"]}';

VectorTileLayer _vector(String name, {String? sprite}) => VectorTileLayer(
  style: MapStyle(
    source: VectorTileSource.tileJson('https://tiles.test/$name?key=SECRET'),
    background: const Color(0xFFFFFFFF),
    sprite: sprite,
    layers: const [],
  ),
);

RasterTileLayer _raster(String name) => RasterTileLayer(
  source: RasterTileSource.tileJson('https://tiles.test/$name?key=SECRET'),
);

ContourLayer _contours(String name) => ContourLayer(
  source: ElevationSource.tileJson('https://tiles.test/$name?key=SECRET'),
);

void main() {
  final kinds =
      <
        String,
        (
          MapLayer Function(String name),
          MapLayerRenderer Function(MapLayer layer),
        )
      >{
        'vector': (_vector, (l) => VectorTileRenderer(l as VectorTileLayer)),
        'raster': (_raster, (l) => RasterTileRenderer(l as RasterTileLayer)),
        'contours': (_contours, (l) => ContourRenderer(l as ContourLayer)),
      };

  for (final MapEntry(key: kind, value: (layerOf, rendererOf))
      in kinds.entries) {
    group('the tile source of a $kind layer', () {
      test('that changes while the old one loads is loaded too', () async {
        withoutMaterials();
        final gate = Completer<void>();
        final asked = <String>[];
        final host = LoadingHost(
          MockClient((request) async {
            asked.add(request.url.path);
            if (request.url.path == '/old') await gate.future;
            return http.Response(_tileJson, 200);
          }),
        );
        final renderer = rendererOf(layerOf('old'))..attach(host);
        addTearDown(renderer.dispose);
        await pumpEventQueue();
        host.draw(renderer);
        renderer.updateLayer(layerOf('new'));
        await pumpEventQueue();
        host.frames = 0;
        gate.complete();
        await pumpEventQueue();
        // Nothing but the renderer itself asks for frames here.
        for (var i = 0; i < host.frames && i < 5; i++) {
          host.draw(renderer);
        }
        await pumpEventQueue();
        expect(asked, containsAllInOrder(['/old', '/new']));
      });

      testWidgets('that failed wakes a still map to be tried again', (
        tester,
      ) async {
        withoutMaterials();
        var attempts = 0;
        final host = LoadingHost(
          MockClient((request) async {
            if (request.url.path != '/source') return http.Response('', 404);
            attempts++;
            throw http.ClientException('offline', request.url);
          }),
        );
        final renderer = rendererOf(layerOf('source'))..attach(host);
        addTearDown(renderer.dispose);
        await tester.pump();
        expect(attempts, 1);
        host.draw(renderer);
        host.frames = 0;
        host.draw(renderer);
        expect(host.frames, 0, reason: 'nothing to draw while it waits');

        // The map sleeps until the retry is due.
        await tester.pump(const Duration(milliseconds: 1100));
        expect(host.frames, 1);
        host.draw(renderer);
        await tester.pump();
        expect(attempts, 2);
        // The failure is reported once, without the key.
        expect(host.events, hasLength(1));
        expect('${host.events.single}', isNot(contains('SECRET')));
        renderer.dispose();
      });

      test('is printed without its key', () async {
        withoutMaterials();
        final printed = <String>[];
        final previous = debugPrint;
        debugPrint = (message, {wrapWidth}) => printed.add('$message');
        addTearDown(() => debugPrint = previous);
        final host = LoadingHost(
          MockClient(
            (request) async =>
                throw http.ClientException('offline', request.url),
          ),
        );
        final renderer = rendererOf(layerOf('source'))..attach(host);
        await pumpEventQueue();
        renderer.dispose();
        expect(printed.join('\n'), contains('could not read'));
        expect(printed.join('\n'), isNot(contains('SECRET')));
      });
    });
  }

  test('a source that fails after the sprite sheet is reported', () async {
    withoutMaterials();
    final source = Completer<void>(), sprite = Completer<void>();
    final host = LoadingHost(
      MockClient((request) async {
        final isSprite = request.url.path.contains('sprite');
        await (isSprite ? sprite : source).future;
        throw http.ClientException('offline', request.url);
      }),
    );
    final renderer = VectorTileRenderer(
      _vector('source', sprite: 'https://tiles.test/sprite'),
    )..attach(host);
    addTearDown(renderer.dispose);
    host.draw(renderer);
    await pumpEventQueue();
    sprite.complete();
    await pumpEventQueue();
    expect(host.events, hasLength(1));
    host.frames = 0;
    source.complete();
    await pumpEventQueue();
    expect(host.events, hasLength(2));
    expect(host.frames, greaterThan(0));
  });
}
