import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';

double _radians(double degrees) => degrees * math.pi / 180;

/// A minimal GLB: header plus a JSON chunk.
Uint8List _glb(Map<String, Object?> json) {
  var text = utf8.encode(jsonEncode(json));
  while (text.length % 4 != 0) {
    text = Uint8List.fromList([...text, 0x20]);
  }
  final bytes = ByteData(20 + text.length)
    ..setUint32(0, 0x46546C67, Endian.little) // "glTF"
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, 20 + text.length, Endian.little)
    ..setUint32(12, text.length, Endian.little)
    ..setUint32(16, 0x4E4F534A, Endian.little); // "JSON"
  return bytes.buffer.asUint8List()..setAll(20, text);
}

Uint8List _b3dm(Uint8List glb, {Map<String, Object?>? featureTable}) {
  var table = utf8.encode(jsonEncode(featureTable ?? {'BATCH_LENGTH': 0}));
  while ((28 + table.length) % 8 != 0) {
    table = Uint8List.fromList([...table, 0x20]);
  }
  final length = 28 + table.length + glb.length;
  final header = ByteData(28)
    ..setUint8(0, 0x62) // b
    ..setUint8(1, 0x33) // 3
    ..setUint8(2, 0x64) // d
    ..setUint8(3, 0x6D) // m
    ..setUint32(4, 1, Endian.little)
    ..setUint32(8, length, Endian.little)
    ..setUint32(12, table.length, Endian.little);
  return Uint8List.fromList([...header.buffer.asUint8List(), ...table, ...glb]);
}

void main() {
  group('Wgs84', () {
    test('known points', () {
      final (x, y, z) = Wgs84.toEcef(0, 0, 0);
      expect(x, closeTo(6378137, 1e-6));
      expect(y, closeTo(0, 1e-6));
      expect(z, closeTo(0, 1e-6));
      final (_, _, poleZ) = Wgs84.toEcef(math.pi / 2, 0, 0);
      expect(poleZ, closeTo(6356752.314245, 1e-3));
    });

    test('geodetic and ECEF round-trip', () {
      for (final (lat, lon, h) in [
        (52.52, 13.405, 34.0),
        (-33.8688, 151.2093, 0.0),
        (40.0425, -75.6125, 503.75),
        (78.2, -15.6, 9000.0),
        (0.0, 179.99, -120.0),
      ]) {
        final (x, y, z) = Wgs84.toEcef(_radians(lat), _radians(lon), h);
        final (lat2, lon2, h2) = Wgs84.toGeodetic(x, y, z);
        expect(lat2, closeTo(_radians(lat), 1e-11));
        expect(lon2, closeTo(_radians(lon), 1e-11));
        expect(h2, closeTo(h, 1e-4));
      }
    });
  });

  group('tileset parsing', () {
    final base = Uri.parse('https://example.com/data/tileset.json?key=abc');

    test('regions, refinement and content links', () {
      final root = parseTileset({
        'asset': {'version': '1.0'},
        'geometricError': 100,
        'root': {
          'boundingVolume': {
            'region': [-1.3197, 0.6988, -1.3196, 0.6989, 0, 60],
          },
          'geometricError': 70,
          'refine': 'ADD',
          'content': {'uri': 'parent.b3dm'},
          'children': [
            {
              'boundingVolume': {
                'region': [-1.3197, 0.6988, -1.31965, 0.69885, 0, 20],
              },
              'geometricError': 0,
              'content': {'url': 'tiles/child.b3dm?v=2'},
            },
            {
              'boundingVolume': {
                'sphere': [0, 0, 0, 5],
              },
              'geometricError': 0,
              'refine': 'REPLACE',
              'content': {'uri': 'nested/tileset.json'},
            },
          ],
        },
      }, base)!;

      expect(root.additive, isTrue);
      expect(root.geometricError, 70);
      expect(root.latitude, closeTo(0.69885, 1e-9));
      expect(root.longitude, closeTo(-1.31965, 1e-9));
      expect(root.height, closeTo(30, 1e-6));
      expect(root.radius, greaterThan(250));
      expect(root.radius, lessThan(500));
      // Relative links keep the tileset's API key.
      expect(
        '${root.contentUris.single}',
        'https://example.com/data/parent.b3dm?key=abc',
      );

      final child = root.children[0];
      expect(child.additive, isTrue, reason: 'inherited from the parent');
      expect(child.parent, same(root));
      expect(child.contentUris.single.queryParameters, {
        'key': 'abc',
        'v': '2',
      });
      expect(child.hasExternalTileset, isFalse);

      final nested = root.children[1];
      expect(nested.additive, isFalse);
      expect(nested.hasExternalTileset, isTrue);
    });

    test('boxes follow the tile transform', () {
      // A tile translated to a point on the equator and scaled by 100.
      final (x, y, z) = Wgs84.toEcef(0, _radians(10), 50);
      final root = parseTileset({
        'root': {
          'transform': [100, 0, 0, 0, 0, 100, 0, 0, 0, 0, 100, 0, x, y, z, 1],
          'boundingVolume': {
            'box': [0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0, 12],
          },
          'geometricError': 1,
          'children': [
            {
              'transform': [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1, 1],
              'boundingVolume': {
                'sphere': [0, 0, 0, 2],
              },
              'geometricError': 0,
            },
          ],
        },
      }, base)!;
      expect(root.radius, closeTo(1300, 1e-6));
      expect(root.longitude, closeTo(_radians(10), 1e-10));
      expect(root.latitude, closeTo(0, 1e-10));
      expect(root.height, closeTo(50, 1e-4));
      expect(root.additive, isFalse, reason: 'REPLACE is the default');
      // Child transforms multiply onto the parent's: one local unit along z
      // is a hundred meters north here.
      final child = root.children.single;
      expect(child.radius, closeTo(200, 1e-6));
      expect(child.centerZ - root.centerZ, closeTo(100, 1e-6));
    });

    test('the local frame is east, up, north in Mercator units', () {
      final latitude = _radians(60);
      final (x, y, z) = Wgs84.toEcef(latitude, _radians(25), 0);
      final tile = parseTileset({
        'root': {
          'boundingVolume': {
            'sphere': [x, y, z, 10],
          },
          'geometricError': 0,
        },
      }, base)!;
      expect(tile.unitsPerMeter, closeTo(2, 1e-9));
      final toLocal = tile.ecefToLocalScene;

      final (cx, cy, cz) = Mat4d.transformPoint(toLocal, x, y, z);
      expect([cx, cy, cz], everyElement(closeTo(0, 1e-6)));

      // 10 m up.
      final (ux, uy, uz) = Wgs84.toEcef(latitude, _radians(25), 10);
      final (ax, ay, az) = Mat4d.transformPoint(toLocal, ux, uy, uz);
      expect(ax, closeTo(0, 1e-6));
      expect(ay, closeTo(20, 1e-6));
      expect(az, closeTo(0, 1e-6));

      // A little to the north and to the east.
      final (nx, ny, nz) = Wgs84.toEcef(latitude + 1e-6, _radians(25), 0);
      final (bx, _, bz) = Mat4d.transformPoint(toLocal, nx, ny, nz);
      expect(bz, greaterThan(10));
      expect(bx.abs(), lessThan(1e-3));
      final (ex, ey, ez) = Wgs84.toEcef(latitude, _radians(25) + 1e-6, 0);
      final (dx, _, dz) = Mat4d.transformPoint(toLocal, ex, ey, ez);
      expect(dx, greaterThan(5));
      expect(dz.abs(), lessThan(1e-3));
    });
  });

  test('the up axis of a nested tileset is its own', () {
    Map<String, Object?> json(String? up) => {
      'asset': {'version': '1.0', 'gltfUpAxis': ?up},
      'root': {
        'geometricError': 1,
        'boundingVolume': {
          'sphere': [0, 0, 6378137, 100],
        },
        'content': {'uri': 'a.json'},
      },
    };
    final uri = Uri.parse('https://example.com/tileset.json');
    final outer = parseTileset(json('Z'), uri)!;
    expect(outer.gltfIsZUp, isTrue);
    expect(parseTileset(json(null), uri)!.gltfIsZUp, isFalse);
    // Its own, or that of the tileset around it.
    expect(parseTileset(json('Y'), uri, parent: outer)!.gltfIsZUp, isFalse);
    expect(parseTileset(json(null), uri, parent: outer)!.gltfIsZUp, isTrue);
  });

  test('the credit of a .gltf file is read', () {
    Uint8List file(Object json) => utf8.encode(jsonEncode(json));
    expect(
      gltfCopyright(
        file({
          'asset': {'version': '2.0', 'copyright': 'Someone'},
        }),
      ),
      'Someone',
    );
    expect(gltfCopyright(file({'asset': {}})), isNull);
    expect(gltfCopyright(utf8.encode('no json')), isNull);
  });

  group('tile content', () {
    test('a plain glb is passed through', () {
      final glb = _glb({
        'asset': {'version': '2.0'},
      });
      final models = decodeTileContent(glb);
      expect(models.single.glb, glb);
      expect(models.single.rtcCenter, isNull);
    });

    test('b3dm: the model and its RTC center', () {
      final glb = _glb({
        'asset': {'version': '2.0'},
      });
      final models = decodeTileContent(
        _b3dm(
          glb,
          featureTable: {
            'BATCH_LENGTH': 3,
            'RTC_CENTER': [1214914.5, -4736388.0, 4081548.0],
          },
        ),
      );
      expect(models.single.glb, glb);
      expect(models.single.rtcCenter, [1214914.5, -4736388.0, 4081548.0]);
    });

    test('the CESIUM_RTC extension is read from the glb', () {
      final glb = _glb({
        'asset': {'version': '2.0'},
        'extensions': {
          'CESIUM_RTC': {
            'center': [1, 2, 3],
          },
        },
      });
      expect(decodeTileContent(_b3dm(glb)).single.rtcCenter, [1, 2, 3]);
    });

    test('composites yield every inner model', () {
      final a = _b3dm(
        _glb({
          'asset': {'version': '2.0'},
          'a': 1,
        }),
      );
      final b = _b3dm(
        _glb({
          'asset': {'version': '2.0'},
          'b': 22,
        }),
      );
      final header = ByteData(16)
        ..setUint8(0, 0x63) // c
        ..setUint8(1, 0x6D) // m
        ..setUint8(2, 0x70) // p
        ..setUint8(3, 0x74) // t
        ..setUint32(4, 1, Endian.little)
        ..setUint32(8, 16 + a.length + b.length, Endian.little)
        ..setUint32(12, 2, Endian.little);
      final models = decodeTileContent(
        Uint8List.fromList([...header.buffer.asUint8List(), ...a, ...b]),
      );
      expect(models, hasLength(2));
    });

    test('unknown and truncated content is ignored', () {
      expect(
        decodeTileContent(Uint8List.fromList(utf8.encode('pnts....'))),
        isEmpty,
      );
      expect(decodeTileContent(Uint8List(3)), isEmpty);
    });
  });
}
