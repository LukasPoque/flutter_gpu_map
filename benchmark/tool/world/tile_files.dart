import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'surface.dart';

typedef SurfaceAt = Surface Function(double x, double y);

/// A square of ground: its south-west corner and its side in meters.
typedef Square = ({double x, double y, double size});

/// The column-major matrix from meters east, north and up of a place to
/// Earth-centered coordinates.
List<double> eastNorthUp(double lat, double lng, {double height = 0}) {
  final p = lat * math.pi / 180, l = lng * math.pi / 180;
  const a = 6378137.0, e2 = 6.69437999014e-3;
  final n = a / math.sqrt(1 - e2 * math.sin(p) * math.sin(p));
  return [
    -math.sin(l), math.cos(l), 0, 0, //
    -math.sin(p) * math.cos(l), -math.sin(p) * math.sin(l), math.cos(p), 0,
    math.cos(p) * math.cos(l), math.cos(p) * math.sin(l), math.sin(p), 0,
    (n + height) * math.cos(p) * math.cos(l),
    (n + height) * math.cos(p) * math.sin(l),
    (n * (1 - e2) + height) * math.sin(p),
    1,
  ];
}

/// Pictures that take as long to read as photographs do: a few of them do
/// for all tiles, whose corners have the colors.
final List<Uint8List> _photos = [
  for (var seed = 0; seed < 8; seed++) _photo(seed),
];

Uint8List _photo(int seed) {
  const size = 512;
  final random = math.Random(seed);
  // Noise of three sizes.
  final noise = [
    for (final cells in [16, 64, 256])
      (cells, [for (var i = 0; i < cells * cells; i++) random.nextDouble()]),
  ];
  final image = img.Image(width: size, height: size);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      var light = 0.62;
      for (final (cells, values) in noise) {
        light += 0.13 * values[(y * cells ~/ size) * cells + x * cells ~/ size];
      }
      final v = (light * 255).round().clamp(0, 255);
      image.setPixelRgb(x, y, v, v, v);
    }
  }
  return img.encodeJpg(image, quality: 82);
}

Uint8List _glb(Map<String, Object?> json, Uint8List binary) {
  var text = utf8.encode(jsonEncode(json));
  text = Uint8List.fromList([
    ...text,
    ...List.filled((4 - text.length % 4) % 4, 0x20),
  ]);
  final padding = (4 - binary.length % 4) % 4;
  final total = 28 + text.length + binary.length + padding;
  final head = ByteData(20)
    ..setUint32(0, 0x46546C67, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, total, Endian.little)
    ..setUint32(12, text.length, Endian.little)
    ..setUint32(16, 0x4E4F534A, Endian.little);
  final middle = ByteData(8)
    ..setUint32(0, binary.length + padding, Endian.little)
    ..setUint32(4, 0x004E4942, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(head.buffer.asUint8List())
        ..add(text)
        ..add(middle.buffer.asUint8List())
        ..add(binary)
        ..add(Uint8List(padding)))
      .takeBytes();
}

/// A piece of a surveyed mesh with a photograph on it, as the tiles of a city
/// model are: 3,200 triangles and a picture of 512 by 512 pixels.
Uint8List meshTile(Square at, SurfaceAt surface, int seed) {
  const cells = 40, side = cells + 1, count = side * side;
  final positions = Float32List(count * 3);
  final places = Float32List(count * 2);
  final colors = Uint8List(count * 4);
  var low = double.infinity, high = double.negativeInfinity;
  for (var j = 0; j < side; j++) {
    for (var i = 0; i < side; i++) {
      final x = at.x + at.size * i / cells, y = at.y + at.size * j / cells;
      final s = surface(x, y);
      final v = j * side + i;
      // Y is up in a glTF file, and north is -z.
      positions[v * 3] = x;
      positions[v * 3 + 1] = s.height;
      positions[v * 3 + 2] = -y;
      low = math.min(low, s.height);
      high = math.max(high, s.height);
      places[v * 2] = i / cells;
      places[v * 2 + 1] = 1 - j / cells;
      colors
        ..[v * 4] = s.red
        ..[v * 4 + 1] = s.green
        ..[v * 4 + 2] = s.blue
        ..[v * 4 + 3] = 255;
    }
  }
  final indices = Uint16List(cells * cells * 6);
  var n = 0;
  for (var j = 0; j < cells; j++) {
    for (var i = 0; i < cells; i++) {
      final a = j * side + i, b = a + 1, c = a + side, d = c + 1;
      for (final v in [a, b, c, b, d, c]) {
        indices[n++] = v;
      }
    }
  }
  final photo = _photos[seed % _photos.length];
  final parts = [
    Uint8List.sublistView(positions),
    Uint8List.sublistView(places),
    colors,
    Uint8List.sublistView(indices),
    photo,
  ];
  final views = <Map<String, Object?>>[];
  final binary = BytesBuilder(copy: false);
  for (final (i, part) in parts.indexed) {
    views.add({
      'buffer': 0,
      'byteOffset': binary.length,
      'byteLength': part.length,
      if (i < 3) 'target': 34962,
      if (i == 3) 'target': 34963,
    });
    binary.add(part);
  }
  return _glb({
    'asset': {'version': '2.0', 'copyright': 'Made up'},
    'extensionsUsed': ['KHR_materials_unlit'],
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
            'attributes': {'POSITION': 0, 'TEXCOORD_0': 1, 'COLOR_0': 2},
            'indices': 3,
            'material': 0,
          },
        ],
      },
    ],
    'materials': [
      {
        'pbrMetallicRoughness': {
          'baseColorTexture': {'index': 0},
          'metallicFactor': 0,
        },
        'extensions': {'KHR_materials_unlit': <String, Object?>{}},
      },
    ],
    'textures': [
      {'source': 0, 'sampler': 0},
    ],
    'samplers': [
      {'magFilter': 9729, 'minFilter': 9987, 'wrapS': 33071, 'wrapT': 33071},
    ],
    'images': [
      {'bufferView': 4, 'mimeType': 'image/jpeg'},
    ],
    'accessors': [
      {
        'bufferView': 0,
        'componentType': 5126,
        'type': 'VEC3',
        'count': count,
        'min': [at.x, low, -at.y - at.size],
        'max': [at.x + at.size, high, -at.y],
      },
      {'bufferView': 1, 'componentType': 5126, 'type': 'VEC2', 'count': count},
      {
        'bufferView': 2,
        'componentType': 5121,
        'normalized': true,
        'type': 'VEC4',
        'count': count,
      },
      {
        'bufferView': 3,
        'componentType': 5123,
        'type': 'SCALAR',
        'count': indices.length,
      },
    ],
    'bufferViews': views,
    'buffers': [
      {'byteLength': binary.length},
    ],
  }, binary.takeBytes());
}

/// Calls [take] for [count] places on the surface in [at], on its walls too.
void _scatter(
  Square at,
  SurfaceAt surface,
  int count,
  int seed,
  void Function(int i, double x, double y, double z, bool wall, Surface s) take,
) {
  final random = math.Random(seed);
  for (var i = 0; i < count; i++) {
    final x = at.x + at.size * random.nextDouble();
    final y = at.y + at.size * random.nextDouble();
    final s = surface(x, y);
    var low = s.height, high = s.height;
    for (final other in [surface(x + 0.4, y), surface(x, y + 0.4)]) {
      low = math.min(low, other.height);
      high = math.max(high, other.height);
    }
    final wall = high - low > 1;
    take(
      i,
      x,
      y,
      wall ? low + (high - low) * random.nextDouble() : s.height,
      wall,
      s,
    );
  }
}

int _shade(int color, int i) => (color + (i * 7919) % 31 - 15).clamp(0, 255);

/// A part of a point cloud (`.pnts`).
Uint8List pointsTile(Square at, SurfaceAt surface, int count, int seed) {
  final positions = Float32List(count * 3);
  final colors = Uint8List(count * 3);
  _scatter(at, surface, count, seed, (i, x, y, z, wall, s) {
    positions
      ..[i * 3] = x
      ..[i * 3 + 1] = y
      ..[i * 3 + 2] = z;
    colors
      ..[i * 3] = _shade(s.red, i)
      ..[i * 3 + 1] = _shade(s.green, i)
      ..[i * 3 + 2] = _shade(s.blue, i);
  });
  var table = utf8.encode(
    jsonEncode({
      'POINTS_LENGTH': count,
      'POSITION': {'byteOffset': 0},
      'RGB': {'byteOffset': count * 12},
    }),
  );
  table = Uint8List.fromList([
    ...table,
    ...List.filled((8 - (28 + table.length) % 8) % 8, 0x20),
  ]);
  final binary = count * 15 + (8 - count * 15 % 8) % 8;
  final head = ByteData(28)
    ..setUint32(0, 0x73746e70, Endian.little)
    ..setUint32(4, 1, Endian.little)
    ..setUint32(8, 28 + table.length + binary, Endian.little)
    ..setUint32(12, table.length, Endian.little)
    ..setUint32(16, binary, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(head.buffer.asUint8List())
        ..add(table)
        ..add(Uint8List.sublistView(positions))
        ..add(colors)
        ..add(Uint8List(binary - count * 15)))
      .takeBytes();
}

/// A part of a scan of Gaussian splats, compressed as SPZ in a glTF file, the
/// way Cesium ion writes them.
Uint8List splatsTile(Square at, SurfaceAt surface, int count, int seed) {
  final data = Uint8List(16 + count * 20);
  final view = ByteData.sublistView(data)
    ..setUint32(0, 0x5053474e, Endian.little)
    ..setUint32(4, 3, Endian.little)
    ..setUint32(8, count, Endian.little)
    ..setUint8(13, 12);
  final alphas = 16 + count * 9, colors = alphas + count;
  final scales = colors + count * 3, turns = scales + count * 3;
  int byte(double v) => v.round().clamp(0, 255);
  int color(int c) =>
      byte(((c / 255 - 0.5) / 0.28209479177387814 * 0.15 + 0.5) * 255);
  int scale(double meters) => byte((math.log(meters) + 10) * 16);
  // About a dozen over each other everywhere, as in a scan.
  final wide = 1.1 * at.size / math.sqrt(count);
  var low = double.infinity, high = double.negativeInfinity;
  _scatter(at, surface, count, seed, (i, x, y, z, wall, s) {
    low = math.min(low, z);
    high = math.max(high, z);
    for (final (axis, value) in [x, z, -y].indexed) {
      final fixed = (value * 4096).round() & 0xffffff;
      final to = 16 + (i * 3 + axis) * 3;
      data[to] = fixed & 255;
      data[to + 1] = fixed >> 8 & 255;
      data[to + 2] = fixed >> 16;
    }
    data[alphas + i] = 120 + i * 31 % 130;
    data[colors + i * 3] = color(_shade(s.red, i));
    data[colors + i * 3 + 1] = color(_shade(s.green, i));
    data[colors + i * 3 + 2] = color(_shade(s.blue, i));
    data[scales + i * 3] = scale(wide);
    data[scales + i * 3 + 1] = scale(wall ? wide : wide * 0.25);
    data[scales + i * 3 + 2] = scale(wide * (0.6 + (i % 5) * 0.1));
    // Not turned: w is the largest part, the others are zero.
    view.setUint32(turns + i * 4, 0xC0000000, Endian.little);
  });
  final spz = Uint8List.fromList(gzip.encode(data));
  const extension = 'KHR_gaussian_splatting';
  const compression = 'KHR_gaussian_splatting_compression_spz_2';
  return _glb({
    'asset': {'version': '2.0', 'copyright': 'Made up'},
    'extensionsUsed': [extension, compression],
    'extensionsRequired': [extension, compression],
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
            'mode': 0,
            'attributes': {'POSITION': 0},
            'extensions': {
              extension: {
                'kernel': 'ellipse',
                'colorSpace': 'srgb_rec709_display',
                'extensions': {
                  compression: {'bufferView': 0},
                },
              },
            },
          },
        ],
      },
    ],
    'accessors': [
      {
        'componentType': 5126,
        'type': 'VEC3',
        'count': count,
        'min': [at.x, low, -at.y - at.size],
        'max': [at.x + at.size, high, -at.y],
      },
    ],
    'bufferViews': [
      {'buffer': 0, 'byteOffset': 0, 'byteLength': spz.length},
    ],
    'buffers': [
      {'byteLength': spz.length},
    ],
  }, spz);
}
