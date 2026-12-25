import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/cache/cache_control.dart';
import 'package:flutter_gpu_map/src/camera/map_viewport.dart'
    show ChangingGround;
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/render/background.dart';
import 'package:flutter_gpu_map/src/tiles3d/tiles3d_renderer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'renderer_loading_test.dart' show LoadingHost;
import 'tiles3d_formats_test.dart' show floats, tileFile;
import 'tiles3d_implicit_test.dart' show subtreeFile;

const _munich = LatLng(48.137, 11.575);

/// A tileset at [_munich] (or, when it is [nested], where its parent is) whose root tile has the content [uri] and the
/// children [children].
String _tileset({
  String? uri,
  List<Object?> children = const [],
  bool nested = false,
}) => jsonEncode({
  'asset': {'version': '1.1'},
  'root': {
    'geometricError': children.isEmpty ? 0 : 1000,
    'refine': 'REPLACE',
    if (!nested)
      'transform': Mat4d.eastNorthUp(
        _munich.latitude * math.pi / 180,
        _munich.longitude * math.pi / 180,
        0,
      ),
    ..._tile(uri, children),
  },
});

Map<String, Object?> _tile(
  String? uri, [
  List<Object?> children = const [],
]) => {
  'geometricError': 0,
  'boundingVolume': {
    'box': [0, 0, 0, 100, 0, 0, 0, 100, 0, 0, 0, 100],
  },
  if (uri != null) 'content': {'uri': uri},
  if (children.isNotEmpty) ...{'geometricError': 1000, 'children': children},
};

/// A client that keeps answers, as that of a map's cache does.
class _StoringClient extends MockClient implements ReloadingClient {
  _StoringClient(super.fn);
}

/// A host with a layer below that gives way.
class _CuttableHost extends LoadingHost {
  _CuttableHost(super.httpClient);

  @override
  bool hasCuttableBelow(_) => true;
}

LoadingHost _hostOf(Future<http.Response> Function(http.Request) answer) =>
    _hostWith(MockClient(answer));

LoadingHost _hostWith(http.Client client) => _ready(LoadingHost(client));

LoadingHost _ready(LoadingHost host) {
  host.controller
    ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60)
    ..jumpTo(const MapCamera(center: _munich, zoom: 17));
  return host;
}

Tiles3DRenderer _show(
  Tiles3DLayer layer,
  LoadingHost host, {
  DateTime Function() now = DateTime.now,
}) {
  final renderer = Tiles3DRenderer(
    layer,
    now: now,
    // Frames are drawn faster here than an isolate answers.
    background: Background.inline(),
  )..attach(host);
  addTearDown(renderer.dispose);
  return renderer;
}

/// Draws frames for as long as the renderer asks for them.
Future<void> _settle(Tiles3DRenderer renderer, LoadingHost host) async {
  for (var i = 0; i < 40; i++) {
    host.frames = 0;
    host.draw(renderer);
    await pumpEventQueue();
    if (host.frames == 0) return;
  }
}

void main() {
  test('a tileset that changes while the old one loads is loaded', () async {
    final gate = Completer<void>();
    final asked = <String>[];
    final host = _hostOf((request) async {
      asked.add(request.url.path);
      if (request.url.path == '/old.json') await gate.future;
      return http.Response(_tileset(), 200);
    });
    final renderer = _show(
      const Tiles3DLayer(url: 'https://city.test/old.json'),
      host,
    );
    await pumpEventQueue();
    renderer.updateLayer(const Tiles3DLayer(url: 'https://city.test/new.json'));
    await pumpEventQueue();
    host.frames = 0;
    gate.complete();
    await pumpEventQueue();
    for (var i = 0; i < 5 && host.frames > 0; i++) {
      host.draw(renderer);
      await pumpEventQueue();
    }
    expect(asked, contains('/new.json'));
    expect(host.events.whereType<MapLayerReady>(), hasLength(1));
  });

  test('an address that is none is reported', () async {
    final host = _hostOf((_) async => http.Response('', 404));
    _show(const Tiles3DLayer(url: 'https://[broken?key=SECRET'), host);
    await pumpEventQueue();
    expect(host.events.whereType<MapLoadError>(), hasLength(1));
    expect('${host.events.single}', isNot(contains('SECRET')));
  });

  test('keys and headers go to the server of the tileset only', () async {
    final asked = <Uri, Map<String, String>>{};
    final host = _hostOf((request) async {
      asked[request.url] = request.headers;
      return switch (request.url.path) {
        '/city/tileset.json' => http.Response(
          _tileset(
            children: [
              _tile('near.json'),
              _tile('https://cdn.test/far.json?sig=own'),
            ],
          ),
          200,
        ),
        '/far.json' => http.Response(
          _tileset(uri: 'below.json', nested: true),
          200,
        ),
        _ => http.Response(_tileset(nested: true), 200),
      };
    });
    final renderer = _show(
      const Tiles3DLayer(
        url: 'https://city.test/city/tileset.json?key=K',
        headers: {'Authorization': 'Bearer T'},
      ),
      host,
    );
    await pumpEventQueue();
    await _settle(renderer, host);
    final near = asked.entries.singleWhere(
      (e) => e.key.path.endsWith('near.json'),
    );
    expect(near.key.queryParameters, {'key': 'K'});
    expect(near.value['Authorization'], 'Bearer T');
    for (final path in ['/far.json', '/below.json']) {
      final far = asked.entries.singleWhere((e) => e.key.path == path);
      expect(far.key.host, 'cdn.test');
      // What the address was given with stays with its own server.
      expect(far.key.queryParameters, {'sig': 'own'});
      expect(far.value, isNot(contains('Authorization')));
    }
  });

  test('files that a tile names get the key of their server', () async {
    final asked = <Uri>[];
    final host = _hostOf((request) async {
      asked.add(request.url);
      return switch (request.url.path) {
        '/tileset.json' => http.Response(
          jsonEncode({
            ...jsonDecode(
                  _tileset(
                    children: [
                      _tile('trees.i3dm'),
                      {
                        ..._tile(null),
                        'content': {'uri': 'c/{level}/{x}/{y}.glb'},
                        'implicitTiling': {
                          'subdivisionScheme': 'QUADTREE',
                          'subtreeLevels': 1,
                          'availableLevels': 1,
                          'subtrees': {'uri': 's/{level}/{x}/{y}.subtree'},
                        },
                      },
                    ],
                  ),
                )
                as Map<String, Object?>,
          }),
          200,
        ),
        '/trees.i3dm' => http.Response.bytes(
          tileFile(
            'i3dm',
            32,
            {
              'INSTANCES_LENGTH': 1,
              'POSITION': {'byteOffset': 0},
            },
            floats([0, 0, 0]),
            payload: utf8.encode('tree.glb'),
            gltfFormat: 0,
          ),
          200,
        ),
        '/s/0/0/0.subtree' => http.Response.bytes(
          subtreeFile({
            'buffers': [
              {'uri': 'bits.bin', 'byteLength': 1},
            ],
            'bufferViews': [
              {'buffer': 0, 'byteOffset': 0, 'byteLength': 1},
            ],
            'tileAvailability': {'constant': 1},
            'contentAvailability': [
              {'bitstream': 0},
            ],
            'childSubtreeAvailability': {'constant': 0},
          }),
          200,
        ),
        _ => http.Response('', 404),
      };
    });
    final renderer = _show(
      const Tiles3DLayer(url: 'https://city.test/tileset.json?key=K'),
      host,
    );
    await pumpEventQueue();
    await _settle(renderer, host);
    for (final name in ['tree.glb', 'bits.bin']) {
      final uri = asked.singleWhere((uri) => uri.path.endsWith(name));
      expect(uri.queryParameters, {'key': 'K'}, reason: name);
    }
  });

  test('the ground of another layer is told as another ground', () {
    // Labels read their heights again when the number changes, and another
    // layer may become the ground of the map.
    final host = _hostOf((_) async => http.Response('', 404));
    final numbers = {
      for (var i = 0; i < 3; i++)
        (_show(
                  Tiles3DLayer(
                    url: 'https://tiles.test/$i/tileset.json',
                    isGround: true,
                  ),
                  host,
                ).surface!
                as ChangingGround)
            .groundChange,
    };
    expect(numbers, hasLength(3));
  });

  group('a session that has run out', () {
    var time = DateTime.utc(2026);
    late List<Map<String, String>> roots;
    var loaded = 0;

    Future<(Tiles3DRenderer, LoadingHost)> show(
      http.Client Function(MockClientHandler) client,
    ) async {
      time = DateTime.utc(2026);
      roots = [];
      loaded = 0;
      final host = _hostWith(
        client((request) async {
          if (request.url.path != '/tileset.json') {
            return http.Response('', 403);
          }
          roots.add(request.headers);
          return http.Response(_tileset(uri: 'part.json'), 200);
        }),
      );
      final renderer = _show(
        Tiles3DLayer(
          url: 'https://city.test/tileset.json',
          onLoaded: (_) => loaded++,
        ),
        host,
        now: () => time,
      );
      await pumpEventQueue();
      await _settle(renderer, host);
      return (renderer, host);
    }

    test('is renewed after a rest without frames', () async {
      final (renderer, host) = await show(MockClient.new);
      expect(roots, hasLength(1), reason: 'refused for another reason');
      time = time.add(const Duration(hours: 5));
      host.draw(renderer, 2);
      await pumpEventQueue();
      expect(roots, hasLength(2));
      expect(roots.last, isNot(contains(reloadHeader)));
      expect(loaded, 1, reason: 'nothing new to the app');
    });

    test('that comes from the cache is renewed at once, past it', () async {
      final (renderer, host) = await show(_StoringClient.new);
      expect(roots, hasLength(2));
      expect(roots.first, isNot(contains(reloadHeader)));
      expect(roots.last, contains(reloadHeader));
      // The new one is refused too: not asked for again and again.
      for (var i = 0; i < 10; i++) {
        host.draw(renderer, 40);
        await pumpEventQueue();
      }
      expect(roots, hasLength(2));
    });
  });

  test('a tile that keeps failing does not hold back the outline', () async {
    var broken = true;
    final host = _ready(
      _CuttableHost(
        MockClient((request) async {
          if (request.url.path == '/tileset.json') {
            return http.Response(
              _tileset(children: [_tile('a.json'), _tile('gone.json')]),
              200,
            );
          }
          if (request.url.path == '/gone.json') return http.Response('', 404);
          return broken
              ? http.Response('', 500)
              : http.Response(_tileset(nested: true), 200);
        }),
      ),
    );
    final renderer = _show(
      const Tiles3DLayer(
        url: 'https://city.test/tileset.json',
        footprint: [
          LatLng(48.13, 11.57),
          LatLng(48.13, 11.58),
          LatLng(48.14, 11.58),
        ],
      ),
      host,
    );
    await pumpEventQueue();
    await _settle(renderer, host);
    expect(renderer.debugCutouts, isEmpty);
    for (var i = 0; i < 4; i++) {
      host.draw(renderer, 5);
      await pumpEventQueue();
    }
    expect(renderer.debugCutouts, hasLength(1));
    // Made again once the tile is there.
    final before = renderer.debugCutouts;
    broken = false;
    host.draw(renderer, 40);
    await pumpEventQueue();
    host.draw(renderer);
    await pumpEventQueue();
    expect(renderer.debugCutouts, isNot(same(before)));
    expect(renderer.debugCutouts, hasLength(1));
  });

  test('nested tilesets long out of view are forgotten', () async {
    final asked = <String, int>{};
    final host = _hostOf((request) async {
      final path = request.url.path;
      asked[path] = (asked[path] ?? 0) + 1;
      return http.Response(
        path == '/tileset.json'
            ? _tileset(
                children: [for (var i = 0; i < 300; i++) _tile('$i.json')],
              )
            : _tileset(nested: true),
        200,
      );
    });
    final renderer = _show(
      const Tiles3DLayer(url: 'https://city.test/tileset.json'),
      host,
    );
    await pumpEventQueue();
    for (var i = 0; i < 60; i++) {
      host.draw(renderer);
      await pumpEventQueue(times: 5);
    }
    expect(asked, hasLength(301));
    for (var i = 0; i < 100; i++) {
      host.draw(renderer);
    }
    host.controller.jumpTo(const MapCamera(center: LatLng(0, 0), zoom: 17));
    for (var i = 0; i < 340; i++) {
      host.draw(renderer);
    }
    host.controller.jumpTo(const MapCamera(center: _munich, zoom: 17));
    for (var i = 0; i < 20; i++) {
      host.draw(renderer);
      await pumpEventQueue(times: 5);
    }
    // As many as there are too many of.
    expect(asked.values.where((count) => count > 1), hasLength(44));
  });

  testWidgets('a failed tile is tried again on a still map', (tester) async {
    var attempts = 0;
    final host = _hostOf((request) async {
      if (request.url.path == '/tileset.json') {
        return http.Response(_tileset(uri: 'part.json'), 200);
      }
      attempts++;
      return http.Response('', 500);
    });
    final renderer = _show(
      const Tiles3DLayer(url: 'https://city.test/tileset.json'),
      host,
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      host.draw(renderer);
      await tester.pump();
    }
    expect(attempts, 1);
    host.frames = 0;
    host.draw(renderer);
    expect(host.frames, 0, reason: 'nothing to draw while it waits');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(host.frames, greaterThan(0), reason: 'the map is woken');
    host.draw(renderer);
    await tester.pump();
    expect(attempts, 2);
    renderer.dispose();
  });

  test('a tile that cannot be read is not downloaded again', () async {
    var attempts = 0;
    final host = _hostOf((request) async {
      if (request.url.path == '/tileset.json') {
        return http.Response(_tileset(uri: 'part.json'), 200);
      }
      attempts++;
      return http.Response('no tileset', 200);
    });
    final renderer = _show(
      const Tiles3DLayer(url: 'https://city.test/tileset.json'),
      host,
    );
    await pumpEventQueue();
    await _settle(renderer, host);
    for (var i = 0; i < 100; i++) {
      host.draw(renderer, 1);
      await pumpEventQueue(times: 2);
    }
    expect(attempts, 1);
    expect(host.events.whereType<MapLoadError>(), hasLength(1));
    expect(renderer.isLoading, isFalse);
  });
}
