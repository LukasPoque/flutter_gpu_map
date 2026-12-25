import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_selection.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:flutter_test/flutter_test.dart';

const munich = LatLng(48.137, 11.575);

/// A tile as tileset JSON: a box of half size [half] meters around the
/// origin of the tileset.
Map<String, Object?> tile(
  double error, {
  double half = 100,
  String? uri,
  String? refine,
  List<Map<String, Object?>> children = const [],
}) => {
  'geometricError': error,
  'refine': ?refine,
  'boundingVolume': {
    'box': [0, 0, 0, half, 0, 0, 0, half, 0, 0, 0, half],
  },
  if (uri != null) 'content': {'uri': uri},
  if (children.isNotEmpty) 'children': children,
};

/// The root of a tileset standing at [place], [height] meters up.
Tile3D tilesetAt(
  LatLng place,
  Map<String, Object?> root, {
  double height = 0,
}) => parseTileset({
  'asset': {'version': '1.1'},
  'root': {
    ...root,
    'transform': Mat4d.eastNorthUp(
      place.latitude * math.pi / 180,
      place.longitude * math.pi / 180,
      height,
    ),
  },
}, Uri.parse('https://example.com/tileset.json'))!;

/// Marks [tile] as loaded, with a model.
void load(Tile3D tile) => tile
  ..state = Tile3DState.ready
  ..node = Node();

MapViewport view(LatLng center, double zoom, {double pitch = 0}) => MapViewport(
  MapCamera(center: center, zoom: zoom, pitch: pitch),
  const Size(800, 600),
);

TileSelection choose(Tile3D root, MapViewport viewport, {double clock = 0}) =>
    TileSelection()
      ..begin(viewport, maximumScreenSpaceError: 16, frame: 1, clock: clock)
      ..select(root)
      ..sortRequests();

void main() {
  group('missing tiles', () {
    // What a tile that the server does not have is turned into.
    void lose(Tile3D tile) => tile
      ..state = Tile3DState.ready
      ..isMissing = true;

    Tile3D parentOfTwo() => tilesetAt(
      munich,
      tile(
        10,
        uri: 'root.glb',
        children: [
          tile(0, uri: 'a.glb'),
          tile(0, uri: 'b.glb'),
        ],
      ),
    );

    test('do not keep the tiles beside them from being shown', () {
      final root = parentOfTwo();
      load(root);
      load(root.children[0]);
      lose(root.children[1]);
      final chosen = choose(root, view(munich, 19));
      expect(chosen.visible, [root.children[0]]);
      expect(chosen.requests, isEmpty);
    });

    test('leave the tile above them when there is nothing else', () {
      final root = parentOfTwo();
      root.children.forEach(lose);
      // Wanted even though the view asks for finer tiles.
      expect(choose(root, view(munich, 19)).requests.single.tile, root);
      load(root);
      expect(choose(root, view(munich, 19)).visible, [root]);
    });

    test('that are the whole tileset show nothing', () {
      final root = parentOfTwo();
      lose(root);
      root.children.forEach(lose);
      final chosen = choose(root, view(munich, 19));
      expect(chosen.visible, isEmpty);
      expect(chosen.requests, isEmpty);
    });
  });

  group('choosing tiles', () {
    test('from far away the root is enough', () {
      final root = tilesetAt(
        munich,
        tile(
          10,
          uri: 'root.glb',
          children: [tile(0, uri: 'a.glb')],
        ),
      );
      var chosen = choose(root, view(munich, 12));
      expect(chosen.visible, isEmpty);
      expect(chosen.requests.single.tile, root);

      load(root);
      chosen = choose(root, view(munich, 12));
      expect(chosen.visible, [root]);
      expect(chosen.requests, isEmpty);
    });

    test('up close the children replace it once all of them are there', () {
      final root = tilesetAt(
        munich,
        tile(
          10,
          uri: 'root.glb',
          children: [
            tile(0, uri: 'a.glb'),
            tile(0, uri: 'b.glb'),
          ],
        ),
      );
      final a = root.children[0], b = root.children[1];
      var chosen = choose(root, view(munich, 19));
      // Nothing is loaded: the root is wanted to have something to show.
      expect(chosen.requests.map((r) => r.tile), containsAll([root, a, b]));
      expect(chosen.requests.first.tile, root, reason: 'coarse before fine');

      load(root);
      load(a);
      chosen = choose(root, view(munich, 19));
      expect(chosen.visible, [root], reason: 'b is still missing');
      expect(chosen.requests.single.tile, b);

      load(b);
      chosen = choose(root, view(munich, 19));
      expect(chosen.visible, [a, b]);
      expect(chosen.requests, isEmpty);
    });

    test('children that add to their parent are drawn with it', () {
      final root = tilesetAt(
        munich,
        tile(
          10,
          uri: 'root.glb',
          refine: 'ADD',
          children: [tile(0, uri: 'a.glb')],
        ),
      );
      load(root);
      load(root.children.single);
      final chosen = choose(root, view(munich, 19));
      expect(chosen.visible, [root, root.children.single]);
    });

    test('children that add to nothing are waited for', () {
      Map<String, Object?> adding(String? uri) => tile(
        10,
        uri: uri,
        refine: 'ADD',
        children: [
          tile(0, uri: 'a.glb'),
          tile(0, uri: 'b.glb'),
        ],
      );
      bool covers(Tile3D root) =>
          (TileSelection()..begin(
                view(munich, 19),
                maximumScreenSpaceError: 16,
                frame: 1,
                clock: 0,
              ))
              .select(root);

      final empty = tilesetAt(munich, adding(null));
      expect(covers(empty), isFalse);
      load(empty.children[0]);
      expect(covers(empty), isFalse);
      load(empty.children[1]);
      expect(covers(empty), isTrue);
      // A parent with models is something already.
      final root = tilesetAt(munich, adding('root.glb'));
      expect(covers(root), isFalse);
      load(root);
      expect(covers(root), isTrue);

      // A tile above that is replaced stays until they are there.
      final coarse = tilesetAt(
        munich,
        tile(100, uri: 'coarse.glb', children: [adding(null)]),
      );
      load(coarse);
      final added = coarse.children.single.children;
      expect(choose(coarse, view(munich, 19)).visible, [coarse]);
      added.forEach(load);
      expect(choose(coarse, view(munich, 19)).visible, added);
    });

    test('a tileset elsewhere is left alone', () {
      final root = tilesetAt(
        munich,
        tile(
          10,
          uri: 'root.glb',
          children: [tile(0, uri: 'a.glb')],
        ),
      );
      final chosen = choose(root, view(const LatLng(52.5, 13.4), 17));
      expect(chosen.visible, isEmpty);
      expect(chosen.requests, isEmpty);
    });

    test('a tile that failed waits for its turn', () {
      final root = tilesetAt(munich, tile(10, uri: 'root.glb'));
      root
        ..state = Tile3DState.failed
        ..retryAt = 8;
      expect(choose(root, view(munich, 12), clock: 5).requests, isEmpty);
      expect(choose(root, view(munich, 12), clock: 9).requests, hasLength(1));
    });

    test('a nested tileset is fetched before any model', () {
      final root = tilesetAt(
        munich,
        tile(
          10,
          uri: 'root.glb',
          children: [
            tile(5, uri: 'a.glb'),
            tile(5, uri: 'nested/tileset.json'),
          ],
        ),
      );
      final chosen = choose(root, view(munich, 19));
      expect(chosen.requests.first.tile, root.children[1]);
      expect(chosen.requests.first.first, isTrue);
    });

    test('not every level on the way down is downloaded', () {
      // Five levels, each twice as fine, all of the same size.
      final root = tilesetAt(
        munich,
        tile(
          1600,
          uri: '0.glb',
          children: [
            tile(
              800,
              uri: '1.glb',
              children: [
                tile(
                  400,
                  uri: '2.glb',
                  children: [
                    tile(
                      200,
                      uri: '3.glb',
                      children: [tile(0, uri: '4.glb')],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final levels = [root];
      while (levels.last.children.isNotEmpty) {
        levels.add(levels.last.children.single);
      }
      final viewport = view(munich, 19);

      // Nothing on screen yet: every level is wanted, the coarsest first.
      var chosen = choose(root, viewport);
      expect(chosen.requests.map((r) => r.tile), levels);

      // With the root on screen, only what is clearly finer is worth it
      // (level 3, eight times finer) besides the level the view asks for.
      load(root);
      chosen = choose(root, viewport);
      expect(chosen.visible, [root]);
      expect(chosen.requests.map((r) => r.tile), [levels[3], levels[4]]);

      // Once that is there, it stands in.
      load(levels[3]);
      chosen = choose(root, viewport);
      expect(chosen.visible, [levels[3]]);
      expect(chosen.requests.map((r) => r.tile), [levels[4]]);

      load(levels[4]);
      chosen = choose(root, viewport);
      expect(chosen.visible, [levels[4]]);
      expect(chosen.requests, isEmpty);
    });

    test('requests are served tree first, then coarse, then near', () {
      final root = tilesetAt(munich, tile(10, uri: 'root.glb'));
      final child = tilesetAt(
        munich,
        tile(10, children: [tile(0, uri: 'a.glb')]),
      ).children.single;
      final selection = TileSelection()
        ..requests.addAll([
          TileRequest(child, 5),
          TileRequest(root, 900),
          TileRequest(root, 100),
          TileRequest(child, 50, first: true),
        ])
        ..sortRequests();
      expect(
        [for (final r in selection.requests) (r.tile.depth, r.distance)],
        [(1, 50.0), (0, 100.0), (0, 900.0), (1, 5.0)],
      );
    });
  });

  group('tiles the size of the Earth', () {
    // The eight parts of the world, as boxes around the middle of each.
    Tile3D world() {
      const r = 6378137.0;
      final children = <Map<String, Object?>>[];
      for (final x in [-1, 1]) {
        for (final y in [-1, 1]) {
          for (final z in [-1, 1]) {
            children.add({
              'geometricError': 100000,
              'boundingVolume': {
                'box': [
                  x * r / 2, y * r / 2, z * r / 2, //
                  r / 2, 0, 0, 0, r / 2, 0, 0, 0, r / 2,
                ],
              },
              'content': {'uri': 'part$x$y$z.glb'},
            });
          }
        }
      }
      return parseTileset({
        'asset': {'version': '1.0'},
        'root': {
          'geometricError': 1e100,
          'boundingVolume': {
            'sphere': [0, 0, 0, r * 1.8],
          },
          'children': children,
        },
      }, Uri.parse('https://example.com/root.json'))!;
    }

    test('only the part under the camera is chosen', () {
      final root = world();
      for (final part in root.children) {
        expect(part.isProjected, isTrue);
      }
      final chosen = choose(root, view(munich, 15, pitch: 60));
      // Munich: north, east of Greenwich, on the side of the prime meridian.
      expect(chosen.requests, hasLength(1));
      expect(
        chosen.requests.single.tile.contentUris.single.path,
        '/part111.glb',
      );
    });

    test('from space the whole side in view is chosen', () {
      final root = world();
      final chosen = choose(root, view(const LatLng(0, 0), 1));
      expect(chosen.requests.length, greaterThanOrEqualTo(4));
    });

    test('the other side of the world is not', () {
      final root = world();
      final chosen = choose(root, view(const LatLng(-41.3, 174.8), 15));
      final paths = [
        for (final r in chosen.requests) r.tile.contentUris.single.path,
      ];
      expect(paths, ['/part-11-1.glb']);
    });
  });

  group('the ground under the middle of the view', () {
    // A mountain: coarse tiles of a wide area, and a fine one on the summit
    // 3000 m up.
    Tile3D mountain() => tilesetAt(
      munich,
      tile(
        2000,
        half: 50000,
        uri: 'range.glb',
        children: [
          tile(
            200,
            half: 2000,
            uri: 'massif.glb',
            children: [tile(1, half: 300, uri: 'summit.glb')],
          ),
          // Another one beside it, 10 km east.
          {
            'geometricError': 1,
            'boundingVolume': {
              'box': [10000, 0, 0, 300, 0, 0, 0, 300, 0, 0, 0, 300],
            },
            'content': {'uri': 'neighbor.glb'},
          },
        ],
      ),
      height: 3000,
    );

    test('a camera inside the mountain sees no tile of it', () {
      final root = mountain();
      load(root);
      // The camera does not know yet how high the ground is: it looks at
      // sea level from 400 m above that, deep inside the mountain.
      final chosen = choose(root, view(munich, 17, pitch: 55));
      final paths = [
        for (final r in chosen.requests) r.tile.contentUris.single.path,
      ];
      expect(paths, isNot(contains('/summit.glb')));
    });

    test('the tiles under it are found all the same', () {
      final root = mountain();
      load(root);
      final massif = root.children[0], summit = massif.children.single;
      final viewport = view(munich, 17, pitch: 55);

      var chosen = choose(root, viewport)..probe(root);
      // The coarse tiles are too rough to tell the height; the summit is
      // asked for, before any model the view asks for.
      expect(chosen.ground, isEmpty);
      final probe = chosen.requests.where((r) => r.first).toList();
      expect(probe.single.tile, summit);

      load(summit);
      chosen = choose(root, viewport)..probe(root);
      expect(chosen.ground, [summit]);
      expect(chosen.requests.where((r) => r.first), isEmpty);
    });

    test('tiles beside that place are not', () {
      final root = mountain();
      for (final t in [root, ...root.children, root.children[0].children[0]]) {
        load(t);
      }
      final chosen = choose(root, view(munich, 17))..probe(root);
      expect(chosen.ground.map((t) => t.contentUris.single.path), [
        '/summit.glb',
      ]);
    });

    test('where the tree ends early, its finest tile has to do', () {
      // Only coarse data here: 200 m of error is all there is.
      final root = tilesetAt(
        munich,
        tile(
          2000,
          half: 50000,
          uri: 'range.glb',
          children: [tile(200, half: 2000, uri: 'massif.glb')],
        ),
        height: 3000,
      );
      final massif = root.children.single;
      var chosen = choose(root, view(munich, 17))..probe(root);
      expect(chosen.requests.where((r) => r.first).single.tile, massif);
      load(massif);
      chosen = choose(root, view(munich, 17))..probe(root);
      expect(chosen.ground, [massif]);
    });

    test('it is found near the corner of a wide tile as well', () {
      // A flat box 200 km wide, as Google's are: under its corner the ground
      // lies 1.3 km below the level of its middle, and the middle of the box
      // is 400 m below that level.
      final root = tilesetAt(munich, {
        ...tile(2000, uri: 'state.glb'),
        'boundingVolume': {
          'box': [0, 0, 0, 100000, 0, 0, 0, 100000, 0, 0, 0, 1000],
        },
        'children': [
          {
            ...tile(1, uri: 'village.glb'),
            'boundingVolume': {
              'box': [90000, 90000, -870, 500, 0, 0, 0, 500, 0, 0, 0, 300],
            },
          },
        ],
      }, height: -400);
      load(root);
      final village = root.children.single;
      final (lat, lng) = (village.latitude, village.longitude);
      final place = LatLng(lat * 180 / math.pi, lng * 180 / math.pi);
      final chosen = choose(root, view(place, 17))..probe(root);
      expect(chosen.requests.where((r) => r.first).single.tile, village);
    });

    test('zoomed out, a coarse tile is fine enough', () {
      final root = mountain();
      load(root);
      final chosen = choose(root, view(munich, 9))..probe(root);
      expect(chosen.ground, [root]);
    });
  });

  test('coarse tiles do not tell the height of the ground', () {
    final near = TileSelection()
      ..begin(view(munich, 18), maximumScreenSpaceError: 16);
    final far = TileSelection()
      ..begin(view(munich, 8), maximumScreenSpaceError: 16);
    // Three levels coarser than the view asks for, no more.
    expect(near.groundTolerance, lessThan(60));
    expect(far.groundTolerance, greaterThan(10000));
    expect(far.groundTolerance / near.groundTolerance, closeTo(1024, 1));
  });
}
