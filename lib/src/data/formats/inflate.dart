import 'dart:math' as math;
import 'dart:typed_data';

/// Decompresses raw DEFLATE data (RFC 1951), as zip archives hold it, from
/// [start] to [end] of [input]. [sizeHint] is the size of the result, when
/// it is known; it is not trusted beyond what the data can make.
///
/// Written in Dart so that it works the same on every platform and without
/// waiting: the platforms' own decoders are `dart:io` on one side and an
/// asynchronous stream of the browser on the other. Throws a
/// [FormatException] when the data is broken.
Uint8List inflate(
  Uint8List input, {
  int start = 0,
  int? end,
  int sizeHint = 0,
}) {
  final inflater = _Inflater(input, start, end ?? input.length, sizeHint);
  inflater.run();
  return Uint8List.sublistView(inflater.out, 0, inflater.length);
}

/// A canonical Huffman code: how many codes each length has, and the
/// symbols in the order of their codes.
class _Huffman {
  _Huffman(List<int> lengths) : symbols = Int16List(lengths.length) {
    for (final length in lengths) {
      counts[length]++;
    }
    var left = 1;
    for (var length = 1; length <= 15; length++) {
      left = (left << 1) - counts[length];
      if (left < 0) throw const FormatException('Deflate: a broken code');
    }
    final offsets = Int16List(16);
    for (var length = 1; length < 15; length++) {
      offsets[length + 1] = offsets[length] + counts[length];
    }
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      final length = lengths[symbol];
      if (length != 0) symbols[offsets[length]++] = symbol;
    }
  }

  final counts = Int16List(16);
  final Int16List symbols;
}

const _lengthBase = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, //
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
];
const _lengthExtra = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, //
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
];
const _distanceBase = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, //
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
  16385, 24577,
];
const _distanceExtra = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, //
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
];

/// The order in which a dynamic block gives the lengths of the code
/// lengths.
const _lengthOrder = [
  16,
  17,
  18,
  0,
  8,
  7,
  9,
  6,
  10,
  5,
  11,
  4,
  12,
  3,
  13,
  2,
  14,
  1,
  15,
];

final _fixedLiterals = _Huffman([
  for (var i = 0; i < 288; i++)
    i < 144
        ? 8
        : i < 256
        ? 9
        : i < 280
        ? 7
        : 8,
]);
final _fixedDistances = _Huffman(List.filled(30, 5));

class _Inflater {
  _Inflater(this.input, this.position, this.end, int sizeHint)
    : out = Uint8List(_firstSize(sizeHint, end - position));

  /// The room made for the result at first: [sizeHint], but no more than
  /// [length] bytes of DEFLATE data can make (1032 bytes of one at most)
  /// and no more than 64 MiB. The size comes from the archive, and a broken
  /// one may claim gigabytes; more room is made when it is needed.
  static int _firstSize(int sizeHint, int length) {
    if (sizeHint <= 0) return 1 << 16;
    return math.min(sizeHint, math.min(length * 1032 + 1024, 1 << 26));
  }

  final Uint8List input;
  int position;
  final int end;

  /// Bits read from the input and not used yet, the next one lowest.
  int _bits = 0;
  int _bitCount = 0;

  Uint8List out;
  int length = 0;

  Never _fail(String message) => throw FormatException('Deflate: $message');

  int _read(int count) {
    var bits = _bits;
    while (_bitCount < count) {
      if (position >= end) _fail('the data ends too early');
      bits |= input[position++] << _bitCount;
      _bitCount += 8;
    }
    _bits = bits >> count;
    _bitCount -= count;
    return bits & ((1 << count) - 1);
  }

  void _reserve(int more) {
    if (length + more <= out.length) return;
    var size = out.length * 2;
    while (size < length + more) {
      size *= 2;
    }
    out = Uint8List(size)..setRange(0, length, out);
  }

  void run() {
    var last = false;
    while (!last) {
      last = _read(1) == 1;
      switch (_read(2)) {
        case 0:
          _stored();
        case 1:
          _codes(_fixedLiterals, _fixedDistances);
        case 2:
          _dynamic();
        default:
          _fail('a block of an unknown type');
      }
    }
  }

  void _stored() {
    // The rest of the byte is padding.
    _bits = 0;
    _bitCount = 0;
    if (position + 4 > end) _fail('the data ends too early');
    final size = input[position] | input[position + 1] << 8;
    final check = input[position + 2] | input[position + 3] << 8;
    if (size != (~check & 0xFFFF)) _fail('a stored block of a broken size');
    position += 4;
    if (position + size > end) _fail('the data ends too early');
    _reserve(size);
    out.setRange(length, length + size, input, position);
    length += size;
    position += size;
  }

  void _dynamic() {
    final literalCount = _read(5) + 257;
    final distanceCount = _read(5) + 1;
    final codeCount = _read(4) + 4;
    if (literalCount > 286 || distanceCount > 30) _fail('too many codes');
    final codeLengths = List.filled(19, 0);
    for (var i = 0; i < codeCount; i++) {
      codeLengths[_lengthOrder[i]] = _read(3);
    }
    final lengthCode = _Huffman(codeLengths);
    final lengths = List.filled(literalCount + distanceCount, 0);
    var i = 0;
    while (i < lengths.length) {
      final symbol = _decode(lengthCode);
      if (symbol < 16) {
        lengths[i++] = symbol;
        continue;
      }
      var value = 0;
      int repeat;
      if (symbol == 16) {
        if (i == 0) _fail('a repeat without a length before it');
        value = lengths[i - 1];
        repeat = 3 + _read(2);
      } else if (symbol == 17) {
        repeat = 3 + _read(3);
      } else {
        repeat = 11 + _read(7);
      }
      if (i + repeat > lengths.length) _fail('too many code lengths');
      for (var k = 0; k < repeat; k++) {
        lengths[i++] = value;
      }
    }
    if (lengths[256] == 0) _fail('a block without an end');
    _codes(
      _Huffman(lengths.sublist(0, literalCount)),
      _Huffman(lengths.sublist(literalCount)),
    );
  }

  int _decode(_Huffman code) {
    var bits = _bits, left = _bitCount;
    var value = 0, first = 0, index = 0;
    final counts = code.counts;
    for (var length = 1; length <= 15; length++) {
      if (left == 0) {
        if (position >= end) _fail('the data ends too early');
        bits = input[position++];
        left = 8;
      }
      value |= bits & 1;
      bits >>= 1;
      left--;
      final count = counts[length];
      if (value - first < count) {
        _bits = bits;
        _bitCount = left;
        return code.symbols[index + value - first];
      }
      index += count;
      first = (first + count) << 1;
      value <<= 1;
    }
    _fail('a code that is not defined');
  }

  void _codes(_Huffman literals, _Huffman distances) {
    while (true) {
      final symbol = _decode(literals);
      if (symbol < 256) {
        if (length == out.length) _reserve(1);
        out[length++] = symbol;
        continue;
      }
      if (symbol == 256) return;
      final lengthIndex = symbol - 257;
      if (lengthIndex >= 29) _fail('a length that is not defined');
      final size = _lengthBase[lengthIndex] + _read(_lengthExtra[lengthIndex]);
      final distanceIndex = _decode(distances);
      if (distanceIndex >= 30) _fail('a distance that is not defined');
      final distance =
          _distanceBase[distanceIndex] + _read(_distanceExtra[distanceIndex]);
      if (distance > length) _fail('a distance before the start');
      _reserve(size);
      final buffer = out;
      // The copy may overlap what it writes: one byte at a time.
      for (var k = 0; k < size; k++) {
        buffer[length] = buffer[length - distance];
        length++;
      }
    }
  }
}
