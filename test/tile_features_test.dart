import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_features.dart';
import 'package:flutter_test/flutter_test.dart';

// ------------------------------------------------------------ file builders

/// Collects the binary buffer of a glTF and the views into it.
class Bin {
  final _bytes = BytesBuilder();
  final views = <Map<String, Object?>>[];

  /// Adds [bytes] as a buffer view and returns its index.
  int add(List<int> bytes) {
    while (_bytes.length % 4 != 0) {
      _bytes.addByte(0);
    }
    views.add({
      'buffer': 0,
      'byteOffset': _bytes.length,
      'byteLength': bytes.length,
    });
    _bytes.add(bytes);
    return views.length - 1;
  }

  Uint8List take() => _bytes.toBytes();
}

List<int> f32(List<double> v) => Float32List.fromList(v).buffer.asUint8List();
List<int> u16(List<int> v) => Uint16List.fromList(v).buffer.asUint8List();
List<int> u32(List<int> v) => Uint32List.fromList(v).buffer.asUint8List();

Uint8List glb(Map<String, Object?> json, Uint8List bin) {
  final text = utf8.encode(jsonEncode(json));
  final jsonPad = (4 - text.length % 4) % 4;
  final binPad = (4 - bin.length % 4) % 4;
  final total = 12 + 8 + text.length + jsonPad + 8 + bin.length + binPad;
  final out = BytesBuilder()
    ..add(u32([0x46546C67, 2, total]))
    ..add(u32([text.length + jsonPad, 0x4E4F534A]))
    ..add(text)
    ..add(List.filled(jsonPad, 0x20))
    ..add(u32([bin.length + binPad, 0x004E4942]))
    ..add(bin)
    ..add(List.filled(binPad, 0));
  return out.toBytes();
}

/// A glTF with one mesh of two triangles (six corners), whose corners carry
/// [ids] under [attribute]; [primitive] and [root] add to the mesh and the
/// document.
Uint8List model({
  required String attribute,
  required List<int> ids,
  Map<String, Object?> primitive = const {},
  Map<String, Object?> Function(Bin bin)? root,
  bool idsAsFloat = false,
}) {
  final bin = Bin();
  final positions = bin.add(f32(List.filled(18, 0)));
  final idView = bin.add(
    idsAsFloat ? f32([for (final i in ids) i + 0.0]) : u16(ids),
  );
  final extra = root?.call(bin) ?? const {};
  return glb({
    'asset': {'version': '2.0'},
    'scene': 0,
    'scenes': [
      {
        'nodes': [0],
      },
    ],
    'nodes': [
      {'mesh': 0},
    ],
    'meshes': [
      {
        'primitives': [
          {
            'attributes': {'POSITION': 0, attribute: 1},
            ...primitive,
          },
        ],
      },
    ],
    'accessors': [
      {
        'bufferView': positions,
        'componentType': 5126,
        'count': 6,
        'type': 'VEC3',
      },
      {
        'bufferView': idView,
        'componentType': idsAsFloat ? 5126 : 5123,
        'count': ids.length,
        'type': 'SCALAR',
      },
    ],
    'bufferViews': bin.views,
    'buffers': [
      {'byteLength': 0},
    ],
    ...extra,
  }, bin.take());
}

Uint8List b3dm(
  Uint8List glb, {
  int batchLength = 0,
  Map<String, Object?>? batch,
  List<int> batchBinary = const [],
}) {
  List<int> padded(List<int> bytes) => [
    ...bytes,
    ...List.filled((8 - bytes.length % 8) % 8, 0x20),
  ];
  final feature = padded(
    utf8.encode(jsonEncode({'BATCH_LENGTH': batchLength})),
  );
  final batchJson = batch == null
      ? <int>[]
      : padded(utf8.encode(jsonEncode(batch)));
  final binary = padded(batchBinary).map((b) => b == 0x20 ? 0 : b).toList();
  final batchBin = batchBinary.isEmpty
      ? <int>[]
      : [...batchBinary, ...List.filled((8 - batchBinary.length % 8) % 8, 0)];
  binary.clear();
  final total =
      28 + feature.length + batchJson.length + batchBin.length + glb.length;
  return (BytesBuilder()
        ..add('b3dm'.codeUnits)
        ..add(
          u32([1, total, feature.length, 0, batchJson.length, batchBin.length]),
        )
        ..add(feature)
        ..add(batchJson)
        ..add(batchBin)
        ..add(glb))
      .toBytes();
}

void main() {
  group('batch table', () {
    test('values listed in the document', () {
      final table = readBatchTable(
        {
          'name': ['Town hall', 'Library', 'School'],
          'height': [12.5, 8, 15],
          'extensions': {'3DTILES_batch_table_hierarchy': {}},
        },
        Uint8List(0),
        3,
      );
      expect(table.count, 3);
      expect(table.row(1), {'name': 'Library', 'height': 8});
      expect(table.row(2)['name'], 'School');
      expect(table.row(3), isEmpty);
      expect(table.row(-1), isEmpty);
      expect(table.className, isNull);
    });

    test('values in the binary body', () {
      final binary = Uint8List.fromList([
        ...u32([100, 200, 300]),
        ...f32([1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, 9.5]),
        ...u16([7, 8, 9]),
      ]);
      final table = readBatchTable(
        {
          'id': {
            'byteOffset': 0,
            'componentType': 'UNSIGNED_INT',
            'type': 'SCALAR',
          },
          'center': {
            'byteOffset': 12,
            'componentType': 'FLOAT',
            'type': 'VEC3',
          },
          'floors': {
            'byteOffset': 48,
            'componentType': 'UNSIGNED_SHORT',
            'type': 'SCALAR',
          },
          // Not something to read: left out.
          'odd': {'byteOffset': 0, 'componentType': 'WORDS', 'type': 'SCALAR'},
          'beyond': {
            'byteOffset': 4000,
            'componentType': 'FLOAT',
            'type': 'SCALAR',
          },
        },
        binary,
        3,
      );
      expect(table.row(0), {
        'id': 100,
        'center': [1.5, 2.5, 3.5],
        'floors': 7,
      });
      expect(table.row(2), {
        'id': 300,
        'center': [7.5, 8.5, 9.5],
        'floors': 9,
      });
    });
  });

  group('batched models', () {
    test('a b3dm brings its batch table', () {
      final tile = b3dm(
        model(attribute: '_BATCHID', ids: [0, 0, 0, 1, 1, 1]),
        batchLength: 2,
        batch: {
          'name': ['North wing', 'South wing'],
          'height': {
            'byteOffset': 0,
            'componentType': 'FLOAT',
            'type': 'SCALAR',
          },
        },
        batchBinary: f32([21, 34]),
      );
      final content = decodeTile(tile).models.single;
      expect(content.batchLength, 2);
      final table = content.batchTable!;
      expect(table.row(1), {'name': 'South wing', 'height': 34});

      final features = readTileFeatures(content.glb, batch: table)!;
      expect(features.vertexCounts, [6]);
      final ids = features.primitives.single!;
      expect(ids.ids, [0, 0, 0, 1, 1, 1]);
      expect(ids.table, 0);
      expect(features.tables.single.row(ids.ids[4])['name'], 'South wing');
    });

    test('a b3dm without a batch table has none', () {
      final content = decodeTile(
        b3dm(model(attribute: '_BATCHID', ids: [0, 0, 0, 0, 0, 0])),
      ).models.single;
      expect(content.batchTable, isNull);
    });

    test('ids stored as floats, and under the old name', () {
      final floats = readTileFeatures(
        model(attribute: '_BATCHID', ids: [2, 2, 2, 5, 5, 5], idsAsFloat: true),
        batch: readBatchTable(const {}, Uint8List(0), 6),
      )!;
      expect(floats.primitives.single!.ids, [2, 2, 2, 5, 5, 5]);
      final old = readTileFeatures(
        model(attribute: 'BATCHID', ids: [1, 1, 1, 1, 1, 1]),
        batch: readBatchTable(const {}, Uint8List(0), 2),
      )!;
      expect(old.primitives.single!.ids, everyElement(1));
    });
  });

  group('glTF with EXT_mesh_features', () {
    Map<String, Object?> featureIds(Map<String, Object?> set) => {
      'extensions': {
        'EXT_mesh_features': {
          'featureIds': [set],
        },
      },
    };

    test('ids from an attribute, with a table and a null id', () {
      final features = readTileFeatures(
        model(
          attribute: '_FEATURE_ID_0',
          ids: [0, 0, 0, 9, 9, 9],
          primitive: featureIds({
            'featureCount': 2,
            'attribute': 0,
            'propertyTable': 0,
            'nullFeatureId': 9,
          }),
          root: (bin) => {
            'extensions': {
              'EXT_structural_metadata': {
                'schema': {
                  'classes': {
                    'wall': {
                      'properties': {
                        'thickness': {
                          'type': 'SCALAR',
                          'componentType': 'FLOAT32',
                        },
                      },
                    },
                  },
                },
                'propertyTables': [
                  {
                    'class': 'wall',
                    'count': 2,
                    'properties': {
                      'thickness': {
                        'values': bin.add(f32([0.24, 0.36])),
                      },
                    },
                  },
                ],
              },
            },
          },
        ),
      )!;
      final ids = features.primitives.single!;
      expect(ids.ids, [0, 0, 0, 9, 9, 9]);
      expect(ids.table, 0);
      expect(ids.nullId, 9);
      final table = features.tables.single;
      expect(table.className, 'wall');
      expect(table.count, 2);
      expect(table.row(1)['thickness'], closeTo(0.36, 1e-6));
    });

    group('values that are not there', () {
      const schema = {
        'classes': {
          'wall': {
            'properties': {
              'height': {
                'type': 'SCALAR',
                'componentType': 'UINT16',
                'normalized': true,
                'noData': 65535,
              },
              'color': {
                'type': 'VEC2',
                'componentType': 'UINT8',
                'noData': [0, 0],
                'default': [7, 8],
              },
              'state': {'type': 'STRING', 'default': 'as built'},
              'owner': {'type': 'STRING'},
            },
          },
        },
      };
      Uint8List walls(Map<String, Object?> description) => model(
        attribute: '_FEATURE_ID_0',
        ids: [0, 0, 0, 1, 1, 1],
        primitive: featureIds({'attribute': 0, 'propertyTable': 0}),
        root: (bin) => {
          'extensions': {
            'EXT_structural_metadata': {
              ...description,
              'propertyTables': [
                {
                  'class': 'wall',
                  'count': 2,
                  'properties': {
                    'height': {
                      'values': bin.add(u16([0, 65535])),
                    },
                    'color': {
                      'values': bin.add([1, 2, 0, 0]),
                    },
                  },
                },
              ],
            },
          },
        },
      );

      void check(TileFeatures features) {
        final table = features.tables.single;
        // Without a value, a property is left out or has its default.
        expect(table.row(0), {
          'height': 0,
          'color': [1, 2],
          'state': 'as built',
        });
        expect(table.row(1), {
          'color': [7, 8],
          'state': 'as built',
        });
      }

      test('are left out, or what the schema says', () {
        final file = walls({'schema': schema});
        expect(schemaUriOf(file), isNull);
        check(readTileFeatures(file)!);
      });

      test('also with the schema in a file of its own', () {
        final file = walls({'schemaUri': 'walls.json'});
        expect(schemaUriOf(file), 'walls.json');
        check(readTileFeatures(file, schema: schema)!);
      });
    });

    test('every kind of property', () {
      final features = readTileFeatures(
        model(
          attribute: '_FEATURE_ID_0',
          ids: [0, 0, 0, 1, 1, 1],
          primitive: featureIds({'attribute': 0, 'propertyTable': 0}),
          root: (bin) {
            final names = utf8.encode('DoorWindöw');
            return {
              'extensions': {
                'EXT_structural_metadata': {
                  'schema': {
                    'enums': {
                      'material': {
                        'values': [
                          {'name': 'wood', 'value': 0},
                          {'name': 'glass', 'value': 3},
                        ],
                      },
                    },
                    'classes': {
                      'element': {
                        'properties': {
                          'name': {'type': 'STRING'},
                          'fireRated': {'type': 'BOOLEAN'},
                          'material': {'type': 'ENUM', 'enumType': 'material'},
                          'size': {'type': 'VEC2', 'componentType': 'FLOAT32'},
                          'level': {'type': 'SCALAR', 'componentType': 'INT8'},
                          'share': {
                            'type': 'SCALAR',
                            'componentType': 'UINT8',
                            'normalized': true,
                          },
                          'scaled': {
                            'type': 'SCALAR',
                            'componentType': 'UINT16',
                            'scale': 0.5,
                            'offset': 10,
                          },
                          'rgb': {
                            'type': 'SCALAR',
                            'componentType': 'UINT8',
                            'array': true,
                            'count': 3,
                          },
                          'tags': {'type': 'STRING', 'array': true},
                          'missing': {
                            'type': 'SCALAR',
                            'componentType': 'FLOAT32',
                          },
                        },
                      },
                    },
                  },
                  'propertyTables': [
                    {
                      'class': 'element',
                      'count': 2,
                      'properties': {
                        'name': {
                          'values': bin.add(names),
                          'stringOffsets': bin.add(u32([0, 4, names.length])),
                        },
                        // Bits, lowest first: door no, window yes.
                        'fireRated': {
                          'values': bin.add([0x02]),
                        },
                        'material': {
                          'values': bin.add(u16([0, 3])),
                        },
                        'size': {
                          'values': bin.add(f32([0.9, 2.1, 1.2, 1.5])),
                        },
                        'level': {
                          'values': bin.add([0xFF, 2]),
                        },
                        'share': {
                          'values': bin.add([255, 51]),
                        },
                        'scaled': {
                          'values': bin.add(u16([4, 100])),
                        },
                        'rgb': {
                          'values': bin.add([1, 2, 3, 4, 5, 6]),
                        },
                        'tags': {
                          'values': bin.add(utf8.encode('abcde')),
                          'stringOffsets': bin.add(u32([0, 1, 3, 5])),
                          // The door has one tag, the window two.
                          'arrayOffsets': bin.add(u32([0, 1, 3])),
                        },
                        'missing': {'values': 999},
                      },
                    },
                  ],
                },
              },
            };
          },
        ),
      )!;
      final table = features.tables.single;
      final door = table.row(0), window = table.row(1);
      expect(door['name'], 'Door');
      expect(window['name'], 'Windöw');
      expect(door['fireRated'], false);
      expect(window['fireRated'], true);
      expect(door['material'], 'wood');
      expect(window['material'], 'glass');
      expect(
        (window['size']! as List).map((v) => (v as num).toStringAsFixed(1)),
        ['1.2', '1.5'],
      );
      expect(door['level'], -1);
      expect(window['level'], 2);
      expect(door['share'], 1);
      expect(window['share'], closeTo(0.2, 1e-9));
      expect(door['scaled'], 12);
      expect(window['scaled'], 60);
      expect(door['rgb'], [1, 2, 3]);
      expect(window['rgb'], [4, 5, 6]);
      expect(door['tags'], ['a']);
      expect(window['tags'], ['bc', 'de']);
      // A column that cannot be read is left out, the others stay.
      expect(door.containsKey('missing'), isFalse);
    });

    test('ids without properties, and corners that are features', () {
      final plain = readTileFeatures(
        model(
          attribute: '_FEATURE_ID_2',
          ids: [4, 4, 4, 4, 4, 4],
          primitive: featureIds({'attribute': 2}),
        ),
      )!;
      expect(plain.primitives.single!.ids, everyElement(4));
      expect(plain.primitives.single!.table, isNull);
      expect(plain.tables, isEmpty);

      final implicit = readTileFeatures(
        model(
          attribute: '_UNUSED',
          ids: [0, 0, 0, 0, 0, 0],
          primitive: featureIds({'featureCount': 6}),
        ),
      )!;
      expect(implicit.primitives.single!.ids, [0, 1, 2, 3, 4, 5]);
    });

    test('a model that tells no features apart', () {
      expect(
        readTileFeatures(model(attribute: '_OTHER', ids: [0, 0, 0, 0, 0, 0])),
        isNull,
      );
      // Ids read from a texture are not corners' ids.
      expect(
        readTileFeatures(
          model(
            attribute: '_FEATURE_ID_0',
            ids: [0, 0, 0, 0, 0, 0],
            primitive: featureIds({
              'texture': {'index': 0},
            }),
          ),
        ),
        isNull,
      );
      // Not as many ids as corners: not this mesh's ids.
      expect(
        readTileFeatures(
          model(
            attribute: '_FEATURE_ID_0',
            ids: [0, 0, 0],
            primitive: featureIds({'attribute': 0}),
          ),
        ),
        isNull,
      );
      expect(readTileFeatures(Uint8List(8)), isNull);
    });
  });

  test('meshes are counted the way the file lists them', () {
    final bin = Bin();
    final positions = bin.add(f32(List.filled(18, 0)));
    final more = bin.add(f32(List.filled(9, 0)));
    final ids = bin.add(u16([3, 3, 3]));
    final features = readTileFeatures(
      glb({
        'asset': {'version': '2.0'},
        'scenes': [
          {
            'nodes': [2, 0],
          },
        ],
        'nodes': [
          {'mesh': 0},
          {'mesh': 1},
          {
            'children': [1],
          },
          // Not part of the scene.
          {'mesh': 1},
        ],
        'meshes': [
          {
            'primitives': [
              {
                'attributes': {'POSITION': 0},
              },
            ],
          },
          {
            'primitives': [
              {
                'attributes': {'POSITION': 1},
              },
              {
                'attributes': {'POSITION': 1, '_FEATURE_ID_0': 2},
                'extensions': {
                  'EXT_mesh_features': {
                    'featureIds': [
                      {'attribute': 0},
                    ],
                  },
                },
              },
            ],
          },
        ],
        'accessors': [
          {
            'bufferView': positions,
            'componentType': 5126,
            'count': 6,
            'type': 'VEC3',
          },
          {
            'bufferView': more,
            'componentType': 5126,
            'count': 3,
            'type': 'VEC3',
          },
          {
            'bufferView': ids,
            'componentType': 5123,
            'count': 3,
            'type': 'SCALAR',
          },
        ],
        'bufferViews': bin.views,
        'buffers': [
          {'byteLength': 0},
        ],
      }, bin.take()),
    )!;
    // Node 2, its child with two meshes, then node 0.
    expect(features.vertexCounts, [3, 3, 6]);
    expect(features.primitives[0], isNull);
    expect(features.primitives[1]!.ids, [3, 3, 3]);
    expect(features.primitives[2], isNull);
  });

  group('hit testing', () {
    test('the ray through a point of the screen', () {
      final viewport = MapViewport(
        const MapCamera(
          center: LatLng(48, 11),
          zoom: 15,
          pitch: 50,
          bearing: 30,
        ),
        const Size(800, 600),
        projection: MapProjection.mercator,
      );
      // Through the middle it is the line of sight.
      final middle = viewport.rayThrough(const Offset(400, 300));
      expect(middle.x, viewport.eyeX);
      expect(middle.dx, closeTo(viewport.viewX, 1e-12));
      expect(middle.dy, closeTo(viewport.viewY, 1e-12));
      expect(middle.dz, closeTo(viewport.viewZ, 1e-12));
      // Through any point it meets the ground where the map says that
      // point of the screen is.
      for (final point in const [Offset(120, 80), Offset(700, 520)]) {
        final ray = viewport.rayThrough(point);
        final ground = viewport.screenToScene(point)!;
        final t = -ray.y / ray.dy;
        expect(ray.x + ray.dx * t, closeTo(ground.x, 1e-6));
        expect(ray.z + ray.dz * t, closeTo(ground.z, 1e-6));
        final place = viewport.sceneToLatLng(ground.x, ground.z);
        final same = viewport.screenToLatLng(point)!;
        expect(place.latitude, closeTo(same.latitude, 1e-12));
        expect(place.longitude, closeTo(same.longitude, 1e-12));
      }
    });

    test('a controller without a map hits nothing', () {
      final controller = MapController();
      addTearDown(controller.dispose);
      expect(controller.hitTest(const Offset(10, 10)), isNull);
    });

    test('a layer with a tap callback keeps the features', () {
      const plain = Tiles3DLayer(url: 'https://example.com/tileset.json');
      expect(plain.keepsFeatures, isFalse);
      final tapped = Tiles3DLayer(
        url: 'https://example.com/tileset.json',
        onTap: (_) {},
      );
      expect(tapped.keepsFeatures, isTrue);
      const asked = Tiles3DLayer(
        url: 'https://example.com/tileset.json',
        features: true,
      );
      expect(asked.keepsFeatures, isTrue);
      final refused = Tiles3DLayer(
        url: 'https://example.com/tileset.json',
        onTap: (_) {},
        features: false,
      );
      expect(refused.keepsFeatures, isFalse);
    });

    test('a hit says what it is', () {
      const layer = Tiles3DLayer(url: 'https://example.com/tileset.json');
      final hit = Tiles3DHit(
        layer: layer,
        position: const LatLng(48.1, 11.5),
        altitude: 523.4,
        distance: 80,
        content: Uri.parse('https://example.com/a.b3dm'),
        featureId: 7,
        properties: const {'name': 'Door'},
      );
      expect(hit.layer, same(layer));
      expect('$hit', contains('feature 7'));
      expect('$hit', contains('Door'));
    });
  });
}
