import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/implicit_tiling.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_test/flutter_test.dart';

/// A binary `.subtree` file from its JSON and binary chunk.
Uint8List subtreeFile(
  Map<String, Object?> json, [
  List<int> binary = const [],
]) {
  var text = utf8.encode(jsonEncode(json));
  while (text.length % 8 != 0) {
    text = Uint8List.fromList([...text, 0x20]);
  }
  final header = ByteData(24)
    ..setUint32(0, 0x74627573, Endian.little) // "subt"
    ..setUint32(4, 1, Endian.little)
    ..setUint32(8, text.length, Endian.little)
    ..setUint32(16, binary.length, Endian.little);
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    ...text,
    ...binary,
  ]);
}

/// Bits, lowest first, packed into bytes.
List<int> bits(List<int> values) {
  final out = List<int>.filled((values.length + 7) ~/ 8, 0);
  for (var i = 0; i < values.length; i++) {
    if (values[i] != 0) out[i >> 3] |= 1 << (i & 7);
  }
  return out;
}

Tile3D implicitRoot({
  required String scheme,
  required Map<String, Object?> volume,
  int subtreeLevels = 2,
  int availableLevels = 3,
  Object? content = const {'uri': 'content/{level}/{x}/{y}.glb'},
}) => parseTileset({
  'asset': {'version': '1.1'},
  'root': {
    'boundingVolume': volume,
    'geometricError': 400,
    'refine': 'REPLACE',
    'content': ?content,
    'implicitTiling': {
      'subdivisionScheme': scheme,
      'subtreeLevels': subtreeLevels,
      'availableLevels': availableLevels,
      'subtrees': {'uri': 'subtrees/{level}/{x}/{y}.subtree'},
    },
  },
}, Uri.parse('https://example.com/city/tileset.json?key=abc'))!;

void main() {
  group('Morton order', () {
    test('interleaves the bits of the coordinates, x lowest', () {
      expect(mortonIndex(0, 0), 0);
      expect(mortonIndex(1, 0), 1);
      expect(mortonIndex(0, 1), 2);
      expect(mortonIndex(1, 1), 3);
      expect(mortonIndex(2, 0), 4);
      expect(mortonIndex(3, 3), 15);
      expect(mortonIndex(5, 2), 0x19); // x=101, y=010 -> 011001
      expect(mortonIndex(1, 0, 0, true), 1);
      expect(mortonIndex(0, 1, 0, true), 2);
      expect(mortonIndex(0, 0, 1, true), 4);
      expect(mortonIndex(1, 1, 1, true), 7);
      expect(mortonIndex(2, 0, 0, true), 8);
    });

    test('levels follow each other in an availability', () {
      expect(Subtree.levelOffset(0, 4), 0);
      expect(Subtree.levelOffset(1, 4), 1);
      expect(Subtree.levelOffset(2, 4), 5);
      expect(Subtree.levelOffset(3, 4), 21);
      expect(Subtree.levelOffset(2, 8), 9);
    });
  });

  group('subtree files', () {
    // Two levels of a quadtree: the root, then children 0 and 3. Content in
    // the two children only. Below the last level, 16 possible subtrees, of
    // which number 12 exists.
    final tileBits = bits([1, 1, 0, 0, 1]);
    final contentBits = bits([0, 1, 0, 0, 1]);
    final childBits = bits([for (var i = 0; i < 16; i++) i == 12 ? 1 : 0]);
    final binary = [
      ...tileBits,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...contentBits,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...childBits,
    ];
    final json = <String, Object?>{
      'buffers': [
        {'byteLength': binary.length},
      ],
      'bufferViews': [
        {'buffer': 0, 'byteOffset': 0, 'byteLength': 1},
        {'buffer': 0, 'byteOffset': 8, 'byteLength': 1},
        {'buffer': 0, 'byteOffset': 16, 'byteLength': 2},
      ],
      'tileAvailability': {'bitstream': 0, 'availableCount': 3},
      'contentAvailability': [
        {'bitstream': 1, 'availableCount': 2},
      ],
      'childSubtreeAvailability': {'bitstream': 2, 'availableCount': 1},
    };

    test('the binary format is read', () {
      final subtree = Subtree.parse(subtreeFile(json, binary), octree: false);
      expect(subtree.tileAvailable(0, 0), isTrue);
      expect(subtree.tileAvailable(1, 0), isTrue);
      expect(subtree.tileAvailable(1, 1), isFalse);
      expect(subtree.tileAvailable(1, 3), isTrue);
      expect(subtree.contentAvailable(0, 0, 0), isFalse);
      expect(subtree.contentAvailable(0, 1, 0), isTrue);
      expect(subtree.contentAvailable(0, 1, 3), isTrue);
      expect(
        subtree.contentAvailable(1, 1, 3),
        isFalse,
        reason: 'no such content',
      );
      expect(subtree.childSubtreeAvailable(12), isTrue);
      expect(subtree.childSubtreeAvailable(11), isFalse);
      expect(Subtree.externalBuffers(subtreeFile(json, binary)), isEmpty);
    });

    test('constants, the JSON form and the draft names are read', () {
      final subtree = Subtree.parse(
        utf8.encode(
          jsonEncode({
            'tileAvailability': {'constant': 1},
            'contentAvailability': {'constant': 0},
            'childSubtreeAvailability': {'constant': 0},
          }),
        ),
        octree: true,
      );
      expect(subtree.branching, 8);
      expect(subtree.tileAvailable(2, 63), isTrue);
      expect(subtree.contentAvailable(0, 1, 5), isFalse);
      expect(subtree.childSubtreeAvailable(0), isFalse);

      final draft = Subtree.parse(
        subtreeFile({
          ...json,
          'tileAvailability': {'bufferView': 0},
        }, binary),
        octree: false,
      );
      expect(draft.tileAvailable(1, 3), isTrue);
    });

    test('buffers kept in other files are asked for', () {
      final external = {
        ...json,
        'buffers': [
          {'uri': 'availability.bin', 'byteLength': binary.length},
        ],
      };
      final file = subtreeFile(external);
      expect(Subtree.externalBuffers(file), ['availability.bin']);
      final subtree = Subtree.parse(
        file,
        octree: false,
        external: {'availability.bin': Uint8List.fromList(binary)},
      );
      expect(subtree.tileAvailable(1, 3), isTrue);
      expect(() => Subtree.parse(file, octree: false), throwsFormatException);
    });

    test('broken files are refused', () {
      expect(
        () => Subtree.parse(Uint8List.fromList([1, 2, 3]), octree: false),
        throwsA(isA<FormatException>()),
      );
      final cut = subtreeFile(json, binary).sublist(0, 40);
      expect(() => Subtree.parse(cut, octree: false), throwsFormatException);
    });

    test('a quadtree is filled in from its subtree', () {
      final root = implicitRoot(
        scheme: 'QUADTREE',
        volume: {
          'region': [0.0, 0.0, 0.01, 0.01, 0.0, 100.0],
        },
      );
      expect(root.isSubtreeRoot, isTrue);
      expect(root.subtreeState, Tile3DState.unloaded);
      expect(root.hasContent, isFalse, reason: 'not known before the subtree');
      expect(
        '${root.subtreeUri}',
        'https://example.com/city/subtrees/0/0/0.subtree?key=abc',
      );

      root.applySubtree(
        Subtree.parse(subtreeFile(json, binary), octree: false),
      );
      expect(root.subtreeState, Tile3DState.ready);
      expect(root.hasContent, isFalse);
      expect(root.children.map((c) => (c.level, c.ix, c.iy)), [
        (1, 0, 0),
        (1, 1, 1),
      ]);
      final first = root.children[0], last = root.children[1];
      expect(
        '${first.contentUris.single}',
        'https://example.com/city/content/1/0/0.glb?key=abc',
      );
      expect(
        '${last.contentUris.single}',
        'https://example.com/city/content/1/1/1.glb?key=abc',
      );
      expect(first.geometricError, 200);
      expect(first.additive, isFalse);
      expect(first.parent, same(root));

      // Subtree 12 below the last level is x=2, y=2: a child of tile (1, 1).
      expect(first.children, isEmpty);
      final next = last.children.single;
      expect((next.level, next.ix, next.iy), (2, 2, 2));
      expect(next.isSubtreeRoot, isTrue);
      expect(next.geometricError, 100);
      expect(
        '${next.subtreeUri}',
        'https://example.com/city/subtrees/2/2/2.subtree?key=abc',
      );
    });

    test('nothing exists below the available levels', () {
      final root = implicitRoot(
        scheme: 'QUADTREE',
        volume: {
          'region': [0.0, 0.0, 0.01, 0.01, 0.0, 100.0],
        },
        subtreeLevels: 3,
        availableLevels: 2,
      );
      root.applySubtree(
        Subtree(
          branching: 4,
          tiles: const Availability.constant(true),
          contents: const [Availability.constant(true)],
          childSubtrees: const Availability.constant(true),
        ),
      );
      expect(root.hasContent, isTrue);
      expect(root.children, hasLength(4));
      expect(root.children.every((c) => c.children.isEmpty), isTrue);
      expect(root.children.every((c) => !c.isSubtreeRoot), isTrue);
    });
  });

  group('volumes of implicit tiles', () {
    test('a region is split by longitude and latitude', () {
      const region = RegionVolume(0.1, 0.2, 0.5, 0.6, 0, 800);
      final child = region.subdivide(2, 3, 1, 0, octree: false) as RegionVolume;
      expect(child.west, closeTo(0.4, 1e-12));
      expect(child.east, closeTo(0.5, 1e-12));
      expect(child.south, closeTo(0.3, 1e-12));
      expect(child.north, closeTo(0.4, 1e-12));
      expect(child.minHeight, 0);
      expect(child.maxHeight, 800);

      final high = region.subdivide(1, 0, 0, 1, octree: true) as RegionVolume;
      expect(high.minHeight, 400);
      expect(high.maxHeight, 800);
      expect(
        identical(region.subdivide(0, 0, 0, 0, octree: false), region),
        isTrue,
      );
    });

    test('a box is split along its axes', () {
      const box = BoxVolume([100, 200, 300], [40, 0, 0, 0, 20, 0, 0, 0, 10]);
      final quad = box.subdivide(1, 1, 0, 0, octree: false) as BoxVolume;
      expect(quad.center, [120, 190, 300]);
      expect(quad.axes, [20, 0, 0, 0, 10, 0, 0, 0, 10]);

      final oct = box.subdivide(2, 0, 3, 2, octree: true) as BoxVolume;
      expect(oct.center, [70, 215, 302.5]);
      expect(oct.axes, [10, 0, 0, 0, 5, 0, 0, 0, 2.5]);
      // The eight children fill the parent.
      final (_, _, _, radius) = box.sphere;
      final (_, _, _, childRadius) = box
          .subdivide(1, 0, 0, 0, octree: true)
          .sphere;
      expect(childRadius, closeTo(radius / 2, 1e-9));
    });

    test('implicit tiles get the sphere of their own volume', () {
      final root = implicitRoot(
        scheme: 'OCTREE',
        volume: {
          'box': [
            4000000.0, 500000.0, 4900000.0, //
            1000.0, 0.0, 0.0, //
            0.0, 1000.0, 0.0, //
            0.0, 0.0, 1000.0,
          ],
        },
        content: null,
      );
      root.applySubtree(
        Subtree(
          branching: 8,
          tiles: const Availability.constant(true),
          contents: const [],
          childSubtrees: const Availability.constant(false),
        ),
      );
      expect(root.children, hasLength(8));
      final corner = root.children.firstWhere(
        (c) => c.ix == 1 && c.iy == 1 && c.iz == 1,
      );
      expect(corner.centerX, closeTo(4000500, 1e-6));
      expect(corner.centerY, closeTo(500500, 1e-6));
      expect(corner.centerZ, closeTo(4900500, 1e-6));
      expect(corner.radius, closeTo(root.radius / 2, 1e-6));
      expect(corner.hasContent, isFalse);
      // Two levels in the subtree, three available: grandchildren are not
      // in this file, and no child subtree exists.
      expect(corner.children, isEmpty);
    });
  });

  group('tileset details', () {
    test('the draft extension is read like the 1.1 property', () {
      final root = parseTileset({
        'root': {
          'boundingVolume': {
            'region': [0.0, 0.0, 0.01, 0.01, 0.0, 100.0],
          },
          'geometricError': 100,
          'content': {'uri': '{level}_{x}_{y}.b3dm'},
          'extensions': {
            '3DTILES_implicit_tiling': {
              'subdivisionScheme': 'QUADTREE',
              'subtreeLevels': 4,
              'maximumLevel': 6,
              'subtrees': {'uri': '{level}.{x}.{y}.subtree'},
            },
          },
        },
      }, Uri.parse('https://example.com/t/tileset.json'))!;
      expect(root.isSubtreeRoot, isTrue);
      expect(root.implicit!.tiling.availableLevels, 7);
      expect(root.implicit!.tiling.subtreeLevels, 4);
    });

    test('the error of a tile grows with the tileset', () {
      // A model in its own coordinates, placed on the globe 150 times
      // larger.
      final root = parseTileset(
        {
          'root': {
            'boundingVolume': {
              'box': [0.5, 0.5, 0.5, 0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5],
            },
            'geometricError': 32,
            'children': [
              {
                'boundingVolume': {
                  'box': [0.25, 0.25, 0.25, 0.25, 0, 0, 0, 0.25, 0, 0, 0, 0.25],
                },
                'geometricError': 4,
              },
            ],
          },
        },
        Uri.parse('https://example.com/tileset.json'),
        parentTransform: Mat4d.eastNorthUp(
          40 * math.pi / 180,
          -75 * math.pi / 180,
          10,
          scale: 150,
          heading: math.pi / 2,
        ),
      )!;
      expect(root.geometricError, closeTo(32 * 150, 1e-6));
      expect(root.children.single.geometricError, closeTo(4 * 150, 1e-6));
      // The cube stands where it was put, 75 m on a side.
      expect(root.latitude * 180 / math.pi, closeTo(40, 0.01));
      expect(root.longitude * 180 / math.pi, closeTo(-75, 0.01));
      expect(root.radius, closeTo(75 * math.sqrt(3), 1e-3));
      expect(root.height, closeTo(10 + 75, 1));
    });

    test('a tile may ask for the camera to be near', () {
      final (x, y, z) = Wgs84.toEcef(
        40 * math.pi / 180,
        -75 * math.pi / 180,
        20,
      );
      final root = parseTileset({
        'root': {
          'boundingVolume': {
            'sphere': [x, y, z, 500],
          },
          'geometricError': 10,
          'children': [
            {
              'boundingVolume': {
                'sphere': [x, y, z, 50],
              },
              'viewerRequestVolume': {
                'sphere': [x, y, z, 120],
              },
              'geometricError': 0,
              'content': {'uri': 'inside.pnts'},
            },
          ],
        },
      }, Uri.parse('https://example.com/tileset.json'))!;
      expect(root.requestVolume, isNull);
      final request = root.children.single.requestVolume!;
      expect(request.radius, 120);
      expect(request.height, closeTo(20, 1e-6));
      expect(request.mercatorX, closeTo((180 - 75) / 360, 1e-9));
      expect(
        request.unitsPerMeter,
        closeTo(1 / math.cos(40 * math.pi / 180), 1e-6),
      );
      expect(root.volume, isA<SphereVolume>());
    });
  });
}
