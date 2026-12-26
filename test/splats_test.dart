import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/render/model_renderer.dart';
import 'package:flutter_gpu_map/src/splats/gltf_splats.dart';
import 'package:flutter_gpu_map/src/splats/packed_splats.dart';
import 'package:flutter_gpu_map/src/splats/splat_files.dart';
import 'package:flutter_gpu_map/src/splats/splat_hit.dart';
import 'package:flutter_gpu_map/src/splats/splat_placement.dart';
import 'package:flutter_gpu_map/src/splats/splat_set.dart';
import 'package:flutter_gpu_map/src/splats/splat_sorter.dart';
import 'package:flutter_gpu_map/src/splats/splat_sorter_io.dart';
import 'package:flutter_gpu_map/src/splats/spz.dart';
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_gpu_map/src/tiles3d/tiles3d_renderer.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_scene/scene.dart' show Node, SplatColorSpace, SplatData;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'renderer_loading_test.dart' show LoadingHost;

const _munich = LatLng(48.137, 11.575);

/// One splat to write into a file.
class _Splat {
  const _Splat(
    this.position, {
    this.scale = const [1, 1, 1],
    this.rotation = const [0, 0, 0, 1],
    this.opacity = 1,
    this.color = const [0.5, 0.5, 0.5],
    this.harmonics = const [],
  });

  final List<double> position, scale, color, harmonics;

  /// `x, y, z, w`.
  final List<double> rotation;
  final double opacity;
}

int _byte(double value) => value.round().clamp(0, 255);

/// The unpacked bytes of an SPZ file, written from its description.
Uint8List _spz(
  List<_Splat> splats, {
  int version = 3,
  int degree = 0,
  int fractionalBits = 12,
}) {
  final out = BytesBuilder();
  final header = ByteData(16)
    ..setUint32(0, 0x5053474e, Endian.little)
    ..setUint32(4, version, Endian.little)
    ..setUint32(8, splats.length, Endian.little)
    ..setUint8(12, degree)
    ..setUint8(13, fractionalBits);
  out.add(header.buffer.asUint8List());
  for (final splat in splats) {
    for (final value in splat.position) {
      if (version == 1) {
        out.add(
          (ByteData(
            2,
          )..setUint16(0, _half(value), Endian.little)).buffer.asUint8List(),
        );
      } else {
        final fixed = (value * (1 << fractionalBits)).round() & 0xffffff;
        out.add([fixed & 255, fixed >> 8 & 255, fixed >> 16]);
      }
    }
  }
  for (final splat in splats) {
    out.addByte(_byte(splat.opacity * 255));
  }
  for (final splat in splats) {
    out.add([
      for (final c in splat.color)
        _byte(((c - 0.5) / 0.28209479177387814 * 0.15 + 0.5) * 255),
    ]);
  }
  for (final splat in splats) {
    out.add([for (final s in splat.scale) _byte((math.log(s) + 10) * 16)]);
  }
  for (final splat in splats) {
    final q = splat.rotation;
    if (version < 3) {
      final sign = q[3] < 0 ? -1 : 1;
      out.add([for (var i = 0; i < 3; i++) _byte(q[i] * sign * 127.5 + 127.5)]);
      continue;
    }
    var largest = 0;
    for (var i = 1; i < 4; i++) {
      if (q[i].abs() > q[largest].abs()) largest = i;
    }
    var packed = largest;
    for (var i = 0; i < 4; i++) {
      if (i == largest) continue;
      final negative = (q[i] < 0) != (q[largest] < 0);
      final size = (q[i].abs() / math.sqrt1_2 * 511).round();
      packed = packed * 1024 + (negative ? 512 : 0) + size;
    }
    out.add(
      (ByteData(4)..setUint32(0, packed, Endian.little)).buffer.asUint8List(),
    );
  }
  for (final splat in splats) {
    out.add([
      for (var i = 0; i < SplatData.shRestCoeffCount(degree) * 3; i++)
        _byte(
          (i < splat.harmonics.length ? splat.harmonics[i] : 0) * 128 + 128,
        ),
    ]);
  }
  return out.toBytes();
}

int _half(double value) {
  if (value == 0) return 0;
  final sign = value < 0 ? 0x8000 : 0;
  final exponent = (math.log(value.abs()) / math.ln2).floor();
  final mantissa = ((value.abs() / math.pow(2, exponent) - 1) * 1024).round();
  return sign | (exponent + 15) << 10 | mantissa;
}

Uint8List _packed(Uint8List data) => Uint8List.fromList(gzip.encode(data));

List<int> _floats(Iterable<double> values) =>
    Float32List.fromList(values.toList()).buffer.asUint8List();

Uint8List _glb(Map<String, Object?> json, List<int> binary) {
  final text = utf8.encode(jsonEncode(json)).toList();
  while (text.length % 4 != 0) {
    text.add(0x20);
  }
  final padded = [...binary];
  while (padded.length % 4 != 0) {
    padded.add(0);
  }
  final out = ByteData(20)
    ..setUint32(0, 0x46546C67, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, 28 + text.length + padded.length, Endian.little)
    ..setUint32(12, text.length, Endian.little)
    ..setUint32(16, 0x4E4F534A, Endian.little);
  final second = ByteData(8)
    ..setUint32(0, padded.length, Endian.little)
    ..setUint32(4, 0x004E4942, Endian.little);
  return Uint8List.fromList([
    ...out.buffer.asUint8List(),
    ...text,
    ...second.buffer.asUint8List(),
    ...padded,
  ]);
}

/// The document of a glTF file whose one mesh is an SPZ file of [length]
/// bytes; with a triangle beside it when [triangle].
Map<String, Object?> _spzDocument(
  int length, {
  Map<String, Object?> node = const {},
  bool triangle = false,
  String colorSpace = 'srgb_rec709_display',
  String? uri,
}) => {
  'asset': {'version': '2.0', 'copyright': 'Someone'},
  'extensionsUsed': [
    'KHR_gaussian_splatting',
    'KHR_gaussian_splatting_compression_spz_2',
  ],
  'extensionsRequired': [
    'KHR_gaussian_splatting',
    'KHR_gaussian_splatting_compression_spz_2',
  ],
  'buffers': [
    {'byteLength': length + 36, 'uri': ?uri},
  ],
  'bufferViews': [
    {'buffer': 0, 'byteOffset': 36, 'byteLength': length},
    {'buffer': 0, 'byteLength': 36},
  ],
  'accessors': [
    {'componentType': 5126, 'type': 'VEC3', 'count': 1},
    {
      'bufferView': 1,
      'componentType': 5126,
      'type': 'VEC3',
      'count': 3,
      'min': [0, 0, 0],
      'max': [1, 1, 0],
    },
  ],
  'meshes': [
    {
      'primitives': [
        {
          'mode': 0,
          'attributes': {'POSITION': 0},
          'extensions': {
            'KHR_gaussian_splatting': {
              'kernel': 'ellipse',
              'colorSpace': colorSpace,
              'extensions': {
                'KHR_gaussian_splatting_compression_spz_2': {'bufferView': 0},
              },
            },
          },
        },
        if (triangle)
          {
            'attributes': {'POSITION': 1},
          },
      ],
    },
  ],
  'nodes': [
    {'mesh': 0, ...node},
  ],
  'scenes': [
    {
      'nodes': [0],
    },
  ],
  'scene': 0,
};

List<int> _binary(Uint8List spz) => [
  ..._floats([0, 0, 0, 1, 0, 0, 0, 1, 0]),
  ...spz,
];

Uint8List _splatGlb(
  List<_Splat> splats, {
  bool triangle = false,
  Map<String, Object?> node = const {},
  String colorSpace = 'srgb_rec709_display',
  int degree = 0,
}) {
  final spz = _packed(_spz(splats, degree: degree));
  return _glb(
    _spzDocument(
      spz.length,
      triangle: triangle,
      node: node,
      colorSpace: colorSpace,
    ),
    _binary(spz),
  );
}

/// A tile file with a level field of splats, [half] meters to all sides of a
/// place [east] of the middle of its tile and [height] above it.
Uint8List splatField({double height = 2, double half = 5, double east = 0}) =>
    _splatGlb([
      for (var x = -half; x <= half; x += 0.25)
        for (var z = -half; z <= half; z += 0.25)
          _Splat([x + east, height, z], scale: const [0.2, 0.2, 0.2]),
    ]);

/// The ways of a training PLY and of a `.splat` file to write [splats].
Uint8List _ply(List<_Splat> splats) => Uint8List.fromList([
  ...ascii.encode(
    'ply\nformat binary_little_endian 1.0\nelement vertex ${splats.length}\n'
    '${[for (final name in 'x y z f_dc_0 f_dc_1 f_dc_2 opacity scale_0 scale_1 '
        'scale_2 rot_0 rot_1 rot_2 rot_3'.split(' ')) 'property float $name\n'].join()}end_header\n',
  ),
  for (final s in splats)
    ..._floats([
      ...s.position,
      for (final c in s.color) (c - 0.5) / 0.28209479177387814,
      math.log(s.opacity / (1 - s.opacity)),
      for (final v in s.scale) math.log(v),
      s.rotation[3],
      ...s.rotation.take(3),
    ]),
]);

Uint8List _raw(List<_Splat> splats) => Uint8List.fromList([
  for (final s in splats) ...[
    ..._floats([...s.position, ...s.scale]),
    for (final c in s.color) _byte(c * 255),
    _byte(s.opacity * 255),
    _byte(s.rotation[3] * 128 + 128),
    for (final v in s.rotation.take(3)) _byte(v * 128 + 128),
  ],
]);

void _expectNear(Iterable<double> actual, List<double> expected, double e) {
  final values = actual.toList();
  expect(values, hasLength(expected.length));
  for (var i = 0; i < expected.length; i++) {
    expect(values[i], closeTo(expected[i], e), reason: '$i of $values');
  }
}

/// The covariance of splat [i]: its shape, whatever its turn is written as.
List<double> _covariance(SplatData d, int i) {
  final x = d.rotations[i * 4], y = d.rotations[i * 4 + 1];
  final z = d.rotations[i * 4 + 2], w = d.rotations[i * 4 + 3];
  final r = [
    [1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
    [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
    [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)],
  ];
  return [
    for (var a = 0; a < 3; a++)
      for (var b = 0; b < 3; b++)
        [
          for (var k = 0; k < 3; k++)
            r[a][k] * r[b][k] * math.pow(d.scales[i * 3 + k], 2),
        ].fold(0, (sum, v) => sum + v),
  ];
}

/// m · c · mᵀ of the upper three rows and columns of [m] (by columns).
List<double> _through(List<double> m, List<double> c) => [
  for (var a = 0; a < 3; a++)
    for (var b = 0; b < 3; b++)
      [
        for (var i = 0; i < 3; i++)
          for (var j = 0; j < 3; j++)
            m[i * 4 + a] * c[i * 3 + j] * m[j * 4 + b],
      ].fold(0, (sum, v) => sum + v),
];

SplatData _set(List<_Splat> splats, {int degree = 0}) {
  final data = SplatData.zeroed(splats.length, shDegree: degree);
  final size = SplatData.shRestCoeffCount(degree) * 3;
  for (final (i, s) in splats.indexed) {
    data.positions.setAll(i * 3, s.position);
    data.scales.setAll(i * 3, s.scale);
    data.rotations.setAll(i * 4, s.rotation);
    data.colors.setAll(i * 3, s.color);
    data.opacities[i] = s.opacity;
    if (degree > 0) data.sh!.setAll(i * size, s.harmonics.take(size));
  }
  return data;
}

const _half2 = math.sqrt1_2;

void main() {
  group('SPZ files', () {
    const splats = [
      _Splat(
        [1.5, -2.25, 100],
        scale: [0.5, 1, 2],
        rotation: [0.5, -0.5, 0.5, 0.5],
        opacity: 0.6,
        color: [0.2, 0.5, 0.9],
      ),
      _Splat([-3, 4, -5], rotation: [0, 0, _half2, _half2]),
    ];

    for (final version in [1, 2, 3]) {
      test('of version $version are read', () async {
        final data = await decodeSpz(_packed(_spz(splats, version: version)));
        expect(data.count, 2);
        _expectNear(data.positions, [
          1.5, -2.25, 100, -3, 4, -5, //
        ], version == 1 ? 0.1 : 1e-3);
        _expectNear(data.scales, [0.5, 1, 2, 1, 1, 1], 0.07);
        _expectNear(data.opacities, [0.6, 1], 1 / 255);
        _expectNear(data.colors.take(3), [0.2, 0.5, 0.9], 0.01);
        _expectNear(data.rotations, [
          0.5, -0.5, 0.5, 0.5, 0, 0, _half2, _half2, //
        ], 0.01);
        expect(data.shDegree, 0);
        expect(data.sh, isNull);
      });
    }

    test('name the largest part of a turn, with its sign', () async {
      for (final turn in const [
        [0.9, 0.1, -0.3, 0.3],
        [-0.1, -0.9, 0.3, 0.3],
        [0.3, 0.1, -0.9, -0.3],
        [0.3, -0.3, 0.1, 0.9],
      ]) {
        final data = parseSpz(
          _spz([
            _Splat(const [0, 0, 0], rotation: turn),
          ]),
        );
        var dot = 0.0;
        for (var i = 0; i < 4; i++) {
          dot += data.rotations[i] * turn[i];
        }
        expect(dot.abs(), closeTo(1, 0.01), reason: '$turn');
      }
    });

    test('keep the view-dependent color up to degree 2', () {
      final harmonics = [for (var i = 0; i < 45; i++) (i - 22) / 32];
      final bytes = _spz([
        _Splat(const [0, 0, 0], harmonics: harmonics),
      ], degree: 3);
      final data = parseSpz(bytes);
      expect(data.shDegree, 2);
      _expectNear(data.sh!, harmonics.take(24).toList(), 0.005);
      final less = parseSpz(bytes, maxShDegree: 1);
      expect(less.shDegree, 1);
      _expectNear(less.sh!, harmonics.take(9).toList(), 0.005);
      expect(parseSpz(bytes, maxShDegree: 0).sh, isNull);
    });

    test('leave out splats that cannot be seen', () {
      final data = parseSpz(
        _spz(const [
          _Splat([1, 0, 0], opacity: 0),
          _Splat([2, 0, 0]),
        ]),
      );
      expect(data.count, 1);
      expect(data.positions, [2, 0, 0]);
      expect(parseSpz(_spz(const [])).count, 0);
    });

    test('that are broken are refused', () async {
      final good = _spz(splats);
      Matcher says(String text) => throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains(text),
        ),
      );
      await expectLater(decodeSpz(good), says('version 4'));
      await expectLater(decodeSpz(Uint8List(0)), says('Not an SPZ'));
      await expectLater(
        decodeSpz(Uint8List.fromList([0x1f, 0x8b, 1, 2, 3])),
        says('unpacked'),
      );
      await expectLater(
        decodeSpz(_packed(Uint8List.fromList(List.filled(40, 7)))),
        says('Not an SPZ'),
      );
      expect(
        () => parseSpz(Uint8List.sublistView(good, 0, good.length - 1)),
        says('too early'),
      );
      Uint8List changed(int at, int value) =>
          Uint8List.fromList(good)..[at] = value;
      expect(() => parseSpz(changed(4, 9)), says('version 9'));
      expect(() => parseSpz(changed(11, 255)), says('Too many'));
      expect(() => parseSpz(changed(12, 4)), says('4 degrees'));
      expect(() => parseSpz(changed(13, 60)), says('broken'));
    });
  });

  group('putting splats in place', () {
    const splat = _Splat(
      [1, 2, 3],
      scale: [0.2, 0.5, 1],
      rotation: [0.1, 0.7, -0.1, 0.7],
    );
    const matrices = {
      'a turn and a size': [0, 2, 0, 0, -2, 0, 0, 0, 0, 0, 2, 0, 5, 6, 7, 1],
      'a mirror': [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1, 0, 0, 0, 0, 1],
      'a stretch': [3, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0.5, 0, 0, 0, 0, 1],
      'a shear': [1, 0, 0, 0, 1, 1, 0, 0, 0, 0.5, -1, 0, 1, 0, 0, 1],
    };
    matrices.forEach((name, numbers) {
      test('follows $name', () {
        final m = [for (final v in numbers) v.toDouble()];
        final data = _set([splat]);
        // The turn is of length 1.
        final n = math.sqrt(
          data.rotations.fold<double>(0, (sum, v) => sum + v * v),
        );
        for (var i = 0; i < 4; i++) {
          data.rotations[i] /= n;
        }
        final before = _covariance(data, 0);
        placeSplats(data, Float64List.fromList(m));
        _expectNear(data.positions, [
          for (var r = 0; r < 3; r++)
            m[r] * 1 + m[4 + r] * 2 + m[8 + r] * 3 + m[12 + r],
        ], 1e-5);
        _expectNear(_covariance(data, 0), _through(m, before), 1e-4);
      });
    });

    test('moves the middles once more with a projection', () {
      final data = _set([splat]);
      placeSplats(
        data,
        Mat4d.translation(1, 0, 0),
        project: (x, y, z) => (x * 10, y, -z),
      );
      _expectNear(data.positions, [20, 2, -3], 1e-6);
    });

    test('turns the view-dependent color with the splats', () {
      final random = math.Random(4);
      final harmonics = [
        for (var i = 0; i < 24; i++) random.nextDouble() - 0.5,
      ];
      double color(SplatData d, double x, double y, double z) {
        final basis = [
          ...splatHarmonics(1, x, y, z),
          ...splatHarmonics(2, x, y, z),
        ];
        var sum = 0.0;
        for (var i = 0; i < basis.length; i++) {
          sum += basis[i] * d.sh![i * 3 + 1];
        }
        return sum;
      }

      for (final m in const [
        [0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0],
        [0.6, 0.8, 0.0, 0.0, -0.8, 0.6, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0],
      ]) {
        final before = _set([
          _Splat(const [0, 0, 0], harmonics: harmonics),
        ], degree: 2);
        final after = _set([
          _Splat(const [0, 0, 0], harmonics: harmonics),
        ], degree: 2);
        placeSplats(after, Float64List.fromList([...m, 0, 0, 0, 1]));
        for (final (x, y, z) in const [
          (1.0, 0.0, 0.0),
          (0.48, 0.6, 0.64),
          (-0.6, 0.0, 0.8),
        ]) {
          expect(
            color(
              after,
              m[0] * x + m[4] * y + m[8] * z,
              m[1] * x + m[5] * y + m[9] * z,
              // The engine looks it up in its world, where north is -z.
              -(m[2] * x + m[6] * y + m[10] * z),
            ),
            closeTo(color(before, x, y, z), 1e-5),
          );
        }
      }
    });
  });

  group('a line of sight', () {
    test('ends where half the light is kept back', () {
      final wall = _set([
        for (final z in [2.0, 4.0, 6.0])
          _Splat([0, 0, z], scale: const [1, 1, 0.01], opacity: 0.4),
      ]);
      // 0.6, then 0.36: the second one holds back more than half.
      expect(hitSplats(wall, 0, 0, 0, 0, 0, 1), closeTo(4, 1e-6));
      expect(hitSplats(wall, 0, 0, 0, 0, 0, 2), closeTo(2, 1e-6));
      // Behind the eye, beside it, and too faint at the rim.
      expect(hitSplats(wall, 0, 0, 0, 0, 0, -1), isNull);
      expect(hitSplats(wall, 9, 0, 0, 0, 0, 1), isNull);
      expect(hitSplats(wall, 2, 0, 0, 0, 0, 1), isNull);
      expect(hitSplats(wall, 0, 0, 0, 0, 0, 0), isNull);
      expect(hitSplats(_set(const []), 0, 0, 0, 0, 0, 1), isNull);
    });

    test('meets the shape of a splat, not the ball around it', () {
      // Long in x, turned a quarter about z: long in y.
      final needle = _set(const [
        _Splat(
          [0, 0, 5],
          scale: [2, 0.1, 0.1],
          rotation: [0, 0, _half2, _half2],
        ),
      ]);
      expect(hitSplats(needle, 0, 1.5, 0, 0, 0, 1), closeTo(5, 1e-3));
      expect(hitSplats(needle, 1.5, 0, 0, 0, 0, 1), isNull);
    });

    test('misses the box without a look at the splats', () {
      final data = _set(const [
        _Splat([0, 0, 5]),
      ]);
      final bounds = data.computeBounds();
      expect(hitSplats(data, 0, 0, 0, 0, 0, 1, bounds: bounds), isNotNull);
      expect(hitSplats(data, 99, 0, 0, 0, 0, 1, bounds: bounds), isNull);
    });
  });

  group('splats in glTF files', () {
    final one = Float64List.fromList(const [
      1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, //
    ]);

    /// A document with plain accessors, all in one buffer.
    GltfSplats plain({
      List<double> opacity = const [1, 0.5],
      Map<String, Object?> changes = const {},
      int positions = 2,
      int degree = 0,
      Map<String, Object?> extension = const {},
      Map<String, Object?> view = const {},
    }) {
      final binary = <int>[];
      final views = <Object?>[], accessors = <Object?>[];
      final attributes = <String, Object?>{};
      void add(
        String name,
        String type,
        int count,
        List<int> bytes, [
        Map<String, Object?> more = const {'componentType': 5126},
      ]) {
        attributes[name] = accessors.length;
        views.add({
          'buffer': 0,
          'byteOffset': binary.length,
          'byteLength': bytes.length,
          ...view,
        });
        accessors.add({
          'bufferView': views.length - 1,
          'type': type,
          'count': count,
          ...more,
          ...?(changes[name] as Map<String, Object?>?),
        });
        binary.addAll(bytes);
        while (binary.length % 4 != 0) {
          binary.add(0);
        }
      }

      const p = 'KHR_gaussian_splatting:';
      add('POSITION', 'VEC3', positions, _floats([1, 2, 3, 4, 5, 6]));
      add(
        '${p}ROTATION',
        'VEC4',
        2,
        [
          127, 0, 0, 0, 0, 0, 0, 127, //
        ],
        const {'componentType': 5120, 'normalized': true},
      );
      add('${p}SCALE', 'VEC3', 2, _floats([1, 2, 3, 4, 5, 6]));
      add('${p}OPACITY', 'SCALAR', 2, _floats(opacity));
      add('${p}SH_DEGREE_0_COEF_0', 'VEC3', 2, _floats([1, 0, 0, 0, 1, 0]));
      for (var d = 1; d <= degree; d++) {
        for (var c = 0; c < d * 2 + 1; c++) {
          add(
            '${p}SH_DEGREE_${d}_COEF_$c',
            'VEC3',
            2,
            _floats([d * 10.0 + c, 0, 0, 0, 0, d * 10.0 + c]),
          );
        }
      }
      return GltfSplats(
        {
          'asset': {'version': '2.0'},
          'bufferViews': views,
          'accessors': accessors,
          'meshes': [
            {
              'primitives': [
                {
                  'mode': 0,
                  'attributes': attributes,
                  'extensions': {'KHR_gaussian_splatting': extension},
                },
              ],
            },
          ],
          'nodes': [
            {
              'children': [1],
              'translation': [10, 0, 0],
            },
            {
              'mesh': 0,
              'scale': [2, 2, 2],
            },
          ],
          'scenes': [
            {
              'nodes': [0],
            },
          ],
        },
        [Uint8List.fromList(binary)],
      );
    }

    test('are read from accessors, where the nodes put them', () async {
      final (data, space) = (await readGltfSplats(plain(), one))!;
      expect(space, SplatColorSpace.displayReferred);
      _expectNear(data.positions, [12, 4, 6, 18, 10, 12], 1e-5);
      _expectNear(data.scales, [2, 4, 6, 8, 10, 12], 1e-5);
      _expectNear(data.rotations, [1, 0, 0, 0, 0, 0, 0, 1], 1e-6);
      _expectNear(data.opacities, [1, 0.5], 1e-6);
      _expectNear(data.colors, [0.782095, 0.5, 0.5, 0.5, 0.782095, 0.5], 1e-5);
    });

    test('keep view-dependent color as far as it is whole', () async {
      final (data, _) = (await readGltfSplats(plain(degree: 2), one))!;
      expect(data.shDegree, 2);
      expect(
        [for (var c = 0; c < 8; c++) data.sh![c * 3]],
        [
          // Those that change with z are mirrored into the engine's world.
          for (final v in [10, -11, 12, 20, -21, 22, -23, 24])
            closeTo(v.toDouble(), 1e-3),
        ],
      );
      // The blue of the second splat.
      expect(data.sh![24 + 2], closeTo(10, 1e-3));
      final broken = plain(degree: 2);
      (((broken.json['meshes'] as List)[0]
                  as Map)['primitives'][0]['attributes']
              as Map)
          .remove('KHR_gaussian_splatting:SH_DEGREE_2_COEF_3');
      expect((await readGltfSplats(broken, one))!.$1.shDegree, 1);
    });

    test('that cannot be seen are left out, a file of them is none', () async {
      final (data, _) = (await readGltfSplats(plain(opacity: [0, 1]), one))!;
      expect(data.count, 1);
      expect(await readGltfSplats(plain(opacity: [0, 0]), one), isNull);
    });

    test('that are broken are refused', () {
      Matcher says(String text) => throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains(text),
        ),
      );
      expect(
        readGltfSplats(plain(positions: 1), one),
        says('do not fit together'),
      );
      expect(
        readGltfSplats(
          plain(
            changes: {
              'POSITION': {'byteOffset': 8},
            },
          ),
          one,
        ),
        says('too early'),
      );
      expect(
        readGltfSplats(
          plain(
            changes: {
              'POSITION': {'sparse': <String, Object?>{}},
            },
          ),
          one,
        ),
        says('Sparse'),
      );
      expect(readGltfSplats(plain(positions: 1 << 30), one), says('Too many'));
      expect(
        readGltfSplats(
          plain(
            view: {
              'extensions': {'EXT_meshopt_compression': <String, Object?>{}},
            },
          ),
          one,
        ),
        says('EXT_meshopt_compression'),
      );
      final other = plain(
        extension: {
          'extensions': {'VENDOR_packed': <String, Object?>{}},
        },
      );
      ((other.json['accessors'] as List)[0] as Map).remove('bufferView');
      expect(readGltfSplats(other, one), says('VENDOR_packed'));
    });

    test('are read from an SPZ file in them, in their color space', () async {
      final tile = separateSplats(
        prepareGlb(
          _splatGlb(const [
            _Splat([1, 2, 3]),
          ], colorSpace: 'lin_rec709_display'),
        ),
      );
      expect(tile.model, isNull);
      expect(tile.splats!.copyright, 'Someone');
      final (data, space) = (await readGltfSplats(tile.splats!.splats, one))!;
      _expectNear(data.positions, [1, 2, 3], 1e-3);
      expect(space, SplatColorSpace.linear);
    });

    test('leave the triangles beside them to the importer', () async {
      final tile = decodeTile(
        _splatGlb(const [
          _Splat([1, 2, 3]),
        ], triangle: true),
      );
      expect(tile.splats, hasLength(1));
      expect(tile.isEmpty, isFalse);
      final glb = tile.models.single.glb;
      final text = utf8.decode(
        glb.sublist(
          20,
          20 + ByteData.sublistView(glb).getUint32(12, Endian.little),
        ),
      );
      expect(text, isNot(contains('gaussian')));
      final meshes = (jsonDecode(text) as Map)['meshes'] as List;
      expect((meshes.single as Map)['primitives'], hasLength(1));
    });

    test('are found by the extension only', () {
      expect(hasGltfSplats(const {}), isFalse);
      expect(
        hasGltfSplats({
          'meshes': [
            null,
            {'primitives': 3},
          ],
        }),
        isFalse,
      );
      final json = _spzDocument(4);
      expect(hasGltfSplats(json), isTrue);
      final without = GltfSplats(json, const []).withoutSplats;
      expect(hasGltfSplats(without), isFalse);
      expect(without['extensionsUsed'], isNull);
      expect((without['nodes'] as List).single, isNot(contains('mesh')));
      // The document itself stays as it was.
      expect(hasGltfSplats(json), isTrue);
    });

    test('are joined with the least view-dependent color of all', () {
      final a = _set([
        _Splat(
          const [1, 0, 0],
          harmonics: [for (var i = 0; i < 24; i++) i / 1],
        ),
      ], degree: 2);
      final b = _set([
        _Splat(
          const [2, 0, 0],
          harmonics: [for (var i = 0; i < 9; i++) -i / 1],
        ),
      ], degree: 1);
      final joined = joinSplats([a, b]);
      expect(joined.count, 2);
      expect(joined.shDegree, 1);
      expect(joined.positions, [1, 0, 0, 2, 0, 0]);
      expect(joined.sh, [
        for (var i = 0; i < 9; i++) i / 1,
        for (var i = 0; i < 9; i++) -i / 1,
      ]);
    });
  });

  test('splats that are nowhere are left out', () {
    final data = _set(const [
      _Splat([1, 0, 0]),
      _Splat([double.nan, 0, 0]),
      _Splat([0, double.infinity, 0]),
      _Splat([0, 0, 0], scale: [1, double.infinity, 1]),
      _Splat([2, 0, 0]),
    ]);
    expect(finiteSplats(data).positions, [1, 0, 0, 2, 0, 0]);
    final whole = _set(const [
      _Splat([1, 0, 0]),
    ]);
    expect(finiteSplats(whole), same(whole));
    expect(packForGpu(data).data.count, 2);
  });

  test('the view-dependent color gives way where there is no room', () {
    expect(fittingShDegree(1000, 2), 2);
    expect(fittingShDegree(3000000, 2), 1);
    expect(fittingShDegree(5000000, 2), 0);
    expect(fittingShDegree(1000, 0), 0);
  });

  test('16-bit floats are the nearest there are', () {
    double value(int half) {
      final exponent = half >> 10 & 31, mantissa = half & 1023;
      final size = exponent == 0
          ? mantissa / 1024 * math.pow(2, -14)
          : (1 + mantissa / 1024) * math.pow(2, exponent - 15);
      return half & 0x8000 == 0 ? size : -size;
    }

    expect(
      halfFloats(Float32List.fromList([0, 1, -2, 0.5, 65504, 1e9, -1e9])),
      [0, 0x3c00, 0xc000, 0x3800, 0x7bff, 0x7bff, 0xfbff],
    );
    final random = math.Random(3);
    for (var i = 0; i < 2000; i++) {
      final x = (random.nextDouble() - 0.5) * math.pow(10, i % 9 - 6);
      final half = halfFloats(Float32List.fromList([x])).single;
      final near = value(half);
      expect(near, closeTo(x, math.max(x.abs() / 2047, 3.1e-8)));
    }
    // Rounded up to the next power of two, and to the smallest number with a
    // leading one.
    expect(value(halfFloats(Float32List.fromList([1.99999])).single), 2);
    expect(halfFloats(Float32List.fromList([6.1033e-5])).single, 0x400);
  });

  group('the order of splats', () {
    final positions = Float32List.fromList([0, 0, 1, 0, 0, 3, 5, 0, 2]);

    test('is from the farthest to the nearest', () async {
      final isolates = IsolateSplatSorter();
      for (final sorter in [SplatSorter.inline(), isolates]) {
        final set = sorter.add(positions);
        expect(await sorter.sort(set, 0, 0, 1), [1, 2, 0]);
        expect(await sorter.sort(set, 0, 0, -1), [0, 2, 1]);
        final other = sorter.add(Float32List.fromList([1, 0, 0, 2, 0, 0]));
        final (a, b) = await (
          sorter.sort(other, 1, 0, 0),
          sorter.sort(set, 1, 0, 0),
        ).wait;
        expect(a, [1, 0]);
        expect(b!.first, 2);
        sorter.remove(set);
        expect(await sorter.sort(set, 0, 0, 1), isNull);
        expect(await sorter.sort(other, -1, 0, 0), [0, 1]);
        sorter.remove(other);
      }
      expect(isolates.running, 0);
    });

    test('takes few isolates for many sets, and none for no set', () async {
      final sorter = IsolateSplatSorter(workers: 2);
      expect(sorter.running, 0);
      final sets = [for (var i = 0; i < 20; i++) sorter.add(positions)];
      expect(sorter.running, 2);
      final orders = await [
        for (final set in sets) sorter.sort(set, 0, 0, 1),
      ].wait;
      expect(orders, everyElement([1, 2, 0]));
      final late = sorter.sort(sets.last, 0, 0, 1);
      sets.forEach(sorter.remove);
      expect(await late, anyOf(isNull, [1, 2, 0]));
      expect(sorter.running, 0);
      // It starts again.
      final set = sorter.add(positions);
      expect(await sorter.sort(set, 0, 0, 1), [1, 2, 0]);
      sorter.remove(set);
    });

    test('is asked for again when the view has turned', () async {
      final sorter = _CountingSorter();
      final set = SplatSet(
        packForGpu(
          _set(const [
            _Splat([0, 0, 0]),
            _Splat([0, 0, 1]),
          ]),
        ),
        sorter: sorter,
      );
      var ordered = 0;
      final splats = OrderedSplats(set, onOrdered: () => ordered++);
      expect(splats.isReady, isFalse);
      expect(splats.isSorting, isFalse);
      splats.lookAlong(0, 0, 0); // No direction.
      expect(splats.isSorting, isFalse);
      splats.lookAlong(0, 0, 2);
      expect(splats.isSorting, isTrue);
      // Only the last of the views that come while it sorts counts.
      splats
        ..lookAlong(0, 1, 0)
        ..lookAlong(1, 0, 0);
      await splats.ready;
      expect(splats.isReady, isTrue);
      await pumpEventQueue();
      expect(splats.isSorting, isFalse);
      expect(sorter.asked, [(0, 0, 1), (1, 0, 0)]);
      expect(ordered, 2);
      splats.lookAlong(1, 0.001, 0); // As good as the same.
      expect(splats.isSorting, isFalse);

      // A set that is gone keeps nobody waiting.
      final other = OrderedSplats(set)..lookAlong(0, 0, 1);
      set.dispose();
      await other.ready;
      expect(sorter.sets, 0);
      await (OrderedSplats(set)..lookAlong(0, 0, 1)).ready;
      expect(sorter.sets, 0);
    });
  });

  test('the projection for an isolate is that of its tile', () {
    final tile = parseTileset(
      jsonDecode(_tileset('0.glb')) as Map<String, Object?>,
      Uri.parse('https://city.test/tileset.json'),
    )!;
    for (final (x, y, z) in const [(0.0, 0.0, 0.0), (900.0, 40.0, -700.0)]) {
      expect(tile.projection.project(x, y, z), tile.projectLocal(x, y, z));
    }
  });

  group('files of splats', () {
    test('are told by their first bytes, .splat by its name', () {
      final splat = _raw(const [
        _Splat([1, 2, 3]),
      ]);
      expect(SplatFile.of(_packed(_spz(const []))), SplatFile.spz);
      expect(SplatFile.of(ascii.encode('NGSP1234')), SplatFile.spz);
      expect(SplatFile.of(_ply(const [])), SplatFile.ply);
      expect(SplatFile.of(splat, name: '/a/b.SPLAT'), SplatFile.splat);
      expect(SplatFile.of(splat, name: '/a/b.glb'), isNull);
      expect(SplatFile.of(splat), SplatFile.splat);
      expect(SplatFile.of(Uint8List(0)), isNull);
      expect(SplatFile.of(_splatGlb(const [])), isNull);
      expect(SplatFile.of(utf8.encode('{"asset": {}}'.padRight(32))), isNull);
    });

    test('of all kinds put a model upright, its front north', () async {
      // Up, and to the front (glTF: y up, z to the viewer), then as the
      // training has it: y down, z to the back.
      const position = [1.0, 2.0, 3.0], trained = [1.0, -2.0, -3.0];
      const scale = [0.2, 0.2, 0.2];
      Uint8List write(Uint8List Function(List<_Splat>) file, List<double> at) =>
          file([_Splat(at, scale: scale, opacity: 0.9)]);
      final jobs = <String, ModelSplatsJob>{
        'spz': (
          bytes: write((s) => _packed(_spz(s)), position),
          file: SplatFile.spz,
          gltf: null,
        ),
        'ply': (bytes: write(_ply, trained), file: SplatFile.ply, gltf: null),
        'splat': (
          bytes: write(_raw, trained),
          file: SplatFile.splat,
          gltf: null,
        ),
        'gltf': (
          bytes: null,
          file: null,
          gltf: separateSplats(
            TileModel(write(_splatGlb, position)),
          ).splats!.splats,
        ),
      };
      for (final MapEntry(key: name, value: job) in jobs.entries) {
        final (packed, space) = (await readModelSplats(job))!;
        _expectNear(packed.data.positions, [1, 2, 3], 1e-3);
        _expectNear(packed.data.scales, scale, 0.01);
        expect(packed.data.shDegree, 0, reason: name);
        expect(space, SplatColorSpace.displayReferred, reason: name);
      }
    });

    test('that are broken throw nothing but a FormatException', () async {
      final random = math.Random(7);
      final splats = [
        for (var i = 0; i < 6; i++) _Splat([i.toDouble(), 1, 2], opacity: 0.8),
      ];
      final files = {
        SplatFile.spz: _packed(_spz(splats, degree: 1)),
        SplatFile.ply: _ply(splats),
        SplatFile.splat: _raw(splats),
      };
      for (final MapEntry(key: file, value: good) in files.entries) {
        for (var round = 0; round < 300; round++) {
          var bytes = Uint8List.fromList(good);
          for (var i = 0; i <= round % 4; i++) {
            bytes[random.nextInt(bytes.length)] = random.nextInt(256);
          }
          if (round.isOdd) {
            bytes = bytes.sublist(0, random.nextInt(bytes.length));
          }
          try {
            packForGpu(await readSplatFile(bytes, file));
          } on FormatException {
            // What it may throw.
          }
        }
      }
      final glb = _splatGlb(splats);
      final gltf = separateSplats(TileModel(glb)).splats!.splats;
      for (var round = 0; round < 300; round++) {
        final text = utf8.encode(jsonEncode(gltf.json));
        text[random.nextInt(text.length)] = 48 + random.nextInt(10);
        final Object? json;
        try {
          json = jsonDecode(utf8.decode(text));
        } on FormatException {
          continue;
        }
        if (json is! Map<String, Object?> || !hasGltfSplats(json)) continue;
        try {
          await readGltfSplats(
            GltfSplats(json, gltf.buffers),
            Mat4d.translation(0, 0, 0),
          );
        } on FormatException {
          // What it may throw.
        }
      }
    });
  });

  group('a model layer', () {
    Future<LoadedModel> load(String name, Uint8List bytes) => importModel(
      ModelSource.url('https://models.test/$name?key=SECRET'),
      MockClient((request) async => http.Response.bytes(bytes, 200)),
    );

    test('loads splats alone, with their shape and copyright', () async {
      const splats = [
        _Splat([0, 1, 0], scale: [0.5, 0.5, 0.5], opacity: 0.9),
      ];
      for (final model in [
        await load('a.spz', _packed(_spz(splats))),
        await load('a.glb', _splatGlb(splats)),
      ]) {
        expect(model.hasMeshes, isFalse);
        expect(model.splats!.count, 1);
        expect(model.shape.size, closeTo(3, 0.2));
        expect(model.shape.isEmpty, isFalse);
      }
      expect((await load('a.glb', _splatGlb(splats))).copyright, 'Someone');
      final empty = await load('a.spz', _packed(_spz(const [])));
      expect(empty.splats, isNull);
      expect(empty.shape.isEmpty, isTrue);
    });

    test('reads the buffers a .gltf file names for its splats', () async {
      final spz = _packed(
        _spz(const [
          _Splat([0, 1, 0]),
        ]),
      );
      final asked = <String>[];
      final model = await importModel(
        const ModelSource.url('https://models.test/a/statue.gltf'),
        MockClient((request) async {
          asked.add(request.url.path);
          return request.url.path.endsWith('.bin')
              ? http.Response.bytes(_binary(spz), 200)
              : http.Response(
                  jsonEncode(_spzDocument(spz.length, uri: 'statue%201.bin')),
                  200,
                );
        }),
      );
      expect(asked, ['/a/statue.gltf', '/a/statue%201.bin']);
      expect(model.splats!.count, 1);
      expect(model.hasMeshes, isFalse);
    });

    test('draws one copy of the splats per model and hits them', () async {
      final host = LoadingHost(
        MockClient(
          (_) async => http.Response.bytes(
            _packed(
              _spz(const [
                _Splat([0, 1, 0], scale: [2, 2, 2]),
              ]),
            ),
            200,
          ),
        ),
      );
      host.controller
        ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60)
        ..jumpTo(const MapCamera(center: _munich, zoom: 20));
      const statue = ModelSource.url('https://models.test/statue.spz');
      final renderer = ModelRenderer(
        const ModelLayer(
          models: [
            MapModel(source: statue, position: _munich, data: 'here'),
            MapModel(source: statue, position: LatLng(48.1371, 11.575)),
          ],
        ),
      )..attach(host);
      addTearDown(renderer.dispose);
      void draw() => renderer.frame(
        MapFrame(
          viewport: host.controller.viewport!,
          deltaSeconds: 0.1,
          pixelRatio: 1,
        ),
      );
      draw();
      while (renderer.modelOf(statue) == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(renderer.hasHardEdges, isTrue);
      draw();
      expect(renderer.hasHardEdges, isFalse);
      final copies = _splatNodes(renderer.node);
      expect(copies, hasLength(2));
      expect({for (final node in copies) _splatsOf(node)!.set}, hasLength(1));
      expect(
        copies.every((n) => n.renderOrder == ModelRenderer.renderOrder),
        isTrue,
      );

      // They show once they are sorted, and it draws on until then.
      expect(renderer.isLoading, isTrue);
      expect(copies.any((node) => node.visible), isFalse);
      host.frames = 0;
      while (renderer.isLoading) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(host.frames, greaterThan(0));
      draw();
      expect(copies.every((node) => node.visible), isTrue);
      host.frames = 0;
      draw();
      expect(renderer.isLoading, isFalse);
      expect(host.frames, 0);

      final hit =
          renderer.hitTest(host.controller.viewport!, const Offset(400, 300))
              as ModelHit?;
      expect(hit?.model.data, 'here');
      expect(hit!.altitude, closeTo(1, 0.1));

      renderer.updateLayer(
        const ModelLayer(
          models: [MapModel(source: statue, position: _munich)],
        ),
      );
      draw();
      expect(_splatNodes(renderer.node), hasLength(1));
    });
  });

  group('a 3D Tiles layer', () {
    LoadingHost hostOf(Map<String, Uint8List> files, [List<String>? asked]) {
      final host = LoadingHost(
        MockClient((request) async {
          asked?.add(request.url.path);
          final file = files[request.url.path];
          return file == null
              ? http.Response('', 404)
              : http.Response.bytes(file, 200);
        }),
      );
      host.controller
        ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60)
        ..jumpTo(const MapCamera(center: _munich, zoom: 19));
      return host;
    }

    Future<void> drawUntil(
      Tiles3DRenderer renderer,
      LoadingHost host,
      bool Function() done,
    ) async {
      for (var i = 0; i < 300 && !done(); i++) {
        host.draw(renderer);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    test('draws the splats of its tiles and hits them', () async {
      final host = hostOf({
        '/tileset.json': utf8.encode(_tileset('0.glb')),
        '/0.glb': _splatGlb(const [
          _Splat([0, 1, 0], scale: [4, 4, 4]),
        ]),
      });
      final renderer = Tiles3DRenderer(
        const Tiles3DLayer(url: 'https://city.test/tileset.json'),
      )..attach(host);
      addTearDown(renderer.dispose);
      await drawUntil(
        renderer,
        host,
        () => _splatNodes(renderer.node).any((node) => node.visible),
      );
      host.draw(renderer);
      expect(renderer.hasHardEdges, isFalse);
      expect(renderer.attribution, contains('Someone'));
      expect(
        _splatNodes(renderer.node).single.renderOrder,
        ModelRenderer.renderOrder,
      );
      final hit =
          renderer.hitTest(host.controller.viewport!, const Offset(400, 300))
              as Tiles3DHit?;
      expect(hit, isNotNull);
      expect(hit!.position.latitude, closeTo(_munich.latitude, 1e-5));
      expect(hit.altitude, closeTo(1, 0.2));
      expect(hit.content.path, '/0.glb');
      expect(hit.featureId, isNull);

      // It rests once the splats are sorted.
      for (var i = 0; i < 60; i++) {
        host.draw(renderer);
      }
      host.frames = 0;
      host.draw(renderer);
      expect(host.frames, 0);
      expect(renderer.isLoading, isFalse);
    });

    test('lowers the layers below to its ground, or cuts them', () async {
      final host = _HostOverMeshes({
        '/tileset.json': utf8.encode(_tileset('0.glb')),
        '/0.glb': _splatGlb([
          for (var x = -5.0; x <= 5; x += 0.25)
            for (var z = -5.0; z <= 5; z += 0.25)
              _Splat([x, 2, z], scale: const [0.2, 0.2, 0.2]),
        ]),
      });
      final renderer = Tiles3DRenderer(
        const Tiles3DLayer(url: 'https://city.test/tileset.json'),
      )..attach(host);
      addTearDown(renderer.dispose);
      await drawUntil(renderer, host, () => renderer.debugCutouts.isNotEmpty);
      final stretch = 1 / math.cos(_munich.latitude * math.pi / 180);
      final cutout = renderer.debugCutouts.single;
      final x = WebMercator.xFromLng(_munich.longitude);
      final y = WebMercator.yFromLat(_munich.latitude);
      expect(cutout.floor!.at(x, y) / stretch, closeTo(1.8, 0.1));
      expect(
        (cutout.maxX - cutout.minX) * WebMercator.worldSize / stretch,
        closeTo(10, 0.7),
      );

      renderer.updateLayer(
        const Tiles3DLayer(
          url: 'https://city.test/tileset.json',
          cutBelow: true,
        ),
      );
      await drawUntil(renderer, host, () => renderer.debugCutouts.isNotEmpty);
      expect(renderer.debugCutouts.single.floor, isNull);

      renderer.updateLayer(
        const Tiles3DLayer(
          url: 'https://city.test/tileset.json',
          replaceBelow: false,
        ),
      );
      host.draw(renderer);
      expect(renderer.debugCutouts, isEmpty);
    });

    test('reports broken splats once', () async {
      final asked = <String>[];
      final spz = _packed(_spz(const []))..[0] = 0;
      final host = hostOf({
        '/tileset.json': utf8.encode(_tileset('0.glb')),
        '/0.glb': _glb(_spzDocument(spz.length), _binary(spz)),
      }, asked);
      final renderer = Tiles3DRenderer(
        const Tiles3DLayer(url: 'https://city.test/tileset.json'),
      )..attach(host);
      addTearDown(renderer.dispose);
      await drawUntil(
        renderer,
        host,
        () => host.events.whereType<MapLoadError>().isNotEmpty,
      );
      for (var i = 0; i < 5; i++) {
        host.draw(renderer);
        await pumpEventQueue();
      }
      expect(host.events.whereType<MapLoadError>(), hasLength(1));
      expect(asked.where((path) => path == '/0.glb'), hasLength(1));
    });
  });
}

/// A map with a mesh tileset under the layer.
class _HostOverMeshes extends LoadingHost {
  _HostOverMeshes(Map<String, Uint8List> files)
    : super(
        MockClient(
          (request) async =>
              http.Response.bytes(files[request.url.path] ?? const [], 200),
        ),
      ) {
    controller
      ..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60)
      ..jumpTo(const MapCamera(center: _munich, zoom: 19));
  }

  @override
  bool hasCuttableBelow(_) => true;
}

/// Sorts at once and keeps what it was asked.
class _CountingSorter implements SplatSorter {
  final _sorter = SplatSorter.inline();
  final asked = <(double, double, double)>[];
  int sets = 0;

  @override
  int add(Float32List positions) {
    sets++;
    return _sorter.add(positions);
  }

  @override
  void remove(int set) {
    sets--;
    _sorter.remove(set);
  }

  @override
  Future<Float32List?> sort(int set, double x, double y, double z) {
    asked.add((x, y, z));
    return _sorter.sort(set, x, y, z);
  }
}

OrderedSplats? _splatsOf(Node node) =>
    switch (node.mesh?.primitives.single.geometry) {
      final OrderedSplats splats => splats,
      _ => null,
    };

List<Node> _splatNodes(Node node) => [
  if (_splatsOf(node) != null) node,
  for (final child in node.children) ..._splatNodes(child),
];

String _tileset(String uri) => jsonEncode({
  'asset': {'version': '1.1'},
  'geometricError': 100,
  'root': {
    'geometricError': 0,
    'refine': 'REPLACE',
    'transform': Mat4d.eastNorthUp(
      _munich.latitude * math.pi / 180,
      _munich.longitude * math.pi / 180,
      0,
    ),
    'boundingVolume': {
      'box': [0, 0, 0, 20, 0, 0, 0, 20, 0, 0, 0, 20],
    },
    'content': {'uri': uri},
  },
});
