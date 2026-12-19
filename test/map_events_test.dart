import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/layers/map_event.dart' show RenderTracker;
import 'package:flutter_gpu_map/src/terrain/elevation_tile.dart';
import 'package:flutter_gpu_map/src/terrain/terrain_provider.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_gpu_map/src/tiles3d/tiles3d_renderer.dart'
    show TileRequestException;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('the event stream of a controller', () {
    test('passes events to every listener, in order', () async {
      final controller = MapController();
      final a = <MapEvent>[], b = <MapEvent>[];
      controller.events.listen(a.add);
      controller.events.listen(b.add);
      const layer = VectorTileLayer();
      controller.emit(const MapLayerReady(layer));
      controller.emit(const MapRendered(MapCamera(center: LatLng(0, 0))));
      await Future<void>.delayed(Duration.zero);
      expect(a, hasLength(2));
      expect(a.first, isA<MapLayerReady>());
      expect((a.first as MapLayerReady).layer, same(layer));
      expect(a.last, isA<MapRendered>());
      expect(b, hasLength(2));
      controller.dispose();
    });

    test('ends when the controller is disposed', () async {
      final controller = MapController();
      var done = false;
      controller.events.listen(null, onDone: () => done = true);
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(done, isTrue);
      // Late events are dropped, not thrown.
      controller.emit(const MapRendered(MapCamera(center: LatLng(0, 0))));
    });
  });

  group('a load error', () {
    test('never shows a key, token or session of an address', () {
      final cases = <Object>[
        http.ClientException(
          'Connection failed',
          Uri.parse('https://tiles.test/1/2/3.pbf?key=SECRET&session=S1'),
        ),
        TileRequestException(
          403,
          Uri.parse('https://tile.googleapis.com/v1/3dtiles/root.json'),
        ),
        TileFetchException(
          Uri.parse('https://tiles.test/planet.json?access_token=SECRET'),
          'HTTP 500',
        ),
      ];
      for (final error in cases) {
        final event = MapLoadError.of(error);
        expect(event.message, isNot(contains('SECRET')), reason: '$error');
        expect(event.message, isNot(contains('S1')), reason: '$error');
        expect('${event.uri}', isNot(contains('SECRET')), reason: '$error');
        expect('$event', isNot(contains('SECRET')), reason: '$error');
        expect(event.uri?.host, isNotEmpty);
        expect(event.uri?.hasQuery, isFalse);
      }
    });

    test('tells the status of an answer and the layer it belongs to', () {
      const layer = RasterTileLayer();
      final event = MapLoadError.of(
        TileRequestException(404, Uri.parse('https://tiles.test/a.glb')),
        layer: layer,
      );
      expect(event.statusCode, 404);
      expect(event.layer, same(layer));
      expect(event.message, contains('404'));
      final plain = MapLoadError.of(const FormatException('not a PNG'));
      expect(plain.statusCode, isNull);
      expect(plain.uri, isNull);
      expect(plain.layer, isNull);
      expect(plain.message, contains('not a PNG'));
    });
  });

  group('the moment a view is rendered', () {
    test('comes once, when nothing loads and the camera rests', () {
      final tracker = RenderTracker();
      // The first frames load.
      expect(tracker.frame(busy: true), isFalse);
      expect(tracker.frame(busy: true), isFalse);
      // Done.
      expect(tracker.frame(busy: false), isTrue);
      // Nothing new: no second report.
      expect(tracker.frame(busy: false), isFalse);
      expect(tracker.frame(busy: false), isFalse);
    });

    test('comes again after the view changed, even without loading', () {
      final tracker = RenderTracker();
      expect(tracker.frame(busy: false), isTrue);
      tracker.changed();
      expect(tracker.frame(busy: false), isTrue);
      expect(tracker.frame(busy: false), isFalse);
    });

    test('waits for everything that a change started', () {
      final tracker = RenderTracker();
      expect(tracker.frame(busy: false), isTrue);
      tracker.changed();
      expect(tracker.frame(busy: true), isFalse);
      expect(tracker.frame(busy: true), isFalse);
      expect(tracker.frame(busy: false), isTrue);
    });
  });

  group('terrain', () {
    const tile = TileId(12, 2175, 1435);
    final view = MapViewport(
      MapCamera(
        center: LatLng(
          WebMercator.latFromY(1435.5 / 4096),
          2175.5 / 4096 * 360 - 180,
        ),
        zoom: 12,
      ),
      const Size(400, 300),
    );

    Future<ElevationTile> flat(
      Uint8List bytes,
      ElevationEncoding encoding,
      double minElevation,
    ) async => ElevationTile(256, Float32List(256 * 256));

    TerrainProvider provider(
      http.Client client, {
      void Function(Object error)? onError,
    }) {
      final provider = TerrainProvider(
        const MapTerrain(
          source: ElevationSource.xyz('https://dem.test/{z}/{x}/{y}.png'),
        ),
        onChanged: () {},
        onError: onError,
        decoder: flat,
        httpClient: client,
      );
      addTearDown(provider.dispose);
      return provider;
    }

    testWidgets('is loading until the ground in view is known', (tester) async {
      final terrain = provider(
        MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      );
      terrain.frame(view, const Color(0xFFFFFFFF));
      expect(terrain.isLoading, isTrue);
      await tester.runAsync(() async {
        // As the map does it: a frame, then the question.
        for (var i = 0; i < 200; i++) {
          terrain.frame(view, const Color(0xFFFFFFFF));
          if (!terrain.isLoading) break;
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      expect(terrain.gridFor(tile).isFinal, isTrue);
      expect(terrain.isLoading, isFalse);
    });

    testWidgets('reports a failed download once and stops loading', (
      tester,
    ) async {
      final errors = <Object>[];
      final terrain = provider(
        MockClient((_) async => http.Response('', 500)),
        onError: errors.add,
      );
      await tester.runAsync(() async {
        for (var i = 0; i < 40; i++) {
          terrain.frame(view, const Color(0xFFFFFFFF));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      expect(errors, isNotEmpty);
      // One report per elevation tile, not one per retry.
      expect(errors.length, lessThanOrEqualTo(4));
      // A failed tile is not waited for: the view counts as drawn.
      expect(terrain.isLoading, isFalse);
    });
  });
}
