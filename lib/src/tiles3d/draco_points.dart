// Reads point clouds compressed with Draco.
//
// Follows the reference decoder of Draco (https://github.com/google/draco),
// Copyright 2016 The Draco Authors, licensed under the Apache License,
// Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0). This file is a
// rewrite in Dart that covers only point clouds in the k-d tree encoding.
// See the LICENSE file of this package.

import 'dart:typed_data';

/// The kinds of numbers a Draco attribute holds, as the bitstream numbers
/// them.
abstract final class DracoDataType {
  /// Signed bytes.
  static const int int8 = 1;

  /// Bytes.
  static const int uint8 = 2;

  /// Signed 16-bit numbers.
  static const int int16 = 3;

  /// 16-bit numbers.
  static const int uint16 = 4;

  /// Signed 32-bit numbers.
  static const int int32 = 5;

  /// 32-bit numbers.
  static const int uint32 = 6;

  /// 32-bit floating point numbers.
  static const int float32 = 9;
}

/// One attribute of a decoded point cloud: positions, colors, anything
/// stored per point.
class DracoPointAttribute {
  /// Creates an attribute.
  DracoPointAttribute({
    required this.type,
    required this.dataType,
    required this.components,
    required this.normalized,
    required this.uniqueId,
    required this.values,
  });

  /// What the attribute is: 0 position, 1 normal, 2 color, 3 texture
  /// coordinate, 4 anything else.
  final int type;

  /// The kind of numbers, one of [DracoDataType].
  final int dataType;

  /// How many numbers a point has in this attribute.
  final int components;

  /// Whether whole numbers stand for fractions of their largest value.
  final bool normalized;

  /// The id that the file around the stream refers to the attribute by.
  final int uniqueId;

  /// [components] numbers per point: a `Float32List` for
  /// [DracoDataType.float32], whole numbers otherwise.
  final List<num> values;
}

/// A point cloud decoded from a Draco stream.
class DracoPointCloud {
  /// Creates a point cloud.
  DracoPointCloud(this.pointCount, this.attributes);

  /// The number of points.
  final int pointCount;

  /// What is stored per point.
  final List<DracoPointAttribute> attributes;

  /// The attribute with [uniqueId], or null.
  DracoPointAttribute? byId(int uniqueId) {
    for (final attribute in attributes) {
      if (attribute.uniqueId == uniqueId) return attribute;
    }
    return null;
  }
}

Never _fail(String what) => throw FormatException('Draco point cloud: $what');

/// A reader over the bytes of a stream.
class _Reader {
  _Reader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;
  int position = 0;

  int get remaining => bytes.length - position;

  void need(int count) {
    if (count < 0 || count > remaining) _fail('the stream ends early');
  }

  int u8() {
    need(1);
    return bytes[position++];
  }

  int u16() {
    need(2);
    final value = data.getUint16(position, Endian.little);
    position += 2;
    return value;
  }

  int u32() {
    need(4);
    final value = data.getUint32(position, Endian.little);
    position += 4;
    return value;
  }

  int i32() {
    need(4);
    final value = data.getInt32(position, Endian.little);
    position += 4;
    return value;
  }

  double f32() {
    need(4);
    final value = data.getFloat32(position, Endian.little);
    position += 4;
    return value;
  }

  /// An unsigned number of up to 32 bits, seven bits per byte, low ones
  /// first.
  int varint() {
    var value = 0;
    for (var shift = 0; shift < 35; shift += 7) {
      final byte = u8();
      // Multiplied, not shifted: the web has 32-bit shifts only.
      value += (byte & 0x7F) * _powers[shift ~/ 7];
      if (byte & 0x80 == 0) return value;
    }
    _fail('a number is too long');
  }

  static const _powers = [1, 128, 16384, 2097152, 268435456];

  /// A signed [varint]: the lowest bit is the sign.
  int signedVarint() {
    final symbol = varint();
    final half = symbol ~/ 2;
    return symbol.isEven ? half : -half - 1;
  }
}

/// A source of bits.
abstract class _Bits {
  void start(_Reader reader);

  /// The next bit.
  int next();

  /// The next [count] bits as one number, the first bit highest.
  int take(int count) {
    var value = 0;
    for (var i = 0; i < count; i++) {
      value = value * 2 + next();
    }
    return value;
  }
}

/// Bits stored as they are, in 32-bit words, highest bit first.
class _DirectBits extends _Bits {
  Uint32List _words = Uint32List(0);
  int _word = 0;
  int _used = 0;

  @override
  void start(_Reader reader) {
    final size = reader.u32();
    if (size == 0 || size & 3 != 0) _fail('a bit sequence has a wrong size');
    reader.need(size);
    _words = Uint32List(size ~/ 4);
    for (var i = 0; i < _words.length; i++) {
      _words[i] = reader.u32();
    }
    _word = 0;
    _used = 0;
  }

  @override
  int next() {
    if (_word >= _words.length) return 0;
    final bit = (_words[_word] >> (31 - _used)) & 1;
    if (++_used == 32) {
      _word++;
      _used = 0;
    }
    return bit;
  }

  @override
  int take(int count) {
    if (count == 0) return 0;
    final left = 32 - _used;
    if (count <= left) {
      if (_word >= _words.length) _fail('a bit sequence ends early');
      // The bits from _used on, moved to the low end.
      final value = (_words[_word] % _pow2[left]) ~/ _pow2[left - count];
      _used += count;
      if (_used == 32) {
        _word++;
        _used = 0;
      }
      return value;
    }
    if (_word + 1 >= _words.length) _fail('a bit sequence ends early');
    final high = _words[_word] % _pow2[left];
    final rest = count - left;
    _word++;
    _used = rest;
    return high * _pow2[rest] + _words[_word] ~/ _pow2[32 - rest];
  }
}

/// Powers of two up to 2^32, for arithmetic that must not depend on how
/// wide the platform's shifts are.
final List<int> _pow2 = [for (var i = 0, v = 1; i <= 32; i++, v *= 2) v];

/// Bits coded with a binary asymmetric numeral system: cheap to store when
/// mostly zeros or mostly ones.
class _RansBits extends _Bits {
  static const int _base = 4096;

  Uint8List _bytes = Uint8List(0);
  int _offset = 0;
  int _state = 0;
  int _oneBelow = 0;

  @override
  void start(_Reader reader) {
    final zero = reader.u8();
    // The chance of a one bit, out of 256, in eight bits.
    _oneBelow = (256 - zero) & 0xFF;
    final size = reader.varint();
    reader.need(size);
    if (size < 1) _fail('a coded bit sequence is empty');
    _bytes = Uint8List.sublistView(
      reader.bytes,
      reader.position,
      reader.position + size,
    );
    reader.position += size;
    // The state is at the end, its length in the two highest bits.
    final last = _bytes[size - 1];
    switch (last >> 6) {
      case 0:
        _offset = size - 1;
        _state = last & 0x3F;
      case 1:
        if (size < 2) _fail('a coded bit sequence is too short');
        _offset = size - 2;
        _state = (_bytes[size - 2] | (last << 8)) & 0x3FFF;
      case 2:
        if (size < 3) _fail('a coded bit sequence is too short');
        _offset = size - 3;
        _state =
            (_bytes[size - 3] | (_bytes[size - 2] << 8) | (last << 16)) &
            0x3FFFFF;
      default:
        _fail('a coded bit sequence has a wrong end');
    }
    _state += _base;
    if (_state >= _base * 256) _fail('a coded bit sequence has a wrong state');
  }

  @override
  int next() {
    if (_state < _base && _offset > 0) {
      _state = _state * 256 + _bytes[--_offset];
    }
    final quotient = _state ~/ 256, rest = _state % 256;
    final scaled = quotient * _oneBelow;
    if (rest < _oneBelow) {
      _state = scaled + rest;
      return 1;
    }
    _state = _state - scaled - _oneBelow;
    return 0;
  }
}

/// Numbers whose bits are coded apart by their place: the highest bits of
/// small numbers are nearly always zero, and cost nearly nothing this way.
class _FoldedBits extends _Bits {
  final List<_RansBits> _places = [for (var i = 0; i < 32; i++) _RansBits()];
  final _RansBits _single = _RansBits();

  @override
  void start(_Reader reader) {
    for (final place in _places) {
      place.start(reader);
    }
    _single.start(reader);
  }

  @override
  int next() => _single.next();

  @override
  int take(int count) {
    var value = 0;
    for (var i = 0; i < count; i++) {
      value = value * 2 + _places[i].next();
    }
    return value;
  }
}

/// The place of the highest one bit of [value], which must not be 0.
int _highestBit(int value) {
  var bit = 0;
  while (value > 1) {
    value ~/= 2;
    bit++;
  }
  return bit;
}

/// Decodes [count] points of [dimension] whole numbers each, stored as a
/// k-d tree: the space is halved again and again, and only the number of
/// points on each side is written down.
Uint32List _decodeTree(_Reader reader, int level, int dimension, int count) {
  final bitLength = reader.u32();
  if (bitLength > 32) _fail('numbers of $bitLength bits');
  final stated = reader.u32();
  final out = Uint32List(count * dimension);
  if (stated == 0) {
    if (count != 0) _fail('the tree holds no points');
    return out;
  }
  if (stated != count) _fail('the tree holds $stated points, not $count');

  final _Bits numbers = level < 2
      ? _DirectBits()
      : level < 4
      ? _RansBits()
      : _FoldedBits();
  final remainingBits = _DirectBits();
  final axisBits = _DirectBits();
  final halfBits = _DirectBits();
  final selectAxis = level == 6;
  numbers.start(reader);
  remainingBits.start(reader);
  axisBits.start(reader);
  halfBits.start(reader);

  final base = Uint32List(dimension), levels = Uint32List(dimension);
  final point = Uint32List(dimension), axes = Uint32List(dimension);
  // The splits made on the way down: depth, axis, level and base before.
  final undo = <int>[];
  // What is left to do: points, the axis split last, depth.
  final stack = <int>[count, 0, 0];
  var depth = 0;
  var written = 0;

  void emit(Uint32List values) {
    if (written >= count) _fail('more points than stated');
    out.setRange(written * dimension, (written + 1) * dimension, values);
    written++;
  }

  while (stack.isNotEmpty) {
    final statusDepth = stack.removeLast();
    final lastAxis = stack.removeLast();
    final points = stack.removeLast();
    if (statusDepth != depth) {
      if (statusDepth > depth) _fail('the tree is out of order');
      // Back up to where this part of the tree branched off.
      while (undo.isNotEmpty) {
        final at = undo.length - 4;
        final splitDepth = undo[at], splitAxis = undo[at + 1];
        if (splitDepth < statusDepth) break;
        base[splitAxis] = undo[at + 3];
        if (splitDepth == statusDepth) break;
        levels[splitAxis] = undo[at + 2];
        undo.length = at;
      }
      depth = statusDepth;
    }
    if (points > count) _fail('a branch holds too many points');

    int axis;
    if (!selectAxis) {
      axis = lastAxis + 1 == dimension ? 0 : lastAxis + 1;
    } else if (points < 64) {
      axis = 0;
      for (var a = 1; a < dimension; a++) {
        if (levels[axis] > levels[a]) axis = a;
      }
    } else {
      axis = axisBits.take(4);
    }
    if (axis >= dimension) _fail('a split along a missing axis');

    final level = levels[axis];
    if (bitLength - level == 0) {
      // Nothing left to tell apart: all these points are the same.
      for (var i = 0; i < points; i++) {
        emit(base);
      }
      continue;
    }
    if (points <= 2) {
      // One or two points: their remaining bits are written out.
      axes[0] = axis;
      for (var i = 1; i < dimension; i++) {
        axes[i] = axes[i - 1] + 1 == dimension ? 0 : axes[i - 1] + 1;
      }
      for (var i = 0; i < points; i++) {
        for (var j = 0; j < dimension; j++) {
          final a = axes[j];
          final bits = bitLength - levels[a];
          point[a] = base[a] + (bits == 0 ? 0 : remainingBits.take(bits));
        }
        emit(point);
      }
      continue;
    }

    final remaining = bitLength - level;
    final number = numbers.take(_highestBit(points));
    var first = points ~/ 2;
    if (first < number) _fail('a split with more points than there are');
    first -= number;
    var second = points - first;
    if (first != second && halfBits.next() == 0) {
      final swap = first;
      first = second;
      second = swap;
    }
    undo
      ..add(depth)
      ..add(axis)
      ..add(levels[axis])
      ..add(base[axis]);
    levels[axis] += 1;
    base[axis] += _pow2[remaining - 1];
    if (first > 0) {
      stack
        ..add(first)
        ..add(axis)
        ..add(depth);
    }
    if (second > 0) {
      stack
        ..add(second)
        ..add(axis)
        ..add(depth + 1);
    }
    depth++;
  }
  if (written != count) _fail('$written points instead of $count');
  return out;
}

class _Description {
  _Description(
    this.type,
    this.dataType,
    this.components,
    this.normalized,
    this.uniqueId,
  );

  final int type, dataType, components, uniqueId;
  final bool normalized;

  bool get isSigned =>
      dataType == DracoDataType.int8 ||
      dataType == DracoDataType.int16 ||
      dataType == DracoDataType.int32;

  bool get isUnsigned =>
      dataType == DracoDataType.uint8 ||
      dataType == DracoDataType.uint16 ||
      dataType == DracoDataType.uint32;
}

/// Decodes a Draco stream that holds a point cloud.
///
/// Read is what point cloud tilers write (Cesium ion among them): version
/// 2.3 of the bitstream, with the points stored as a k-d tree. The other
/// way to store points (one attribute after the other) and streams with
/// metadata are not read.
///
/// Throws a [FormatException] for anything else and for damaged streams.
DracoPointCloud decodeDracoPointCloud(Uint8List bytes) {
  final reader = _Reader(bytes);
  if (bytes.length < 11 || String.fromCharCodes(bytes, 0, 5) != 'DRACO') {
    _fail('not a Draco stream');
  }
  reader.position = 5;
  final major = reader.u8(), minor = reader.u8();
  final geometry = reader.u8(), method = reader.u8();
  final flags = reader.u16();
  if (geometry != 0) _fail('the stream holds a mesh');
  if (major != 2 || minor < 3) {
    _fail('version $major.$minor of the bitstream is not read');
  }
  if (method != 1) {
    _fail('points stored one attribute after the other are not read');
  }
  if (flags & 0x8000 != 0) _fail('streams with metadata are not read');

  final count = reader.i32();
  if (count < 0) _fail('a negative number of points');
  // A guard against absurd numbers; real tiles hold thousands of points.
  if (count > 1 << 25) _fail('$count points are too many');
  final decoders = reader.u8();
  final groups = <List<_Description>>[];
  for (var d = 0; d < decoders; d++) {
    final attributes = reader.varint();
    if (attributes == 0 || attributes > reader.remaining) {
      _fail('a wrong number of attributes');
    }
    final group = <_Description>[];
    for (var i = 0; i < attributes; i++) {
      final type = reader.u8(), dataType = reader.u8();
      final components = reader.u8();
      final normalized = reader.u8() > 0;
      final uniqueId = reader.varint();
      if (components == 0) _fail('an attribute without numbers');
      group.add(_Description(type, dataType, components, normalized, uniqueId));
    }
    groups.add(group);
  }

  final attributes = <DracoPointAttribute>[];
  for (final group in groups) {
    final level = reader.u8();
    if (level > 6) _fail('compression level $level');
    var dimension = 0;
    for (final attribute in group) {
      if (!attribute.isSigned &&
          !attribute.isUnsigned &&
          attribute.dataType != DracoDataType.float32) {
        _fail('numbers of kind ${attribute.dataType} are not read');
      }
      dimension += attribute.components;
    }
    if (count * dimension > 1 << 27) _fail('too many numbers to hold');
    final tree = _decodeTree(reader, level, dimension, count);

    // What turns the whole numbers of the tree back into the attributes:
    // for fractions their lowest value, their range and their precision,
    // then for signed numbers their lowest value.
    final minimums = <_Description, List<double>>{};
    final ranges = <_Description, double>{};
    final precisions = <_Description, int>{};
    for (final attribute in group) {
      if (attribute.dataType != DracoDataType.float32) continue;
      minimums[attribute] = [
        for (var c = 0; c < attribute.components; c++) reader.f32(),
      ];
      ranges[attribute] = reader.f32();
      final bits = reader.u8();
      if (bits > 31) _fail('a precision of $bits bits');
      precisions[attribute] = bits;
    }
    final offsets = <_Description, List<int>>{};
    for (final attribute in group) {
      if (!attribute.isSigned) continue;
      offsets[attribute] = [
        for (var c = 0; c < attribute.components; c++) reader.signedVarint(),
      ];
    }

    var first = 0;
    for (final attribute in group) {
      final n = attribute.components;
      final List<num> values;
      if (attribute.dataType == DracoDataType.float32) {
        final largest = _pow2[precisions[attribute]!] - 1;
        final step = largest == 0 ? 0.0 : ranges[attribute]! / largest;
        final minimum = minimums[attribute]!;
        final floats = Float32List(count * n);
        for (var p = 0; p < count; p++) {
          for (var c = 0; c < n; c++) {
            floats[p * n + c] =
                tree[p * dimension + first + c] * step + minimum[c];
          }
        }
        values = floats;
      } else {
        final offset = offsets[attribute];
        // Kept to the width the attribute says it has.
        final mask = switch (attribute.dataType) {
          DracoDataType.int8 || DracoDataType.uint8 => 0xFF,
          DracoDataType.int16 || DracoDataType.uint16 => 0xFFFF,
          _ => 0xFFFFFFFF,
        };
        final whole = offset == null
            ? Uint32List(count * n)
            : Int32List(count * n);
        for (var p = 0; p < count; p++) {
          for (var c = 0; c < n; c++) {
            final value = tree[p * dimension + first + c];
            whole[p * n + c] = offset == null
                ? value & mask
                : value + offset[c];
          }
        }
        values = whole;
      }
      attributes.add(
        DracoPointAttribute(
          type: attribute.type,
          dataType: attribute.dataType,
          components: n,
          normalized: attribute.normalized,
          uniqueId: attribute.uniqueId,
          values: values,
        ),
      );
      first += n;
    }
  }
  return DracoPointCloud(count, attributes);
}
