import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart'
    show pointInPolygon;
import 'package:flutter_gpu_map/src/tiles3d/cesium_ion.dart';
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_gpu_map/src/tiles3d/trim.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A tile file: [magic], a header of [headerLength] bytes with the lengths
/// of the feature table, then the table and [payload].
Uint8List tileFile(
  String magic,
  int headerLength,
  Map<String, Object?> featureTable,
  List<int> featureBinary, {
  List<int> payload = const [],
  int? gltfFormat,
}) {
  var table = utf8.encode(jsonEncode(featureTable));
  while ((headerLength + table.length) % 8 != 0) {
    table = Uint8List.fromList([...table, 0x20]);
  }
  final length =
      headerLength + table.length + featureBinary.length + payload.length;
  final header = ByteData(headerLength)
    ..setUint32(4, 1, Endian.little)
    ..setUint32(8, length, Endian.little)
    ..setUint32(12, table.length, Endian.little)
    ..setUint32(16, featureBinary.length, Endian.little);
  for (var i = 0; i < 4; i++) {
    header.setUint8(i, magic.codeUnitAt(i));
  }
  if (gltfFormat != null) header.setUint32(28, gltfFormat, Endian.little);
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    ...table,
    ...featureBinary,
    ...payload,
  ]);
}

List<int> floats(List<double> values) =>
    Float32List.fromList(values).buffer.asUint8List();

List<int> shorts(List<int> values) =>
    Uint16List.fromList(values).buffer.asUint8List();

void main() {
  group('point clouds', () {
    test('positions and colors are read', () {
      final file = tileFile(
        'pnts',
        28,
        {
          'POINTS_LENGTH': 2,
          'RTC_CENTER': [100, 200, 300],
          'POSITION': {'byteOffset': 0},
          'RGB': {'byteOffset': 24},
        },
        [
          ...floats([1, 2, 3, 4, 5, 6]),
          255,
          0,
          0,
          0,
          128,
          255,
        ],
      );
      final contents = decodeTile(file);
      expect(contents.models, isEmpty);
      final cloud = contents.points.single;
      expect(cloud.length, 2);
      expect(cloud.positions, [1, 2, 3, 4, 5, 6]);
      expect(cloud.colors, [255, 0, 0, 255, 0, 128, 255, 255]);
      expect(cloud.rtcCenter, [100, 200, 300]);
    });

    test('quantized positions, 565 colors and a constant color', () {
      final quantized = tileFile(
        'pnts',
        28,
        {
          'POINTS_LENGTH': 2,
          'POSITION_QUANTIZED': {'byteOffset': 0},
          'QUANTIZED_VOLUME_OFFSET': [10, 20, 30],
          'QUANTIZED_VOLUME_SCALE': [100, 100, 100],
          'RGB565': {'byteOffset': 12},
        },
        [
          ...shorts([0, 65535, 32768, 65535, 0, 0]),
          ...shorts([0xF800, 0x07E0]),
        ],
      );
      final cloud = decodeTile(quantized).points.single;
      expect(cloud.positions[0], 10);
      expect(cloud.positions[1], 120);
      expect(cloud.positions[2], closeTo(80, 0.01));
      expect(cloud.positions[3], 110);
      expect(cloud.colors, [255, 0, 0, 255, 0, 255, 0, 255]);

      final plain = tileFile('pnts', 28, {
        'POINTS_LENGTH': 1,
        'POSITION': {'byteOffset': 0},
        'CONSTANT_RGBA': [255, 255, 0, 255],
      }, floats([0, 0, 0]));
      final yellow = decodeTile(plain).points.single;
      expect(yellow.colors, isNull);
      expect(yellow.constantColor, [1, 1, 0, 1]);
    });

    test('files that cannot be read give nothing', () {
      // Draco-compressed points have no POSITION in the table.
      final draco = tileFile('pnts', 28, {'POINTS_LENGTH': 3}, const []);
      expect(decodeTile(draco).isEmpty, isTrue);
      final cut = tileFile('pnts', 28, {
        'POINTS_LENGTH': 10,
        'POSITION': {'byteOffset': 0},
      }, floats([1, 2, 3]));
      expect(decodeTile(cut).isEmpty, isTrue);
      expect(decodeTile(Uint8List.fromList([1, 2, 3])).isEmpty, isTrue);
    });
  });

  group('instanced models', () {
    final glb = [0x67, 0x6C, 0x54, 0x46, 2, 0, 0, 0, 12, 0, 0, 0];

    test('instances get a position, an orientation and a scale', () {
      final file = tileFile(
        'i3dm',
        32,
        {
          'INSTANCES_LENGTH': 2,
          'RTC_CENTER': [1000, 0, 0],
          'POSITION': {'byteOffset': 0},
          'NORMAL_UP': {'byteOffset': 24},
          'NORMAL_RIGHT': {'byteOffset': 48},
          'SCALE': {'byteOffset': 72},
        },
        [
          ...floats([1, 2, 3, 4, 5, 6]),
          // Up is +z, right is +x for the first; up +y, right +z for the
          // second.
          ...floats([0, 0, 1, 0, 1, 0]),
          ...floats([1, 0, 0, 0, 0, 1]),
          ...floats([2, 3]),
        ],
        payload: glb,
        gltfFormat: 1,
      );
      final instanced = decodeTile(file).instances.single;
      expect(instanced.glb, glb);
      expect(instanced.uri, isNull);
      expect(instanced.transforms, hasLength(2));
      final first = instanced.transforms[0];
      // Translation, with the center added.
      expect([first[12], first[13], first[14]], [1001, 2, 3]);
      // x goes to right, y to up, z to right x up = -y, all doubled.
      expect([first[0], first[1], first[2]], [2, 0, 0]);
      expect([first[4], first[5], first[6]], [0, 0, 2]);
      expect([first[8], first[9], first[10]], [0, -2, 0]);
      final second = instanced.transforms[1];
      expect([second[12], second[13], second[14]], [1004, 5, 6]);
      expect([second[0], second[1], second[2]], [0, 0, 3]);
      expect([second[4], second[5], second[6]], [0, 3, 0]);
    });

    test('east-north-up instances follow the globe', () {
      final (x, y, z) = Wgs84.toEcef(0, math.pi / 2, 0); // On the +y axis.
      final file = tileFile(
        'i3dm',
        32,
        {
          'INSTANCES_LENGTH': 1,
          'EAST_NORTH_UP': true,
          'RTC_CENTER': [x, y, z],
          'POSITION': {'byteOffset': 0},
        },
        floats([0, 0, 0]),
        payload: glb,
        gltfFormat: 1,
      );
      final m = decodeTile(file).instances.single.transforms.single;
      // East is -x there, north +z, up +y.
      expect([m[0], m[1], m[2]], [closeTo(-1, 1e-9), closeTo(0, 1e-9), 0]);
      expect([m[4], m[5], m[6]], [closeTo(0, 1e-9), closeTo(0, 1e-9), 1]);
      expect(
        [m[8], m[9], m[10]],
        [closeTo(0, 1e-9), closeTo(1, 1e-9), closeTo(0, 1e-9)],
      );
    });

    test('a model kept in another file is named', () {
      final file = tileFile(
        'i3dm',
        32,
        {
          'INSTANCES_LENGTH': 1,
          'POSITION': {'byteOffset': 0},
        },
        floats([0, 0, 0]),
        payload: [...utf8.encode('tree.glb'), 0, 0, 0, 0],
        gltfFormat: 0,
      );
      final instanced = decodeTile(file).instances.single;
      expect(instanced.uri, 'tree.glb');
      expect(instanced.glb, isNull);
      final m = instanced.transforms.single;
      expect([m[0], m[5], m[10], m[15]], [1, 1, 1, 1]);
    });

    test('a composite holds every kind', () {
      final points = tileFile('pnts', 28, {
        'POINTS_LENGTH': 1,
        'POSITION': {'byteOffset': 0},
      }, floats([0, 0, 0]));
      final trees = tileFile(
        'i3dm',
        32,
        {
          'INSTANCES_LENGTH': 1,
          'POSITION': {'byteOffset': 0},
        },
        floats([0, 0, 0]),
        payload: glb,
        gltfFormat: 1,
      );
      final header = ByteData(16)
        ..setUint8(0, 0x63) // c
        ..setUint8(1, 0x6D) // m
        ..setUint8(2, 0x70) // p
        ..setUint8(3, 0x74) // t
        ..setUint32(4, 1, Endian.little)
        ..setUint32(8, 16 + points.length + trees.length, Endian.little)
        ..setUint32(12, 2, Endian.little);
      final contents = decodeTile(
        Uint8List.fromList([
          ...header.buffer.asUint8List(),
          ...points,
          ...trees,
        ]),
      );
      expect(contents.points, hasLength(1));
      expect(contents.instances, hasLength(1));
      expect(contents.models, isEmpty);
      expect(contents.isEmpty, isFalse);
    });
  });

  group('legacy glTF', () {
    Uint8List glbOf(Map<String, Object?> json, [List<int> binary = const []]) {
      var text = utf8.encode(jsonEncode(json));
      while (text.length % 4 != 0) {
        text = Uint8List.fromList([...text, 0x20]);
      }
      final bin = binary.isEmpty ? 0 : 8 + binary.length;
      final header = ByteData(20)
        ..setUint32(0, 0x46546C67, Endian.little)
        ..setUint32(4, 2, Endian.little)
        ..setUint32(8, 20 + text.length + bin, Endian.little)
        ..setUint32(12, text.length, Endian.little)
        ..setUint32(16, 0x4E4F534A, Endian.little);
      final chunk = ByteData(8)
        ..setUint32(0, binary.length, Endian.little)
        ..setUint32(4, 0x004E4942, Endian.little);
      return Uint8List.fromList([
        ...header.buffer.asUint8List(),
        ...text,
        if (binary.isNotEmpty) ...chunk.buffer.asUint8List(),
        ...binary,
      ]);
    }

    Map<String, Object?> jsonOf(Uint8List glb) {
      final data = ByteData.sublistView(glb);
      expect(data.getUint32(8, Endian.little), glb.length);
      final length = data.getUint32(12, Endian.little);
      expect(length % 4, 0);
      return jsonDecode(utf8.decode(glb.sublist(20, 20 + length)))
          as Map<String, Object?>;
    }

    test('materials with shaders of their own become plain ones', () {
      final binary = [1, 2, 3, 4, 5, 6, 7, 8];
      final legacy = glbOf({
        'asset': {'version': '2.0'},
        'extensionsUsed': ['KHR_techniques_webgl', 'KHR_texture_transform'],
        'extensionsRequired': ['KHR_techniques_webgl'],
        'extensions': {
          'KHR_techniques_webgl': {'programs': [], 'shaders': []},
        },
        'materials': [
          {
            'alphaMode': 'BLEND',
            'extensions': {
              'KHR_techniques_webgl': {
                'technique': 0,
                'values': {
                  'u_diffuse': {'index': 3, 'texCoord': 0},
                },
              },
            },
          },
          {
            'extensions': {
              'KHR_techniques_webgl': {
                'technique': 0,
                'values': {
                  'u_diffuse': [0.5, 0.25, 0.125],
                },
              },
            },
          },
          {
            'pbrMetallicRoughness': {'metallicFactor': 1},
          },
        ],
      }, binary);
      final modern = modernizeGlb(legacy);
      final json = jsonOf(modern);
      expect(json['extensionsRequired'], isNull);
      expect(json['extensionsUsed'], ['KHR_texture_transform']);
      expect(json['extensions'], isNull);
      final materials = json['materials']! as List;
      expect(materials[0], {
        'alphaMode': 'BLEND',
        'pbrMetallicRoughness': {
          'baseColorTexture': {'index': 3, 'texCoord': 0},
          'metallicFactor': 0,
          'roughnessFactor': 1,
        },
      });
      expect(
        ((materials[1] as Map)['pbrMetallicRoughness']
            as Map)['baseColorFactor'],
        [0.5, 0.25, 0.125, 1],
      );
      expect(materials[2], {
        'pbrMetallicRoughness': {'metallicFactor': 1},
      });
      // The binary chunk follows unchanged.
      expect(modern.sublist(modern.length - binary.length), binary);
      expect(
        ByteData.sublistView(
          modern,
        ).getUint32(modern.length - 16, Endian.little),
        binary.length,
      );
    });

    test('other models are left as they are', () {
      final plain = glbOf({
        'asset': {'version': '2.0'},
        'materials': [<String, Object?>{}],
      });
      expect(identical(modernizeGlb(plain), plain), isTrue);
      final junk = Uint8List.fromList([1, 2, 3]);
      expect(identical(modernizeGlb(junk), junk), isTrue);
    });
  });

  group('Cesium ion', () {
    test('an asset is resolved to its tileset and token', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/v1/assets/96188/endpoint');
        expect(request.url.queryParameters['access_token'], 'my-token');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'type': '3DTILES',
              'url': 'https://assets.ion.cesium.com/96188/tileset.json',
              'accessToken': 'asset-token',
              'attributions': [
                {
                  'html':
                      '<span><a href="https://cesium.com">Cesium ion</a></span>',
                  'collapsible': false,
                },
                {'html': 'Data © <b>Example</b>'},
              ],
            }),
          ),
          200,
        );
      });
      final endpoint = await resolveIonEndpoint(
        client,
        assetId: 96188,
        accessToken: 'my-token',
      );
      expect(endpoint.url, 'https://assets.ion.cesium.com/96188/tileset.json');
      expect(endpoint.headers, {'Authorization': 'Bearer asset-token'});
      expect(endpoint.attribution, 'Cesium ion · Data © Example');
    });

    test('a credit that is a picture is read by its name', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'type': '3DTILES',
            'url': 'https://assets.ion.cesium.com/1/tileset.json',
            'attributions': [
              {
                'html':
                    '<span><a href="https://cesium.com"><img '
                    'src="https://a.com/ion.png" alt="Cesium ion"></a></span>',
              },
              {'html': "<IMG alt='Tom &amp; Co' src='x.png'> Data"},
              {'html': '<img src="nameless.png">'},
              {'html': '<img alt="" src="empty.png">'},
            ],
          }),
          200,
        ),
      );
      final endpoint = await resolveIonEndpoint(
        client,
        assetId: 1,
        accessToken: 'my-token',
      );
      expect(endpoint.attribution, 'Cesium ion · Tom & Co Data');
    });

    test('an asset hosted elsewhere keeps its own address', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'type': '3DTILES',
            'externalType': '3DTILES',
            'options': {
              'url': 'https://tile.googleapis.com/v1/3dtiles/root.json?key=K',
            },
            'attributions': <Object>[],
          }),
          200,
        ),
      );
      final endpoint = await resolveIonEndpoint(
        client,
        assetId: 2275207,
        accessToken: 't',
      );
      expect(endpoint.url, contains('tile.googleapis.com'));
      expect(endpoint.headers, isEmpty);
      expect(endpoint.attribution, isNull);
    });

    test(
      'refusals and other asset types are errors without the token',
      () async {
        Object? error;
        try {
          await resolveIonEndpoint(
            MockClient(
              (_) async => http.Response('{"code":"InvalidCredentials"}', 401),
            ),
            assetId: 1,
            accessToken: 'secret-token',
          );
        } on http.ClientException catch (e) {
          error = e;
        }
        expect(error, isNotNull);
        expect('$error', contains('401'));
        expect('$error', isNot(contains('secret-token')));

        await expectLater(
          resolveIonEndpoint(
            MockClient(
              (_) async => http.Response(
                jsonEncode({'type': 'TERRAIN', 'url': 'https://x'}),
                200,
              ),
            ),
            assetId: 1,
            accessToken: 't',
          ),
          throwsFormatException,
        );
      },
    );

    test('the layer keeps the asset and the token', () {
      const layer = Tiles3DLayer.ion(
        assetId: 96188,
        accessToken: 'my-token',
        replaceBelow: true,
      );
      expect(layer.url, isEmpty);
      expect(layer.ionAssetId, 96188);
      expect(layer.ionAccessToken, 'my-token');
      expect(layer.replaceBelow, isTrue);
      const plain = Tiles3DLayer(url: 'https://example.com/tileset.json');
      expect(plain.ionAssetId, isNull);
      // A later tileset replaces the earlier ones unless told otherwise.
      expect(plain.replaceBelow, isTrue);
      expect(plain.isGround, isFalse);
    });
  });

  group('cutouts', () {
    test('points are tested against the outline', () {
      final square = MapCutout(
        Float64List.fromList([0.4, 0.4, 0.6, 0.4, 0.6, 0.6, 0.4, 0.6]),
      );
      expect(square.contains(0.5, 0.5), isTrue);
      expect(square.contains(0.41, 0.59), isTrue);
      expect(square.contains(0.39, 0.5), isFalse);
      expect(square.contains(0.5, 0.61), isFalse);
      expect(square.mayTouch(0.7, 0.5, 0.11), isTrue);
      expect(square.mayTouch(0.7, 0.5, 0.05), isFalse);

      // An L shape: the notch is outside.
      final shape = [
        0.0,
        0.0,
        2.0,
        0.0,
        2.0,
        1.0,
        1.0,
        1.0,
        1.0,
        2.0,
        0.0,
        2.0,
      ];
      expect(pointInPolygon(shape, 0.5, 1.5), isTrue);
      expect(pointInPolygon(shape, 1.5, 0.5), isTrue);
      expect(pointInPolygon(shape, 1.5, 1.5), isFalse);
    });

    test('geographic corners make a cutout', () {
      final cutout = MapCutout.fromLatLng(const [
        LatLng(52.0, 13.0),
        LatLng(52.0, 13.1),
        LatLng(52.1, 13.1),
        LatLng(52.1, 13.0),
      ]);
      final inside = WebMercator.project(const LatLng(52.05, 13.05));
      final outside = WebMercator.project(const LatLng(52.2, 13.05));
      expect(cutout.contains(inside.x, inside.y), isTrue);
      expect(cutout.contains(outside.x, outside.y), isFalse);
    });

    group('across the antimeridian', () {
      // Two degrees around 180, over the Fiji islands.
      final cutout = MapCutout.fromLatLng(const [
        LatLng(-18, 179),
        LatLng(-18, -179),
        LatLng(-16, -179),
        LatLng(-16, 179),
      ]);

      test('both sides are inside, the rest of the world is not', () {
        for (final longitude in [179.5, 180.0, -180.0, -179.5]) {
          final at = WebMercator.project(LatLng(-17, longitude));
          expect(cutout.contains(at.x, at.y), isTrue, reason: '$longitude');
          expect(cutout.mayTouch(at.x, at.y, 0), isTrue, reason: '$longitude');
        }
        for (final longitude in [0.0, 178.0, -178.0]) {
          final at = WebMercator.project(LatLng(-17, longitude));
          expect(cutout.contains(at.x, at.y), isFalse, reason: '$longitude');
          expect(cutout.mayTouch(at.x, at.y, 0), isFalse, reason: '$longitude');
        }
      });

      test('it lies around a tile on either side', () {
        for (final longitude in [179.5, -179.5]) {
          final at = WebMercator.project(LatLng(-17, longitude));
          final area = cutout.around(at.x, at.y);
          expect(pointInPolygon(area.outline, 0, 0), isTrue);
          final east = [
            for (var i = 0; i < area.outline.length; i += 2) area.outline[i],
          ];
          // Two degrees wide, not the way around the world.
          expect(
            east.reduce(math.max) - east.reduce(math.min),
            closeTo(2 / 360 * WebMercator.worldSize, 1),
          );
        }
      });

      test('the box of a tileset there is one piece', () {
        final (x, y, z) = Wgs84.toEcef(-17 * math.pi / 180, math.pi, 0);
        final box = MapCutout.ofVolume(SphereVolume(x, y, z, 5000));
        expect(box.maxX - box.minX, lessThan(0.001));
        for (final longitude in [179.99, -179.99]) {
          final at = WebMercator.project(LatLng(-17, longitude));
          expect(box.contains(at.x, at.y), isTrue, reason: '$longitude');
        }
      });
    });

    test('a tileset volume gives its footprint', () {
      // A region around Berlin.
      double rad(double degrees) => degrees * math.pi / 180;
      final region = MapCutout.ofVolume(
        RegionVolume(rad(13.3), rad(52.4), rad(13.5), rad(52.6), 0, 300),
      );
      final berlin = WebMercator.project(const LatLng(52.5, 13.4));
      final potsdam = WebMercator.project(const LatLng(52.4, 13.06));
      expect(region.contains(berlin.x, berlin.y), isTrue);
      expect(region.contains(potsdam.x, potsdam.y), isFalse);

      // A box 200 m by 100 m on the ground and 30 m tall, at the same
      // place, lying east-west.
      final (cx, cy, cz) = Wgs84.toEcef(rad(52.5), rad(13.4), 15);
      final lat = rad(52.5), lon = rad(13.4);
      final east = [-math.sin(lon), math.cos(lon), 0.0];
      final north = [
        -math.sin(lat) * math.cos(lon),
        -math.sin(lat) * math.sin(lon),
        math.cos(lat),
      ];
      final up = [
        math.cos(lat) * math.cos(lon),
        math.cos(lat) * math.sin(lon),
        math.sin(lat),
      ];
      final box = MapCutout.ofVolume(
        BoxVolume(
          [cx, cy, cz],
          [
            for (final v in east) v * 100,
            for (final v in up) v * 15,
            for (final v in north) v * 50,
          ],
        ),
      );
      LatLng offset(double eastMeters, double northMeters) => LatLng(
        52.5 + northMeters / 111320,
        13.4 + eastMeters / (111320 * math.cos(lat)),
      );
      bool has(double e, double n) {
        final p = WebMercator.project(offset(e, n));
        return box.contains(p.x, p.y);
      }

      expect(has(0, 0), isTrue);
      expect(has(90, 40), isTrue);
      expect(has(-90, -40), isTrue);
      expect(has(110, 0), isFalse);
      expect(has(0, 60), isFalse);

      // Half the size.
      final small = MapCutout.ofVolume(
        BoxVolume(
          [cx, cy, cz],
          [
            for (final v in east) v * 100,
            for (final v in up) v * 15,
            for (final v in north) v * 50,
          ],
        ),
        scale: 0.5,
      );
      final edge = WebMercator.project(offset(90, 0));
      expect(small.contains(edge.x, edge.y), isFalse);

      final sphere = MapCutout.ofVolume(SphereVolume(cx, cy, cz, 500));
      final near = WebMercator.project(offset(300, 300));
      final far = WebMercator.project(offset(600, 0));
      expect(sphere.contains(near.x, near.y), isTrue);
      expect(sphere.contains(far.x, far.y), isFalse);
    });

    final identity = Float64List(16)
      ..[0] = 1
      ..[5] = 1
      ..[10] = 1
      ..[15] = 1;

    test('triangles inside a cutout are dropped', () {
      // Two triangles: one around x=1, one around x=11, at y up.
      final positions = Float32List.fromList([
        0, 5, 0, 2, 5, 0, 1, 5, 2, //
        10, 5, 0, 12, 5, 0, 11, 5, 2,
      ]);
      final aroundFirst = Float64List.fromList([-1, -1, 3, -1, 3, 3, -1, 3]);
      final nowhere = Float64List.fromList([50, 50, 60, 50, 60, 60, 50, 60]);
      MeshArrays? cut(
        List<Float64List> polygons, {
        List<int>? indices,
        Float64List? at,
      }) => cutMesh(
        positions: positions,
        indices: indices,
        transform: at ?? identity,
        polygons: polygons,
      );

      expect(cut([nowhere]), isNull);
      expect(cut([]), isNull);
      expect(cut([aroundFirst])!.indices, [3, 4, 5]);
      expect(cut([aroundFirst], indices: [3, 4, 5, 0, 1, 2])!.indices, [
        3,
        4,
        5,
      ]);
      // Wholly removed triangles add no vertices.
      expect(cut([aroundFirst])!.positions, positions);
      // The transform moves the mesh before testing: ten units west, the
      // second triangle is the one in the cutout.
      final shifted = Float64List.fromList(identity)..[12] = -10;
      expect(cut([aroundFirst], at: shifted)!.indices, [0, 1, 2]);
      // Everything gone.
      final all = Float64List.fromList([-5, -5, 20, -5, 20, 20, -5, 20]);
      expect(cut([all])!.indices, isEmpty);
    });

    test('a hole in a cutout is left standing', () {
      // Three small triangles: in the cutout, in its hole, and outside.
      final positions = Float32List.fromList([
        10, 0, 10, 12, 0, 10, 11, 0, 12, //
        49, 0, 49, 51, 0, 49, 50, 0, 51, //
        200, 0, 200, 202, 0, 200, 201, 0, 202,
      ]);
      final outline = Float64List.fromList([0, 0, 100, 0, 100, 100, 0, 100]);
      final hole = Float64List.fromList([40, 40, 60, 40, 60, 60, 40, 60]);
      final cut = cutMesh(
        positions: positions,
        transform: identity,
        polygons: [outline],
        holes: [
          [hole],
        ],
      )!;
      expect(cut.indices, [3, 4, 5, 6, 7, 8]);

      final cutout = MapCutout(outline, holes: [hole]);
      expect(cutout.contains(10, 10), isTrue);
      expect(cutout.contains(50, 50), isFalse);
      expect(cutout.contains(200, 200), isFalse);
    });

    test('a triangle across the rim of a hole is cut along it', () {
      final positions = Float32List.fromList([30, 0, 45, 50, 0, 45, 40, 0, 55]);
      final outline = Float64List.fromList([0, 0, 100, 0, 100, 100, 0, 100]);
      final hole = Float64List.fromList([40, 40, 60, 40, 60, 60, 40, 60]);
      final cut = cutMesh(
        positions: positions,
        transform: identity,
        polygons: [outline],
        holes: [
          [hole],
        ],
        maxDepth: 6,
      )!;
      // What is left lies in the hole (x from 40), not in the cutout.
      expect(cut.indices, isNotEmpty);
      for (final index in cut.indices) {
        expect(cut.positions[index * 3], greaterThan(38));
      }
    });

    group('pressing down', () {
      // A level square of ground, 100 by 100 at height 10, as two
      // triangles.
      final ground = Float32List.fromList([
        0, 10, 0, 100, 10, 0, 100, 10, 100, 0, 10, 100, //
      ]);
      const corners = [0, 1, 2, 0, 2, 3];
      final middle = Float64List.fromList([40, 40, 60, 40, 60, 60, 40, 60]);

      double areaOf(MeshArrays mesh) {
        var sum = 0.0;
        for (var i = 0; i < mesh.indices.length; i += 3) {
          final a = mesh.indices[i] * 3, b = mesh.indices[i + 1] * 3;
          final c = mesh.indices[i + 2] * 3;
          final p = mesh.positions;
          sum +=
              ((p[b] - p[a]) * (p[c + 2] - p[a + 2]) -
                      (p[c] - p[a]) * (p[b + 2] - p[a + 2]))
                  .abs() /
              2;
        }
        return sum;
      }

      test('ground under a model is lowered, nothing is taken away', () {
        final pressed = pressMesh(
          positions: ground,
          indices: corners,
          transform: identity,
          polygons: [middle],
          floors: [(x, z) => 4],
          minEdge: 0.5,
          maxDepth: 9,
        )!;
        // Seen from above the ground is all there: no hole to look into.
        expect(areaOf(pressed), closeTo(10000, 1));
        var lowered = 0;
        for (var i = 0; i < pressed.positions.length; i += 3) {
          final x = pressed.positions[i], y = pressed.positions[i + 1];
          final z = pressed.positions[i + 2];
          final inside = x > 40 && x < 60 && z > 40 && z < 60;
          final outside = x < 39 || x > 61 || z < 39 || z > 61;
          if (inside) {
            expect(y, closeTo(4, 1e-6), reason: 'at $x, $z');
            lowered++;
          }
          if (outside) expect(y, closeTo(10, 1e-6), reason: 'at $x, $z');
        }
        expect(lowered, greaterThan(4));
      });

      test('ground that is lower already stays as it is', () {
        expect(
          pressMesh(
            positions: ground,
            indices: corners,
            transform: identity,
            polygons: [middle],
            floors: [(x, z) => 25],
          ),
          isNull,
        );
        final beside = Float64List.fromList([200, 0, 300, 0, 300, 100]);
        expect(
          pressMesh(
            positions: ground,
            indices: corners,
            transform: identity,
            polygons: [beside],
            floors: [(x, z) => 0],
          ),
          isNull,
        );
      });

      test('the ground follows the floor, also inside large triangles', () {
        // A pit: the floor drops towards the middle of the square.
        final all = Float64List.fromList([-1, -1, 101, -1, 101, 101, -1, 101]);
        double pit(double x, double z) =>
            9 - 8 * math.max(0, 1 - ((x - 50).abs() + (z - 50).abs()) / 50);
        final pressed = pressMesh(
          positions: ground,
          indices: corners,
          transform: identity,
          polygons: [all],
          floors: [pit],
          maxInsideEdge: 8,
          maxDepth: 8,
        )!;
        var deepest = 10.0;
        for (var i = 0; i < pressed.positions.length; i += 3) {
          final x = pressed.positions[i], y = pressed.positions[i + 1];
          final z = pressed.positions[i + 2];
          expect(y, lessThanOrEqualTo(pit(x, z) + 1e-4));
          deepest = math.min(deepest, y);
        }
        // Two corners alone would have left the middle standing.
        expect(deepest, lessThan(2));
      });

      test('a hole in the outline is left standing', () {
        final outline = Float64List.fromList([
          -1, -1, 101, -1, 101, 101, -1, 101, //
        ]);
        final pressed = pressMesh(
          positions: ground,
          indices: corners,
          transform: identity,
          polygons: [outline],
          holes: [
            [middle],
          ],
          floors: [(x, z) => 4],
          minEdge: 0.5,
          maxDepth: 9,
        )!;
        var kept = 0;
        for (var i = 0; i < pressed.positions.length; i += 3) {
          final x = pressed.positions[i], y = pressed.positions[i + 1];
          final z = pressed.positions[i + 2];
          if (x > 41 && x < 59 && z > 41 && z < 59) {
            expect(y, closeTo(10, 1e-6));
            kept++;
          }
          if (x < 39 || x > 61 || z < 39 || z > 61) expect(y, closeTo(4, 1e-6));
        }
        expect(kept, greaterThan(0));
      });

      test('the ground does not tear where fine and coarse pieces meet', () {
        // Uneven triangles, every one with corners of its own as at the seams
        // of a texture, over a floor with a step.
        final random = math.Random(4);
        const n = 7;
        final corner = [
          for (var j = 0; j <= n; j++)
            for (var i = 0; i <= n; i++)
              [
                100 * (i + (i % n == 0 ? 0 : random.nextDouble() * 0.8)) / n,
                10 + random.nextDouble() * 3,
                100 * (j + (j % n == 0 ? 0 : random.nextDouble() * 0.8)) / n,
              ],
        ];
        final pieces = Float32List.fromList([
          for (var j = 0; j < n; j++)
            for (var i = 0; i < n; i++)
              for (final at in const [0, 1, n + 2, 0, n + 2, n + 1])
                ...corner[j * (n + 1) + i + at],
        ]);
        final pressed = pressMesh(
          positions: pieces,
          transform: identity,
          polygons: [
            Float64List.fromList([22, 18, 81, 30, 70, 77, 30, 66]),
          ],
          floors: [(x, z) => x + z < 95 ? 6 : 1 + z / 50],
          minEdge: 1,
          maxInsideEdge: 7,
          maxDepth: 6,
        )!;
        final p = pressed.positions, corners = pressed.indices;
        expect(corners.length ~/ 3, greaterThan(n * n * 2 * 4));
        // Nowhere does a corner lie on the side of another triangle, seen
        // from above, without being at its height.
        final places = {
          for (final v in corners) (p[v * 3], p[v * 3 + 1], p[v * 3 + 2]),
        };
        var met = 0;
        for (var i = 0; i < corners.length; i += 3) {
          for (final (from, to) in const [(0, 1), (1, 2), (2, 0)]) {
            final a = corners[i + from] * 3, b = corners[i + to] * 3;
            final dx = p[b] - p[a], dz = p[b + 2] - p[a + 2];
            final squared = dx * dx + dz * dz;
            for (final (x, y, z) in places) {
              final t = ((x - p[a]) * dx + (z - p[a + 2]) * dz) / squared;
              if (t < 0.01 || t > 0.99) continue;
              final off = (x - p[a]) * dz - (z - p[a + 2]) * dx;
              if (off.abs() > 1e-4 * squared) continue;
              met++;
              expect(
                y,
                closeTo(p[a + 1] + (p[b + 1] - p[a + 1]) * t, 1e-3),
                reason: 'at $x, $z',
              );
            }
          }
        }
        expect(met, greaterThan(50));
      });

      test('a turned and enlarged mesh is lowered straight down', () {
        // The mesh has z up and is half the size: the transform turns it
        // to y up and doubles it.
        final turned = Float32List.fromList([
          0, 0, 5, 50, 0, 5, 50, -50, 5, 0, -50, 5, //
        ]);
        final toFrame = Float64List(16)
          ..[0] = 2
          ..[6] = -2
          ..[9] = 2
          ..[15] = 1;
        final pressed = pressMesh(
          positions: turned,
          indices: corners,
          transform: toFrame,
          polygons: [
            Float64List.fromList([-1, -1, 101, -1, 101, 101, -1, 101]),
          ],
          floors: [(x, z) => 4],
        )!;
        for (var i = 0; i < pressed.positions.length; i += 3) {
          // Height 4 in the frame is 2 along the mesh's own z.
          expect(pressed.positions[i + 2], closeTo(2, 1e-6));
        }
        // Sideways nothing moved.
        expect(pressed.positions.sublist(0, 2), [0, 0]);
        expect(pressed.positions.sublist(3, 5), [50, 0]);
      });

      test('the other vertex streams grow with the positions', () {
        final pressed = pressMesh(
          positions: ground,
          indices: corners,
          texCoords: Float32List.fromList([0, 0, 1, 0, 1, 1, 0, 1]),
          transform: identity,
          polygons: [middle],
          floors: [(x, z) => 4],
          minEdge: 2,
        )!;
        final vertices = pressed.positions.length ~/ 3;
        expect(vertices, greaterThan(4));
        expect(pressed.texCoords!.length, vertices * 2);
        // A corner made halfway along an edge has the texture of halfway.
        for (var v = 0; v < vertices; v++) {
          expect(
            pressed.texCoords![v * 2],
            closeTo(pressed.positions[v * 3] / 100, 1e-4),
          );
        }
      });
    });

    test('a large triangle is cut along the outline, not dropped whole', () {
      // One triangle of area 5000, with a 20 by 20 hole cut from its middle.
      final positions = Float32List.fromList([0, 0, 0, 100, 0, 0, 0, 0, 100]);
      final uvs = Float32List.fromList([0, 0, 1, 0, 0, 1]);
      final colors = Float32List.fromList([1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1]);
      final hole = Float64List.fromList([20, 20, 40, 20, 40, 40, 20, 40]);
      final cut = cutMesh(
        positions: positions,
        texCoords: uvs,
        colors: colors,
        transform: identity,
        polygons: [hole],
        maxDepth: 7,
      )!;
      // The streams grew together.
      final vertices = cut.positions.length ~/ 3;
      expect(vertices, greaterThan(3));
      expect(cut.texCoords!.length, vertices * 2);
      expect(cut.colors!.length, vertices * 4);
      expect(cut.normals, isNull);

      var area = 0.0;
      for (var t = 0; t < cut.indices.length; t += 3) {
        final a = cut.indices[t],
            b = cut.indices[t + 1],
            c = cut.indices[t + 2];
        final ax = cut.positions[a * 3], az = cut.positions[a * 3 + 2];
        final bx = cut.positions[b * 3], bz = cut.positions[b * 3 + 2];
        final cx = cut.positions[c * 3], cz = cut.positions[c * 3 + 2];
        area += ((bx - ax) * (cz - az) - (cx - ax) * (bz - az)).abs() / 2;
        // Nothing that is left has its middle in the hole.
        final mx = (ax + bx + cx) / 3, mz = (az + bz + cz) / 3;
        expect(mx > 20 && mx < 40 && mz > 20 && mz < 40, isFalse);
      }
      // 5000 less the 400 of the hole, within the fineness of the pieces.
      expect(area, closeTo(4600, 40));

      // New vertices carry values between those of the corners.
      for (var v = 3; v < vertices; v++) {
        final x = cut.positions[v * 3], z = cut.positions[v * 3 + 2];
        expect(cut.texCoords![v * 2], closeTo(x / 100, 1e-5));
        expect(cut.texCoords![v * 2 + 1], closeTo(z / 100, 1e-5));
        expect(
          cut.colors![v * 4] + cut.colors![v * 4 + 1] + cut.colors![v * 4 + 2],
          closeTo(1, 1e-5),
        );
      }

      // With coarser pieces the cut is rougher, but still a cut.
      final rough = cutMesh(
        positions: positions,
        transform: identity,
        polygons: [hole],
        maxDepth: 3,
      )!;
      expect(rough.indices.length, lessThan(cut.indices.length));
    });

    test('a triangle beside a cutout is left alone', () {
      final positions = Float32List.fromList([0, 0, 0, 10, 0, 0, 0, 0, 10]);
      // Its bounds overlap the triangle's, but it touches nothing.
      final beside = Float64List.fromList([7, 7, 12, 7, 12, 12, 7, 12]);
      expect(
        cutMesh(positions: positions, transform: identity, polygons: [beside]),
        isNull,
      );
    });
  });
}
