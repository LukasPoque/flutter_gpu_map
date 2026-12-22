import 'dart:async';
import 'dart:ui' show Color, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/terrain/elevation_tile.dart';
import 'package:flutter_gpu_map/src/terrain/terrain_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _tile = TileId(12, 2175, 1435);

final _view = MapViewport(
  MapCamera(
    center: LatLng(
      WebMercator.latFromY(1435.5 / 4096),
      2175.5 / 4096 * 360 - 180,
    ),
    zoom: 12,
  ),
  const Size(400, 300),
);

/// The ground at 100 m everywhere.
Future<ElevationTile> _plateau(
  Uint8List bytes,
  ElevationEncoding encoding,
  double minElevation,
) async =>
    ElevationTile(256, Float32List(256 * 256)..fillRange(0, 256 * 256, 100));

const _source = ElevationSource.xyz('https://dem.test/{z}/{x}/{y}.png');

void main() {
  late int changes;
  TerrainProvider providerOf(MockClient client, [ElevationSource? source]) {
    changes = 0;
    final provider = TerrainProvider(
      MapTerrain(source: source ?? _source),
      onChanged: () => changes++,
      decoder: _plateau,
      httpClient: client,
    );
    addTearDown(provider.dispose);
    return provider;
  }

  void draw(TerrainProvider terrain) =>
      terrain.frame(_view, const Color(0xFFFFFFFF));

  testWidgets('a failed elevation tile is tried again on a still map', (
    tester,
  ) async {
    var offline = true;
    final terrain = providerOf(
      MockClient(
        (_) async => offline
            ? http.Response('', 500)
            : http.Response.bytes([1, 2, 3], 200),
      ),
    );
    draw(terrain);
    await tester.pump();
    draw(terrain);
    await tester.pump();
    draw(terrain);
    expect(terrain.gridFor(_tile).isFinal, isFalse);
    offline = false;
    changes = 0;
    await tester.pump(const Duration(milliseconds: 1100));
    expect(changes, greaterThan(0), reason: 'the map is woken');
    draw(terrain);
    await tester.pump();
    draw(terrain);
    expect(terrain.gridFor(_tile).isFinal, isTrue);
    expect(terrain.gridFor(_tile).maxHeight, greaterThan(100));
    terrain.dispose();
  });

  test('another exaggeration keeps the downloads under way', () async {
    final gate = Completer<void>();
    var requests = 0;
    final terrain = providerOf(
      MockClient((_) async {
        requests++;
        await gate.future;
        return http.Response.bytes([1, 2, 3], 200);
      }),
    );
    draw(terrain);
    await pumpEventQueue();
    draw(terrain);
    await pumpEventQueue();
    final asked = requests;
    expect(asked, greaterThan(0));
    terrain.config = const MapTerrain(source: _source, exaggeration: 2);
    draw(terrain);
    gate.complete();
    await pumpEventQueue();
    draw(terrain);
    expect(requests, asked);
    final grid = terrain.gridFor(_tile);
    expect(grid.isFinal, isTrue);
    expect(grid.minHeight, greaterThan(200));
  });

  test('a source that changes while the old one loads is loaded', () async {
    final gate = Completer<void>();
    final asked = <String>[];
    final terrain = providerOf(
      MockClient((request) async {
        asked.add(request.url.path);
        if (request.url.path == '/old') await gate.future;
        return request.url.path.endsWith('.png')
            ? http.Response.bytes([1, 2, 3], 200)
            : http.Response(
                '{"tiles":["https://dem.test/{z}/{x}/{y}.png"]}',
                200,
              );
      }),
      const ElevationSource.tileJson('https://dem.test/old'),
    );
    draw(terrain);
    await pumpEventQueue();
    terrain.config = const MapTerrain(
      source: ElevationSource.tileJson('https://dem.test/new'),
    );
    draw(terrain);
    await pumpEventQueue();
    changes = 0;
    gate.complete();
    await pumpEventQueue();
    // Nothing but the terrain itself asks for frames here.
    for (var i = 0; i < 3 && changes > 0; i++) {
      draw(terrain);
      await pumpEventQueue();
    }
    expect(asked, contains('/new'));
  });

  test('messages hold no key', () async {
    final printed = <String>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add('$message');
    addTearDown(() => debugPrint = previous);
    final terrain = providerOf(
      MockClient(
        (request) async => throw http.ClientException('offline', request.url),
      ),
      const ElevationSource.tileJson('https://dem.test/dem?key=SECRET'),
    );
    draw(terrain);
    await pumpEventQueue();
    expect(printed, hasLength(1));
    expect(printed.single, isNot(contains('SECRET')));
  });
}
