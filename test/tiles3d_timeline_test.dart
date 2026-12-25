import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/render/background.dart';
import 'package:flutter_gpu_map/src/splats/splat_sorter.dart';
import 'package:flutter_gpu_map/src/tiles3d/cutout.dart' show sameCutouts;
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/mesh_work.dart';
import 'package:flutter_gpu_map/src/tiles3d/tiles3d_renderer.dart';
import 'package:flutter_gpu_map/src/tiles3d/timeline_plan.dart';
import 'package:flutter_gpu_map/src/tiles3d/timeline_renderer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'renderer_loading_test.dart' show LoadingHost;
import 'splats_test.dart' show splatField;

const _munich = LatLng(48.137, 11.575);

final _x = WebMercator.xFromLng(_munich.longitude);
final _y = WebMercator.yFromLat(_munich.latitude);

/// Scene units per meter there.
final _unit = 1 / math.cos(_munich.latitude * math.pi / 180);

/// A tileset at [_munich]: a coarse tile, and a fine one in its place unless
/// it is [flat]. With [adds] the coarse tile is the only child of a root that
/// has no models and keeps its children beside it.
String _tileset({bool flat = false, bool adds = false}) {
  const volume = {
    'box': [0, 0, 0, 20, 0, 0, 0, 20, 0, 0, 0, 20],
  };
  return jsonEncode({
    'asset': {'version': '1.1'},
    'geometricError': 1000,
    'root': {
      'transform': Mat4d.eastNorthUp(
        _munich.latitude * math.pi / 180,
        _munich.longitude * math.pi / 180,
        0,
      ),
      'refine': adds ? 'ADD' : 'REPLACE',
      'geometricError': flat && !adds ? 0 : 1000,
      'boundingVolume': volume,
      if (!adds) 'content': {'uri': 'coarse.glb'},
      if (adds)
        'children': [
          {
            'geometricError': 0,
            'boundingVolume': volume,
            'content': {'uri': 'coarse.glb'},
          },
        ],
      if (!flat && !adds)
        'children': [
          {
            'geometricError': 0,
            'boundingVolume': volume,
            'content': {'uri': 'fine.glb'},
          },
        ],
    },
  });
}

/// A server of captures: `/3/tileset.json`, `/3/coarse.glb`, `/3/fine.glb`.
class _Captures extends LoadingHost {
  _Captures._(this._server) : super(MockClient(_server.answer)) {
    controller
      ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60)
      ..jumpTo(const MapCamera(center: _munich, zoom: 19));
  }

  factory _Captures() => _Captures._(_Server());

  final _Server _server;

  /// What was asked for, in order.
  List<String> get asked => _server.asked;

  /// Files that are not there.
  Set<String> get missing => _server.missing;

  /// Files that come only when their gate is opened.
  Map<String, Completer<void>> get gates => _server.gates;

  /// Whether all tilesets have a single tile.
  set flat(bool value) => _server.flat = value;

  /// The captures whose models hang under a root without any.
  Set<int> get adding => _server.adding;

  /// How far the models of a capture reach, when not 4 meters.
  Map<int, double> get halves => _server.halves;

  bool isOverModels = false;

  /// How often the credits changed.
  int metadata = 0;

  @override
  bool hasCuttableBelow(_) => isOverModels;

  @override
  void layerMetadataChanged() => metadata++;

  Tiles3DLayer capture(int place) =>
      Tiles3DLayer(url: 'https://site.test/$place/tileset.json');

  List<Tiles3DLayer> captures(int count) => [
    for (var i = 0; i < count; i++) capture(i),
  ];

  Tiles3DTimelineRenderer show(Tiles3DTimelineLayer layer) {
    final renderer = Tiles3DTimelineRenderer(
      layer,
      background: Background.inline(),
      createCapture: (capture) => Tiles3DRenderer(
        capture,
        background: Background.inline(),
        sorter: SplatSorter.inline(),
      ),
    )..attach(this);
    addTearDown(renderer.dispose);
    return renderer;
  }

  /// Draws frames while there is something to draw, [limit] at most.
  Future<void> settle(
    Tiles3DTimelineRenderer renderer, {
    int limit = 400,
  }) async {
    for (var i = 0; i < limit; i++) {
      frames = 0;
      draw(renderer);
      await pumpEventQueue();
      if (frames == 0) return;
    }
  }

  /// How many files of capture [place] were asked for.
  int askedOf(int place) =>
      asked.where((path) => path.startsWith('/$place/')).length;
}

class _Server {
  final asked = <String>[];
  final missing = <String>{};
  final gates = <String, Completer<void>>{};
  final adding = <int>{};
  final halves = <int, double>{};
  bool flat = false;

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    final place = int.parse(path.split('/')[1]);
    asked.add(path);
    await gates[path]?.future;
    if (missing.contains(path)) return http.Response('', 404);
    if (path.endsWith('.json')) {
      return http.Response(
        _tileset(flat: flat, adds: adding.contains(place)),
        200,
      );
    }
    // Each capture lies a meter higher than the one before, and further east.
    return http.Response.bytes(
      splatField(
        height: 2.0 + place,
        half: halves[place] ?? 4,
        east: place.toDouble(),
      ),
      200,
    );
  }
}

/// A level square [half] scene units to all sides of a place that is [east] of
/// the middle, with its [floor].
MapCutout _square({
  double east = 0,
  double half = 100,
  double? floor,
  double x = 0.5,
  double y = 0.4,
}) {
  final cx = x + east / WebMercator.worldSize;
  final r = half / WebMercator.worldSize;
  return MapCutout(
    Float64List.fromList([
      cx - r, y - r, cx + r, y - r, cx + r, y + r, cx - r, y + r, //
    ]),
    floor: floor == null
        ? null
        : MapCutoutFloor(
            mercatorX: cx,
            mercatorY: y,
            east: -half,
            north: -half,
            cell: half / 50,
            columns: 100,
            rows: 100,
            heights: Float32List(100 * 100)..fillRange(0, 100 * 100, floor),
            lowest: floor,
          ),
  );
}

void main() {
  group('the plan of a timeline', () {
    test('takes the nearest first, those ahead before those behind', () {
      expect(captureOrder(5, 2), [2, 3, 1, 4, 0]);
      expect(captureOrder(5, 2, direction: -3), [2, 1, 3, 0, 4]);
      expect(captureOrder(4, 0), [0, 1, 2, 3]);
      expect(captureOrder(4, 3), [3, 2, 1, 0]);
      expect(captureOrder(1, 0), [0]);
    });

    test('keeps to the memory there is', () {
      CaptureSize all(int bytes) => (bytes: bytes, isAll: true);
      CaptureSize some(int bytes) => (bytes: bytes, isAll: false);
      final three = [all(10), all(10), all(10)];
      expect(capturesThatFit(three, 30), 3);
      expect(capturesThatFit(three, 29), 2);
      expect(capturesThatFit(three, 5), 0);
      // The one that is asked for is loaded whatever it takes.
      expect(capturesThatFit([all(100), all(1)], 10, always: 1), 1);
      expect(capturesThatFit([all(100), all(100)], 10, always: 2), 2);
      // One that is not known is taken to be like the others, but no smaller
      // than what is there of it.
      expect(capturesThatFit([all(10), some(0), all(20), some(3)], 60), 4);
      expect(capturesThatFit([all(10), some(0), all(20), some(3)], 59), 3);
      expect(capturesThatFit([all(10), some(30)], 39), 1);
      // One after the other while none is known.
      expect(capturesThatFit([some(0), some(0), some(0)], 10), 1);
      expect(capturesThatFit([some(0), some(0)], 10, always: 1), 2);
      expect(capturesThatFit(const [], 0), 0);
    });
  });

  group('the joined ground of captures', () {
    bool isIn(List<MapCutout> cutouts, double east) => cutouts.any(
      (cutout) => cutout.contains(0.5 + east / WebMercator.worldSize, 0.4),
    );

    test('is all of them, down to the lowest', () {
      final joined = joinCutouts([
        _square(floor: 10),
        _square(east: 100, floor: 5),
      ]).single;
      for (final east in [-95.0, 0.0, 95.0, 195.0]) {
        expect(isIn([joined], east), isTrue, reason: '$east');
      }
      expect(isIn([joined], -105), isFalse);
      expect(isIn([joined], 205), isFalse);
      double floorAt(double east) =>
          joined.floor!.at(0.5 + east / WebMercator.worldSize, 0.4);
      expect(floorAt(-50), 10);
      expect(floorAt(50), 5);
      expect(floorAt(150), 5);
      expect(joined.floor!.lowest, 5);
    });

    test('leaves separate places apart, and holes in all of them open', () {
      final ring = Float64List.fromList([
        for (final (x, y) in [(-1, -1), (1, -1), (1, 1), (-1, 1)]) ...[
          0.5 + x * 50 / WebMercator.worldSize,
          0.4 + y * 50 / WebMercator.worldSize,
        ],
      ]);
      final square = _square(floor: 1);
      final joined = joinCutouts([
        MapCutout(square.outline, holes: [ring], floor: square.floor),
        _square(east: 400, floor: 1),
        MapCutout(square.outline, holes: [ring], floor: square.floor),
      ]);
      expect(joined, hasLength(2));
      expect(isIn(joined, 0), isFalse);
      expect(isIn(joined, 75), isTrue);
      expect(isIn(joined, 400), isTrue);
      expect(isIn(joined, 200), isFalse);
      // A hole that another one covers is none.
      expect(
        isIn(
          joinCutouts([
            MapCutout(square.outline, holes: [ring], floor: square.floor),
            square,
          ]),
          0,
        ),
        isTrue,
      );
    });

    test('keeps those that cut apart from those that press', () {
      final joined = joinCutouts([
        _square(floor: 3),
        _square(east: 300),
        _square(east: 350),
      ]);
      expect(joined, hasLength(2));
      expect(joined.first.floor, isNotNull);
      expect(joined.last.floor, isNull);
      expect(isIn([joined.last], 440), isTrue);
      expect(joinCutouts(const []), isEmpty);
      final single = _square();
      expect(joinCutouts([single]), [same(single)]);
    });

    test('is the same when it is made again', () {
      expect(
        sameCutouts([_square(floor: double.nan)], [_square(floor: double.nan)]),
        isTrue,
      );
      final square = [_square(floor: 1)];
      expect(sameCutouts(square, [_square(floor: 1)]), isTrue);
      for (final other in [
        <MapCutout>[],
        [_square(floor: 2)],
        [_square()],
        [_square(floor: 1, east: 1)],
        [_square(floor: 1), _square(floor: 1)],
        [
          MapCutout(
            square.single.outline,
            holes: [square.single.outline],
            floor: square.single.floor,
          ),
        ],
      ]) {
        expect(sameCutouts(square, other), isFalse);
        expect(sameCutouts(other, square), isFalse);
      }
    });

    test('is in one piece across the antimeridian', () {
      final joined = joinCutouts([
        _square(x: 1, floor: 2),
        _square(x: 0, east: 50, floor: 1),
      ]).single;
      expect(
        (joined.maxX - joined.minX) * WebMercator.worldSize,
        closeTo(250, 5),
      );
      expect(joined.contains(0, 0.4), isTrue);
      expect(joined.floor!.at(0, 0.4), 1);
      expect(joined.floor!.at(1 - 80 / WebMercator.worldSize, 0.4), 2);
    });
  });

  group('a timeline', () {
    test('shows a capture, and loads the others behind it', () async {
      final host = _Captures();
      final shown = <int>[];
      final renderer = host.show(
        Tiles3DTimelineLayer(
          captures: host.captures(4),
          index: 1,
          onShown: shown.add,
        ),
      );
      await host.settle(renderer);
      expect(shown, [1]);
      expect(renderer.debugShown, 1);
      expect(renderer.debugVisibleTiles, 1);
      expect(renderer.isLoading, isFalse);
      expect(renderer.debugKept, [0, 1, 2, 3]);
      // All of the first one, then something of every other one, the next in
      // the timeline first, and then the rest.
      expect(host.asked.take(3), everyElement(startsWith('/1/')));
      List<String> only(String file) => [
        for (final path in host.asked)
          if (path.endsWith(file)) path.split('/')[1],
      ];
      expect(only('fine.glb'), ['1', '2', '0', '3']);
      expect(only('coarse.glb'), containsAll(['0', '2', '3']));
      expect(host.asked.toSet(), hasLength(host.asked.length));
      expect(
        renderer.node.children.where((node) => node.visible),
        hasLength(1),
      );
    });

    test('changes to a loaded capture in one frame', () async {
      final host = _Captures();
      final shown = <int>[];
      final captures = host.captures(3);
      Tiles3DTimelineLayer at(int? index) => Tiles3DTimelineLayer(
        captures: captures,
        index: index,
        onShown: shown.add,
      );
      final renderer = host.show(at(0));
      await host.settle(renderer);
      final asked = host.asked.length;
      for (final place in [1, 2, 0]) {
        renderer.updateLayer(at(place));
        host.draw(renderer);
        expect(renderer.debugShown, place);
        expect(renderer.debugVisibleTiles, 1);
        final visible = renderer.node.children.where((node) => node.visible);
        expect(visible, hasLength(1));
      }
      expect(shown, [0, 1, 2, 0]);

      renderer.updateLayer(at(null));
      host.draw(renderer);
      expect(renderer.debugShown, isNull);
      expect(renderer.node.children.any((node) => node.visible), isFalse);
      expect(renderer.cutouts, isEmpty);
      expect(renderer.attribution, isNull);
      expect(renderer.isLoading, isFalse);
      await host.settle(renderer);
      expect(host.asked, hasLength(asked));
    });

    test('keeps the last capture until the next one is there', () async {
      final host = _Captures();
      final coarse = host.gates['/1/coarse.glb'] = Completer();
      final fine = host.gates['/1/fine.glb'] = Completer();
      final shown = <int>[];
      final captures = host.captures(2);
      Tiles3DTimelineLayer at(int index) => Tiles3DTimelineLayer(
        captures: captures,
        index: index,
        preload: 0,
        onShown: shown.add,
      );
      final renderer = host.show(at(0));
      await host.settle(renderer);
      expect(host.askedOf(1), 0);

      renderer.updateLayer(at(1));
      await host.settle(renderer, limit: 50);
      expect(renderer.debugShown, 0);
      expect(renderer.debugVisibleTiles, 1);
      expect(renderer.isLoading, isTrue);
      // Nothing to draw meanwhile.
      expect(host.frames, 0);

      // What is there for all of the view is shown after a moment, coarse as
      // it is.
      coarse.complete();
      await pumpEventQueue();
      host.draw(renderer);
      await pumpEventQueue();
      host.draw(renderer);
      expect(host.frames, greaterThan(0));
      await host.settle(renderer, limit: 50);
      expect(renderer.debugShown, 1);
      expect(shown, [0, 1]);
      expect(renderer.isLoading, isTrue);

      fine.complete();
      await host.settle(renderer);
      expect(renderer.isLoading, isFalse);
      expect(shown, [0, 1]);
    });

    test('waits a little for a capture that is nearly there', () async {
      final host = _Captures();
      final captures = host.captures(2);
      Tiles3DTimelineLayer at(int index) =>
          Tiles3DTimelineLayer(captures: captures, index: index, preload: 0);
      final renderer = host.show(at(0));
      await host.settle(renderer);
      final fine = host.gates['/1/fine.glb'] = Completer();
      renderer.updateLayer(at(1));
      for (var i = 0; i < 10; i++) {
        host.draw(renderer);
        await pumpEventQueue();
      }
      // The coarse tile is there, but it was only 0.16 seconds.
      expect(host.askedOf(1), 3);
      expect(renderer.debugShown, 0);
      fine.complete();
      await pumpEventQueue();
      host.draw(renderer);
      expect(renderer.debugShown, 1);
    });

    test('loads no more than was asked for', () async {
      final host = _Captures();
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: host.captures(9), index: 4, preload: 2),
      );
      await host.settle(renderer);
      expect(renderer.debugKept, [3, 4, 5]);
      expect(host.askedOf(6), 0);
    });

    test('keeps as many captures as fit into the memory', () async {
      final host = _Captures()..flat = true;
      final captures = host.captures(6);
      final one = host.show(
        Tiles3DTimelineLayer(captures: captures.sublist(0, 1), index: 0),
      );
      await host.settle(one);
      final size = one.debugGpuBytes;
      expect(size, greaterThan(1000));
      host.asked.clear();

      Tiles3DTimelineLayer at(int index) => Tiles3DTimelineLayer(
        captures: captures,
        index: index,
        maxBytes: size * 3 + size ~/ 2,
      );
      final renderer = host.show(at(0));
      await host.settle(renderer);
      expect(renderer.debugKept, [0, 1, 2]);
      // Further on, those behind go.
      for (var i = 1; i < 6; i++) {
        renderer.updateLayer(at(i));
        await host.settle(renderer);
        expect(renderer.debugShown, i);
        expect(renderer.debugKept, hasLength(3));
        expect(renderer.debugKept, contains(i));
      }
      expect(renderer.debugKept, [3, 4, 5]);
      // Each was loaded once: nothing is dropped and loaded in turns.
      expect(host.asked, hasLength(12));
      for (var i = 0; i < 20; i++) {
        host.draw(renderer);
        await pumpEventQueue();
      }
      expect(host.asked, hasLength(12));

      // Without any room only the one on screen is kept.
      renderer.updateLayer(
        Tiles3DTimelineLayer(captures: captures, index: 5, maxBytes: 0),
      );
      await host.settle(renderer);
      expect(renderer.debugKept, [5]);
    });

    test('goes on when captures are added and taken away', () async {
      final host = _Captures()..flat = true;
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: host.captures(3), index: 2),
      );
      await host.settle(renderer);
      final asked = host.asked.length;
      // The first is gone, a new one is at the end, and all are new objects.
      renderer.updateLayer(
        Tiles3DTimelineLayer(
          captures: [host.capture(1), host.capture(2), host.capture(5)],
          index: 1,
        ),
      );
      host.draw(renderer);
      expect(renderer.debugShown, 1);
      expect(renderer.debugVisibleTiles, 1);
      await host.settle(renderer);
      expect(host.asked.skip(asked), ['/5/tileset.json', '/5/coarse.glb']);
      expect(renderer.debugKept, [0, 1, 2]);
      expect(renderer.node.children, hasLength(3));

      // An index that is none shows nothing.
      renderer.updateLayer(Tiles3DTimelineLayer(captures: const [], index: 1));
      await host.settle(renderer);
      expect(renderer.debugShown, isNull);
      expect(renderer.node.children, isEmpty);
    });

    test('stays where it is when a capture cannot be loaded', () async {
      final host = _Captures()
        ..flat = true
        ..missing.add('/1/tileset.json');
      final captures = host.captures(3);
      Tiles3DTimelineLayer at(int index) =>
          Tiles3DTimelineLayer(captures: captures, index: index);
      final renderer = host.show(at(0));
      await host.settle(renderer);
      final errors = host.events.whereType<MapLoadError>();
      expect(errors.single.layer, same(captures[1]));
      renderer.updateLayer(at(1));
      for (var i = 0; i < 20; i++) {
        host.draw(renderer);
        await pumpEventQueue();
      }
      expect(renderer.debugShown, 0);
      expect(renderer.isLoading, isFalse);
      renderer.updateLayer(at(2));
      host.draw(renderer);
      expect(renderer.debugShown, 2);
      // It is there on a later try.
      host.missing.clear();
      renderer.updateLayer(at(1));
      for (var i = 0; i < 10; i++) {
        host.draw(renderer, 2);
        await pumpEventQueue();
      }
      expect(renderer.debugShown, 1);
    });

    test('has the layers below make room once for all captures', () async {
      final host = _Captures()
        ..flat = true
        ..isOverModels = true;
      final captures = host.captures(3);
      Tiles3DTimelineLayer at(int index, {bool shared = true}) =>
          Tiles3DTimelineLayer(
            captures: captures,
            index: index,
            sharedGround: shared,
          );
      final renderer = host.show(at(2));
      await host.settle(renderer);
      final ground = renderer.cutouts;
      expect(ground, hasLength(1));
      // As low as the lowest, and as wide as all of them.
      expect(ground.single.floor!.at(_x, _y) / _unit, closeTo(1.8, 0.15));
      final width =
          (ground.single.maxX - ground.single.minX) * WebMercator.worldSize;
      expect(width / _unit, closeTo(10, 0.8));
      for (final place in [0, 1, 2]) {
        renderer.updateLayer(at(place));
        await host.settle(renderer);
        expect(renderer.cutouts, same(ground));
      }

      renderer.updateLayer(at(2, shared: false));
      host.draw(renderer);
      expect(
        renderer.cutouts.single.floor!.at(_x, _y) / _unit,
        closeTo(3.8, 0.15),
      );
      renderer.updateLayer(at(0, shared: false));
      host.draw(renderer);
      expect(
        renderer.cutouts.single.floor!.at(_x, _y) / _unit,
        closeTo(1.8, 0.15),
      );
    });

    /// How much one flat capture takes on the GPU.
    Future<int> sizeOfOne(_Captures host) async {
      final one = host.show(
        Tiles3DTimelineLayer(captures: [host.capture(9)], index: 0),
      );
      await host.settle(one);
      final size = one.debugGpuBytes;
      expect(size, greaterThan(1000));
      host.asked.clear();
      return size;
    }

    /// Draws until [renderer] rests, which it has to, and checks that nothing
    /// was downloaded more than [times] times.
    Future<void> expectRest(
      _Captures host,
      Tiles3DTimelineRenderer renderer, {
      int times = 1,
    }) async {
      await host.settle(renderer);
      final asked = host.asked.length;
      for (var i = 0; i < 40; i++) {
        host.frames = 0;
        host.draw(renderer);
        await pumpEventQueue();
      }
      expect(host.frames, 0);
      expect(host.asked, hasLength(asked));
      for (final path in host.asked.toSet()) {
        expect(
          host.asked.where((each) => each == path).length,
          lessThanOrEqualTo(times),
          reason: path,
        );
      }
    }

    test('loads ahead within the memory while none is shown', () async {
      final host = _Captures()..flat = true;
      final size = await sizeOfOne(host);
      Tiles3DTimelineLayer none({int? maxBytes, int? preload}) =>
          Tiles3DTimelineLayer(
            captures: host.captures(4),
            index: null,
            maxBytes: maxBytes,
            preload: preload,
          );
      final small = host.show(none(maxBytes: size ~/ 2));
      await expectRest(host, small);
      expect(small.debugKept, isEmpty);

      host.asked.clear();
      final two = host.show(none(maxBytes: size * 5 ~/ 2));
      await expectRest(host, two);
      expect(two.debugKept, [0, 1]);
      expect(two.debugShown, isNull);

      host.asked.clear();
      await expectRest(host, host.show(none(preload: 0)));
      expect(host.asked, isEmpty);
      await expectRest(host, host.show(none(preload: 2)));
      expect(host.askedOf(1), 2);
      expect(host.askedOf(2), 0);
    });

    test('drops nothing only to load it again', () async {
      final host = _Captures()..flat = true;
      final size = await sizeOfOne(host);
      // One is much larger than the others, which shows when it is there.
      host.halves[1] = 7;
      final large = host.show(
        Tiles3DTimelineLayer(
          captures: host.captures(5),
          index: 0,
          maxBytes: 5 * size,
        ),
      );
      await expectRest(host, large, times: 2);
      expect(large.debugKept, containsAll([0, 1]));
      expect(large.debugGpuBytes, lessThanOrEqualTo(5 * size));

      // The one on screen, far away in the timeline, takes its part while
      // another one cannot be loaded.
      host
        ..halves.clear()
        ..asked.clear()
        ..missing.add('/6/tileset.json');
      final captures = host.captures(9);
      Tiles3DTimelineLayer at(int index) => Tiles3DTimelineLayer(
        captures: captures,
        index: index,
        maxBytes: size * 5 ~/ 2,
      );
      final renderer = host.show(at(0));
      await host.settle(renderer);
      host.asked.clear();
      renderer.updateLayer(at(6));
      await expectRest(host, renderer, times: 2);
      expect(renderer.debugShown, 0);
      expect(renderer.debugGpuBytes, lessThanOrEqualTo(size * 5 ~/ 2));
    });

    test('moves the camera to the first capture only', () async {
      final host = _Captures()..flat = true;
      final loaded = <int>[];
      final gate = host.gates['/1/tileset.json'] = Completer();
      final captures = [
        for (var i = 0; i < 3; i++)
          Tiles3DLayer(
            url: 'https://site.test/$i/tileset.json',
            moveCameraOnLoad: true,
            onLoaded: (_) => loaded.add(i),
          ),
      ];
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: captures, index: 0),
      );
      await host.settle(renderer);
      final fitted = host.controller.camera;
      expect(fitted.pitch, 55);
      expect(loaded, [0, 2]);

      const user = MapCamera(center: _munich, zoom: 18, pitch: 20);
      host.controller.jumpTo(user);
      gate.complete();
      await host.settle(renderer);
      expect(loaded, [0, 2, 1]);
      expect(host.controller.camera, user);
      for (final index in [1, 2]) {
        renderer.updateLayer(
          Tiles3DTimelineLayer(captures: captures, index: index, maxBytes: 0),
        );
        await host.settle(renderer);
      }
      renderer.updateLayer(
        Tiles3DTimelineLayer(captures: captures, index: 0, maxBytes: 0),
      );
      await host.settle(renderer);
      expect(renderer.debugShown, 0);
      // Loaded anew, which is nothing new to the app.
      expect(host.askedOf(0), greaterThan(2));
      expect(loaded, [0, 2, 1]);
      expect(host.controller.camera, user);

      // Captures of another place.
      renderer.updateLayer(
        Tiles3DTimelineLayer(
          captures: [
            Tiles3DLayer(
              url: 'https://site.test/7/tileset.json',
              moveCameraOnLoad: true,
            ),
          ],
          index: 0,
        ),
      );
      await host.settle(renderer);
      expect(host.controller.camera, fitted);
    });

    test('never shows a capture of which nothing is there', () async {
      final host = _Captures()
        ..flat = true
        ..adding.add(1);
      final gate = host.gates['/1/coarse.glb'] = Completer();
      final captures = host.captures(2);
      Tiles3DTimelineLayer at(int index) =>
          Tiles3DTimelineLayer(captures: captures, index: index, preload: 0);
      final renderer = host.show(at(0));
      await host.settle(renderer);
      renderer.updateLayer(at(1));
      for (var i = 0; i < 40; i++) {
        host.draw(renderer);
        await pumpEventQueue();
        expect(renderer.debugShown, 0);
      }
      gate.complete();
      await host.settle(renderer);
      expect(renderer.debugShown, 1);
      expect(renderer.debugVisibleTiles, 1);
    });

    test('shows a capture of which a part cannot be loaded', () async {
      final host = _Captures()..missing.add('/1/coarse.glb');
      final captures = host.captures(2);
      Tiles3DTimelineLayer at(int index) =>
          Tiles3DTimelineLayer(captures: captures, index: index);
      final renderer = host.show(at(0));
      await host.settle(renderer);
      renderer.updateLayer(at(1));
      await host.settle(renderer);
      expect(renderer.debugShown, 1);
      expect(renderer.debugVisibleTiles, 1);
    });

    test('tells of a capture again after none was shown', () async {
      final host = _Captures()..flat = true;
      final shown = <int>[];
      final captures = host.captures(2);
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: captures, index: 0, onShown: shown.add),
      );
      await host.settle(renderer);
      for (final index in [null, 0]) {
        renderer.updateLayer(
          Tiles3DTimelineLayer(
            captures: captures,
            index: index,
            onShown: shown.add,
          ),
        );
        host.draw(renderer);
      }
      expect(shown, [0, 0]);
    });

    test('waits until the layers below have made room', () async {
      final host = _Captures()
        ..flat = true
        ..isOverModels = true;
      final captures = host.captures(2);
      Tiles3DTimelineLayer at(int index) => Tiles3DTimelineLayer(
        captures: captures,
        index: index,
        sharedGround: false,
      );
      final renderer = host.show(at(0));
      await host.settle(renderer);
      expect(renderer.isLoading, isFalse);
      host.frames = 0;
      renderer.updateLayer(at(1));
      final before = renderer.cutouts;
      host
        ..frames = 0
        ..draw(renderer);
      // They have seen what was there before this frame.
      expect(renderer.cutouts, isNot(same(before)));
      expect(renderer.isLoading, isTrue);
      expect(host.frames, greaterThan(0));
      host.draw(renderer);
      expect(renderer.isLoading, isFalse);
    });

    test('gives back the ground of captures that are gone', () async {
      final host = _Captures()
        ..flat = true
        ..isOverModels = true;
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: host.captures(3), index: 2),
      );
      await host.settle(renderer);
      double floor() => renderer.cutouts.single.floor!.at(_x, _y) / _unit;
      expect(floor(), closeTo(1.8, 0.15));
      renderer.updateLayer(
        Tiles3DTimelineLayer(captures: host.captures(3).sublist(1), index: 1),
      );
      await host.settle(renderer);
      expect(floor(), closeTo(2.8, 0.15));
      renderer.updateLayer(
        Tiles3DTimelineLayer(
          captures: [
            for (final capture in host.captures(3).sublist(1))
              Tiles3DLayer(url: capture.url, replaceBelow: false),
          ],
          index: 1,
        ),
      );
      await host.settle(renderer);
      expect(renderer.cutouts, isEmpty);
    });

    test('keeps the ground when a capture is loaded again', () async {
      final host = _Captures()..flat = true;
      final size = await sizeOfOne(host);
      host.isOverModels = true;
      final captures = host.captures(4);
      Tiles3DTimelineLayer at(int index) => Tiles3DTimelineLayer(
        captures: captures,
        index: index,
        maxBytes: size * 5 ~/ 2,
      );
      final renderer = host.show(at(0));
      await host.settle(renderer);
      for (var i = 1; i < 4; i++) {
        renderer.updateLayer(at(i));
        await host.settle(renderer);
      }
      final ground = renderer.cutouts;
      expect(ground, hasLength(1));
      host.asked.clear();
      for (final i in [2, 1, 0, 1, 2, 3]) {
        renderer.updateLayer(at(i));
        await host.settle(renderer);
        expect(renderer.cutouts, same(ground));
      }
      expect(host.asked, isNotEmpty);
    });

    test('tells the capture that was left that the mouse is gone', () async {
      final host = _Captures()..flat = true;
      final hovered = <(int, bool)>[];
      final captures = [
        for (var i = 0; i < 3; i++)
          Tiles3DLayer(
            url: 'https://site.test/$i/tileset.json',
            onHover: (hit) => hovered.add((i, hit != null)),
          ),
      ];
      Tiles3DTimelineLayer at(int index) =>
          Tiles3DTimelineLayer(captures: captures, index: index);
      final renderer = host.show(at(0));
      await host.settle(renderer);
      MapHit hit() =>
          renderer.hitTest(host.controller.viewport!, const Offset(400, 300))!;
      renderer
        ..reportHover(hit())
        ..reportHover(hit());
      expect(hovered, [(0, true), (0, true)]);
      hovered.clear();
      renderer.updateLayer(at(1));
      host.draw(renderer);
      expect(hovered, [(0, false)]);
      renderer
        ..reportHover(hit())
        ..reportHover(null)
        ..reportHover(null);
      expect(hovered, [(0, false), (1, true), (1, false)]);

      // It is gone altogether.
      renderer.reportHover(hit());
      hovered.clear();
      renderer.updateLayer(Tiles3DTimelineLayer(captures: const [], index: 0));
      host.draw(renderer);
      expect(hovered, [(1, false)]);
    });

    test('takes in what is loaded ahead without showing it', () async {
      final host = _Captures()..flat = true;
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: host.captures(3), index: 0),
      );
      var seen = 0;
      for (var i = 0; i < 60; i++) {
        host.draw(renderer);
        await pumpEventQueue();
        for (final node in renderer.node.children) {
          if (node.name != 'warm up') continue;
          for (final child in node.children) {
            seen++;
            // Whatever the size of the numbers in a file, it is a speck.
            expect(child.globalTransform.getMaxScaleOnAxis(), lessThan(1e-5));
          }
        }
      }
      expect(seen, 2);
    });

    test('is tapped where the capture on screen is', () async {
      final host = _Captures()..flat = true;
      final tapped = <Object?>[], hovered = <Object?>[];
      final captures = [
        for (var i = 0; i < 2; i++)
          Tiles3DLayer(
            url: 'https://site.test/$i/tileset.json',
            onTap: (hit) => tapped.add((i, hit.content.path)),
            onHover: (hit) => hovered.add(hit?.content.path),
          ),
      ];
      final layer = Tiles3DTimelineLayer(captures: captures, index: 1);
      expect(layer.handlesTaps, isTrue);
      expect(layer.handlesHover, isTrue);
      expect(
        host.show(layer).hitTest(host.controller.viewport!, Offset.zero),
        isNull,
      );
      final renderer = host.show(layer);
      await host.settle(renderer);
      final hit = renderer.hitTest(
        host.controller.viewport!,
        const Offset(400, 300),
      )!;
      expect(hit.layer, same(captures[1]));
      hit.layer.handleTap(hit, host.controller);
      expect(tapped, [(1, '/1/coarse.glb')]);
      layer.handleHover(hit, host.controller);
      expect(hovered, ['/1/coarse.glb']);
      layer.handleHover(null, host.controller);
      expect(hovered.last, isNull);
      final plain = Tiles3DTimelineLayer(captures: host.captures(1), index: 0);
      expect(plain.handlesTaps, isFalse);
      expect(plain.handlesHover, isFalse);
    });

    test('tells the credits of the capture on screen', () async {
      final host = _Captures()..flat = true;
      final captures = [
        for (final name in ['June', 'July'])
          Tiles3DLayer(
            url: 'https://site.test/${name.length}/tileset.json',
            attribution: name,
          ),
      ];
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: captures, index: 0),
      );
      await host.settle(renderer);
      expect(renderer.attribution, 'June');
      final before = host.metadata;
      renderer.updateLayer(Tiles3DTimelineLayer(captures: captures, index: 1));
      host.draw(renderer);
      expect(renderer.attribution, 'July');
      expect(host.metadata, before + 1);
    });

    test('draws nothing while the map rests', () async {
      final host = _Captures();
      final renderer = host.show(
        Tiles3DTimelineLayer(captures: host.captures(5), index: 0),
      );
      await host.settle(renderer);
      host.frames = 0;
      host.draw(renderer);
      expect(host.frames, 0);
      // After the view changed the others look at it too, a few at a time.
      host.controller.jumpTo(const MapCamera(center: _munich, zoom: 19.1));
      host.draw(renderer);
      expect(host.frames, 1);
      await host.settle(renderer);
      host.frames = 0;
      host.draw(renderer);
      expect(host.frames, 0);
    });
  });

  test('a region takes all captures of a timeline along', () async {
    final server = _Server()..flat = true;
    final cache = MapCache(
      store: MemoryCacheStore(),
      httpClient: MockClient(server.answer),
    );
    final download = cache.download(
      'site',
      const MapRegion(
        bounds: LatLngBounds(
          southwest: LatLng(48.13, 11.57),
          northeast: LatLng(48.14, 11.58),
        ),
        minZoom: 15,
        maxZoom: 16,
      ),
      layers: [
        Tiles3DTimelineLayer(captures: _Captures().captures(2), index: 0),
      ],
    );
    await download.done;
    expect(server.asked.toSet(), {
      for (var i = 0; i < 2; i++) ...{'/$i/tileset.json', '/$i/coarse.glb'},
    });
  });
}
