import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/src/tiles3d/draco_points.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_test/flutter_test.dart';

// A small Draco point cloud encoder, written after the reference encoder
// (k-d tree method, bitstream 2.3), to make streams for the decoder.

class _Out {
  final bytes = BytesBuilder();

  void u8(int v) => bytes.addByte(v & 0xFF);
  void u16(int v) => bytes.add([v & 0xFF, (v >> 8) & 0xFF]);
  void u32(int v) => bytes.add(
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List(),
  );
  void i32(int v) => bytes.add(
    (ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List(),
  );
  void f32(double v) => bytes.add(
    (ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List(),
  );
  void varint(int v) {
    while (v >= 0x80) {
      u8((v & 0x7F) | 0x80);
      v >>= 7;
    }
    u8(v);
  }

  void signedVarint(int v) => varint(v >= 0 ? v << 1 : ((-(v + 1)) << 1) | 1);
}

abstract class _BitsOut {
  void bit(int b);
  void number(int count, int value) {
    for (var i = count - 1; i >= 0; i--) {
      bit((value >> i) & 1);
    }
  }

  void end(_Out out);
}

class _DirectOut extends _BitsOut {
  final _bits = <int>[];

  @override
  void bit(int b) => _bits.add(b);

  @override
  void end(_Out out) {
    // Whole 32-bit words, highest bit first, the last one padded; one more
    // word when the bits fill their words exactly, as the reference does.
    final words = _bits.length ~/ 32 + 1;
    out.u32(words * 4);
    for (var w = 0; w < words; w++) {
      var word = 0;
      for (var i = 0; i < 32; i++) {
        final at = w * 32 + i;
        word = (word << 1) | (at < _bits.length ? _bits[at] : 0);
      }
      out.u32(word);
    }
  }
}

class _RansOut extends _BitsOut {
  final _bits = <int>[];

  @override
  void bit(int b) => _bits.add(b);

  @override
  void end(_Out out) {
    final ones = _bits.where((b) => b == 1).length;
    final total = math.max(_bits.length, 1);
    final raw = ((_bits.length - ones) / total * 256 + 0.5).floor();
    var zero = raw < 255 ? raw : 255;
    if (zero == 0) zero = 1;
    final one = (256 - zero) & 0xFF;
    final buffer = <int>[];
    var state = 4096;
    // The last bit goes in first.
    for (final b in _bits.reversed) {
      final share = b == 1 ? one : zero;
      if (state >= 4096 * share) {
        buffer.add(state % 256);
        state ~/= 256;
      }
      state = (state ~/ share) * 256 + state % share + (b == 1 ? 0 : one);
    }
    state -= 4096;
    if (state < 1 << 6) {
      buffer.add(state);
    } else if (state < 1 << 14) {
      final v = (1 << 14) + state;
      buffer
        ..add(v & 0xFF)
        ..add(v >> 8);
    } else {
      final v = (2 << 22) + state;
      buffer
        ..add(v & 0xFF)
        ..add((v >> 8) & 0xFF)
        ..add(v >> 16);
    }
    out
      ..u8(zero)
      ..varint(buffer.length)
      ..bytes.add(buffer);
  }
}

class _FoldedOut extends _BitsOut {
  final _places = [for (var i = 0; i < 32; i++) _RansOut()];
  final _single = _RansOut();

  @override
  void bit(int b) => _single.bit(b);

  @override
  void number(int count, int value) {
    for (var i = 0; i < count; i++) {
      _places[i].bit((value >> (count - 1 - i)) & 1);
    }
  }

  @override
  void end(_Out out) {
    for (final place in _places) {
      place.end(out);
    }
    _single.end(out);
  }
}

int _highestBit(int v) => v.bitLength - 1;

/// Writes [points] (each [dimension] whole numbers below 2^[bitLength]) as a
/// k-d tree at compression [level].
void _encodeTree(
  _Out out,
  List<List<int>> points,
  int dimension,
  int bitLength,
  int level,
) {
  out
    ..u32(bitLength)
    ..u32(points.length);
  if (points.isEmpty) return;
  final _BitsOut numbers = level < 2
      ? _DirectOut()
      : level < 4
      ? _RansOut()
      : _FoldedOut();
  final remaining = _DirectOut(), axisOut = _DirectOut(), half = _DirectOut();
  final selectAxis = level == 6;

  // (points, last axis, base, levels), handled last in first out; base and
  // levels of a depth are shared the way the reference shares its stacks.
  final bases = <int, List<int>>{0: List.filled(dimension, 0)};
  final levelsAt = <int, List<int>>{0: List.filled(dimension, 0)};
  final stack = <(List<List<int>>, int, int)>[(points, 0, 0)];
  while (stack.isNotEmpty) {
    final (part, lastAxis, depth) = stack.removeLast();
    final base = bases[depth]!, levels = levelsAt[depth]!;
    int axis;
    if (!selectAxis) {
      axis = lastAxis + 1 == dimension ? 0 : lastAxis + 1;
    } else if (part.length < 64) {
      axis = 0;
      for (var a = 1; a < dimension; a++) {
        if (levels[axis] > levels[a]) axis = a;
      }
    } else {
      var best = 0;
      axis = 0;
      for (var a = 0; a < dimension; a++) {
        final left = bitLength - levels[a];
        if (left == 0) continue;
        final split = base[a] + (1 << (left - 1));
        final below = part.where((p) => p[a] < split).length;
        final deviation = math.max(part.length - below, below);
        if (best < deviation) {
          best = deviation;
          axis = a;
        }
      }
      axisOut.number(4, axis);
    }
    final level0 = levels[axis];
    if (bitLength - level0 == 0) continue;
    if (part.length <= 2) {
      for (final p in part) {
        for (var j = 0; j < dimension; j++) {
          final a = (axis + j) % dimension;
          final bits = bitLength - levels[a];
          if (bits > 0) remaining.number(bits, p[a] & ((1 << bits) - 1));
        }
      }
      continue;
    }
    final modifier = 1 << (bitLength - level0 - 1);
    final newBase = List<int>.of(base)..[axis] += modifier;
    final first = [
      for (final p in part)
        if (p[axis] < newBase[axis]) p,
    ];
    final second = [
      for (final p in part)
        if (p[axis] >= newBase[axis]) p,
    ];
    final left = first.length < second.length;
    if (first.length != second.length) half.bit(left ? 1 : 0);
    numbers.number(
      _highestBit(part.length),
      part.length ~/ 2 - (left ? first.length : second.length),
    );
    levels[axis] += 1;
    bases[depth + 1] = newBase;
    levelsAt[depth + 1] = List<int>.of(levels);
    if (first.isNotEmpty) stack.add((first, axis, depth));
    if (second.isNotEmpty) stack.add((second, axis, depth + 1));
  }
  numbers.end(out);
  remaining.end(out);
  axisOut.end(out);
  half.end(out);
}

/// One attribute to encode: its description and its numbers per point.
class _Attribute {
  _Attribute.floats(this.id, this.components, this.floats, {this.bits = 14})
    : type = 0,
      dataType = DracoDataType.float32,
      whole = null;
  _Attribute.whole(this.id, this.components, this.dataType, this.whole)
    : type = 2,
      floats = null,
      bits = 0;

  final int id, components, type, dataType, bits;
  final List<List<double>>? floats;
  final List<List<int>>? whole;

  bool get signed =>
      dataType == DracoDataType.int8 ||
      dataType == DracoDataType.int16 ||
      dataType == DracoDataType.int32;
}

/// A Draco stream of the attributes, each holding one entry per point.
Uint8List _encodeCloud(
  int count,
  List<_Attribute> attributes, {
  int level = 6,
}) {
  final out = _Out()
    ..bytes.add(ascii.encode('DRACO'))
    ..u8(2)
    ..u8(3)
    ..u8(0)
    ..u8(1)
    ..u16(0)
    ..i32(count)
    ..u8(1)
    ..varint(attributes.length);
  for (final a in attributes) {
    out
      ..u8(a.type)
      ..u8(a.dataType)
      ..u8(a.components)
      ..u8(0)
      ..varint(a.id);
  }
  out.u8(level);

  // The whole numbers of every point, all attributes after one another.
  final rows = [for (var i = 0; i < count; i++) <int>[]];
  final transforms = <void Function()>[];
  final signedMins = <int>[];
  var largest = 0;
  for (final a in attributes) {
    if (a.floats case final floats?) {
      final mins = [
        for (var c = 0; c < a.components; c++)
          count == 0 ? 0.0 : floats.map((p) => p[c]).reduce(math.min),
      ];
      var range = 0.0;
      for (var c = 0; c < a.components; c++) {
        for (final p in floats) {
          range = math.max(range, p[c] - mins[c]);
        }
      }
      // What the stream stores is a 32-bit float.
      range = (Float32List(1)..[0] = range)[0];
      final top = (1 << a.bits) - 1;
      for (var i = 0; i < count; i++) {
        for (var c = 0; c < a.components; c++) {
          final q = range == 0
              ? 0
              : ((floats[i][c] - mins[c]) / range * top + 0.5).floor();
          rows[i].add(q.clamp(0, top));
        }
      }
      largest = math.max(largest, top);
      transforms.add(() {
        mins.forEach(out.f32);
        out
          ..f32(range)
          ..u8(a.bits);
      });
    } else {
      final whole = a.whole!;
      final mins = [
        for (var c = 0; c < a.components; c++)
          !a.signed || count == 0 ? 0 : whole.map((p) => p[c]).reduce(math.min),
      ];
      if (a.signed) signedMins.addAll(mins);
      for (var i = 0; i < count; i++) {
        for (var c = 0; c < a.components; c++) {
          final v = whole[i][c] - mins[c];
          rows[i].add(v);
          largest = math.max(largest, v);
        }
      }
    }
  }
  final dimension = attributes.fold(0, (sum, a) => sum + a.components);
  _encodeTree(out, rows, dimension, math.max(largest.bitLength, 1), level);
  for (final write in transforms) {
    write();
  }
  signedMins.forEach(out.signedVarint);
  return out.bytes.toBytes();
}

/// The rows of an attribute, sorted: the tree does not keep the order of
/// the points.
List<String> rowsOf(List<num> values, int components, {int digits = 2}) {
  final rows = [
    for (var i = 0; i < values.length; i += components)
      [
        for (var c = 0; c < components; c++)
          values[i + c] is double
              ? values[i + c].toStringAsFixed(digits)
              : '${values[i + c]}',
      ].join(','),
  ]..sort();
  return rows;
}

void main() {
  final random = math.Random(7);
  List<List<double>> positions(int count) => [
    for (var i = 0; i < count; i++)
      [
        random.nextDouble() * 200 - 100,
        random.nextDouble() * 200 - 100,
        random.nextDouble() * 30,
      ],
  ];
  List<List<int>> colors(int count) => [
    for (var i = 0; i < count; i++)
      [random.nextInt(256), random.nextInt(256), random.nextInt(256)],
  ];

  group('Draco point clouds', () {
    for (final level in [0, 1, 2, 3, 4, 5, 6]) {
      test('positions and colors come back, compression level $level', () {
        const count = 700;
        final xyz = positions(count), rgb = colors(count);
        final cloud = decodeDracoPointCloud(
          _encodeCloud(count, [
            _Attribute.floats(0, 3, xyz, bits: 16),
            _Attribute.whole(1, 3, DracoDataType.uint8, rgb),
          ], level: level),
        );
        expect(cloud.pointCount, count);
        final position = cloud.byId(0)!, color = cloud.byId(1)!;
        expect(position.values, isA<Float32List>());
        expect(position.components, 3);
        expect(color.dataType, DracoDataType.uint8);

        // The tree does not keep the order of the points, but every point
        // keeps its own color: find each by its color and compare where it
        // is. 16 bits over 200 m are steps of 3 mm.
        final byColor = <String, List<double>>{
          for (var i = 0; i < count; i++) rgb[i].join(','): xyz[i],
        };
        for (var i = 0; i < count; i++) {
          final key = color.values.sublist(i * 3, i * 3 + 3).join(',');
          final original = byColor.remove(key);
          expect(original, isNotNull, reason: 'color $key');
          for (var c = 0; c < 3; c++) {
            expect(position.values[i * 3 + c], closeTo(original![c], 0.005));
          }
        }
        expect(byColor, isEmpty);
      });
    }

    test('positions are as exact as their precision', () {
      final xyz = positions(300);
      final cloud = decodeDracoPointCloud(
        _encodeCloud(300, [_Attribute.floats(0, 3, xyz, bits: 16)]),
      );
      final values = cloud.byId(0)!.values;
      // Each decoded point is within a step (200 m / 65535) of an original.
      for (var i = 0; i < 300; i++) {
        var nearest = double.infinity;
        for (final p in xyz) {
          final d =
              (p[0] - values[i * 3]).abs() +
              (p[1] - values[i * 3 + 1]).abs() +
              (p[2] - values[i * 3 + 2]).abs();
          nearest = math.min(nearest, d);
        }
        expect(nearest, lessThan(0.01));
      }
    });

    test('signed numbers keep their sign', () {
      final values = [
        for (var i = 0; i < 90; i++) [random.nextInt(4000) - 3000],
      ];
      final cloud = decodeDracoPointCloud(
        _encodeCloud(90, [_Attribute.whole(5, 1, DracoDataType.int16, values)]),
      );
      expect(
        rowsOf(cloud.byId(5)!.values, 1),
        rowsOf([for (final v in values) v.single], 1),
      );
      expect(cloud.byId(5)!.values.any((v) => v < 0), isTrue);
    });

    test('one point, two points, no points', () {
      for (final count in [0, 1, 2]) {
        final xyz = positions(count), rgb = colors(count);
        final cloud = decodeDracoPointCloud(
          _encodeCloud(count, [
            _Attribute.floats(0, 3, xyz),
            _Attribute.whole(1, 3, DracoDataType.uint8, rgb),
          ]),
        );
        expect(cloud.pointCount, count);
        expect(
          rowsOf(cloud.byId(1)!.values, 3),
          rowsOf([for (final c in rgb) ...c], 3),
        );
      }
    });

    test('points at the same place all come back', () {
      final rgb = [
        for (var i = 0; i < 40; i++) [10, 200, 30],
        [1, 2, 3],
      ];
      for (final level in [0, 6]) {
        final cloud = decodeDracoPointCloud(
          _encodeCloud(41, [
            _Attribute.whole(1, 3, DracoDataType.uint8, rgb),
          ], level: level),
        );
        final rows = rowsOf(cloud.byId(1)!.values, 3);
        expect(rows.where((r) => r == '10,200,30'), hasLength(40));
        expect(rows.where((r) => r == '1,2,3'), hasLength(1));
      }
    });

    test('what is not such a stream is refused', () {
      final good = _encodeCloud(50, [_Attribute.floats(0, 3, positions(50))]);
      expect(
        () => decodeDracoPointCloud(Uint8List.fromList([1, 2, 3])),
        throwsFormatException,
      );
      // A mesh.
      expect(
        () => decodeDracoPointCloud(Uint8List.fromList(good)..[7] = 1),
        throwsFormatException,
      );
      // Points stored the other way.
      expect(
        () => decodeDracoPointCloud(Uint8List.fromList(good)..[8] = 0),
        throwsFormatException,
      );
      // An older bitstream.
      expect(
        () => decodeDracoPointCloud(Uint8List.fromList(good)..[6] = 1),
        throwsFormatException,
      );
      // Cut off anywhere: an error, never a crash or an endless loop.
      for (var length = 0; length < good.length; length += 7) {
        expect(
          () => decodeDracoPointCloud(good.sublist(0, length)),
          throwsFormatException,
          reason: 'cut at $length of ${good.length}',
        );
      }
    });
  });

  group('compressed point tiles', () {
    Uint8List tile(Map<String, Object?> table, List<int> binary) {
      var json = utf8.encode(jsonEncode(table));
      while ((28 + json.length) % 8 != 0) {
        json = Uint8List.fromList([...json, 0x20]);
      }
      final header = ByteData(28)
        ..setUint32(4, 1, Endian.little)
        ..setUint32(8, 28 + json.length + binary.length, Endian.little)
        ..setUint32(12, json.length, Endian.little)
        ..setUint32(16, binary.length, Endian.little);
      return Uint8List.fromList([
        ...ascii.encode('pnts'),
        ...header.buffer.asUint8List().sublist(4),
        ...json,
        ...binary,
      ]);
    }

    test('positions and colors are read from the Draco part', () {
      final xyz = positions(120), rgb = colors(120);
      final stream = _encodeCloud(120, [
        _Attribute.floats(0, 3, xyz, bits: 16),
        _Attribute.whole(1, 3, DracoDataType.uint8, rgb),
      ]);
      final contents = decodeTile(
        tile({
          'POINTS_LENGTH': 120,
          'POSITION': {'byteOffset': 0},
          'RGB': {'byteOffset': 0},
          'RTC_CENTER': [1000.5, -2000.25, 30],
          'extensions': {
            '3DTILES_draco_point_compression': {
              'byteOffset': 0,
              'byteLength': stream.length,
              'properties': {'POSITION': 0, 'RGB': 1},
            },
          },
        }, stream),
      );
      final cloud = contents.points.single;
      expect(cloud.length, 120);
      expect(cloud.rtcCenter, [1000.5, -2000.25, 30]);
      expect(cloud.colors, hasLength(480));
      // Opaque, and the colors that went in.
      expect(
        rowsOf([
          for (var i = 0; i < 120; i++)
            ...cloud.colors!.sublist(i * 4, i * 4 + 3),
        ], 3),
        rowsOf([for (final c in rgb) ...c], 3),
      );
      expect(cloud.colors![3], 255);
      expect(cloud.positions.reduce(math.max), lessThanOrEqualTo(100.01));
      expect(cloud.positions.reduce(math.min), greaterThanOrEqualTo(-100.01));
    });

    test('a damaged Draco part gives no points instead of an error', () {
      final stream = _encodeCloud(20, [_Attribute.floats(0, 3, positions(20))]);
      final contents = decodeTile(
        tile({
          'POINTS_LENGTH': 20,
          'POSITION': {'byteOffset': 0},
          'extensions': {
            '3DTILES_draco_point_compression': {
              'byteOffset': 0,
              'byteLength': stream.length - 9,
              'properties': {'POSITION': 0},
            },
          },
        }, stream.sublist(0, stream.length - 9)),
      );
      expect(contents.points, isEmpty);
    });

    test('points without colors take the constant color', () {
      final stream = _encodeCloud(20, [_Attribute.floats(0, 3, positions(20))]);
      final contents = decodeTile(
        tile({
          'POINTS_LENGTH': 20,
          'POSITION': {'byteOffset': 0},
          'CONSTANT_RGBA': [255, 0, 0, 255],
          'extensions': {
            '3DTILES_draco_point_compression': {
              'byteOffset': 0,
              'byteLength': stream.length,
              'properties': {'POSITION': 0},
            },
          },
        }, stream),
      );
      final cloud = contents.points.single;
      expect(cloud.colors, isNull);
      expect(cloud.constantColor, [1, 0, 0, 1]);
    });
  });
}
