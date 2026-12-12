import 'dart:convert';
import 'dart:typed_data';

/// A minimal forward-only Protocol Buffers reader over a byte buffer.
///
/// Only what the Mapbox Vector Tile format needs: varints, length-delimited
/// fields, fixed 32/64-bit floats, and packed varint arrays. Arithmetic stays
/// inside 53 bits so the same code runs when compiled to JavaScript.
class PbfReader {
  /// Reads [bytes] from [start] up to (not including) [end].
  PbfReader(this.bytes, [this.pos = 0, int? end])
    : end = end ?? bytes.length,
      _data = ByteData.sublistView(bytes);

  /// The underlying buffer.
  final Uint8List bytes;
  final ByteData _data;

  /// The current read offset.
  int pos;

  /// The offset one past the last readable byte.
  final int end;

  /// The field number of the tag read by the last [nextField] call.
  int field = 0;

  /// The wire type of the tag read by the last [nextField] call.
  int wireType = 0;

  /// Advances to the next field tag. Returns false at the end of the message.
  bool nextField() {
    if (pos >= end) return false;
    final tag = readVarint();
    field = tag >> 3;
    wireType = tag & 0x7;
    return true;
  }

  /// Reads an unsigned base-128 varint.
  int readVarint() {
    var result = 0;
    var multiplier = 1;
    for (var i = 0; i < 10; i++) {
      final b = bytes[pos++];
      // Multiply rather than shift: shifts are 32-bit on the web.
      result += (b & 0x7f) * multiplier;
      if (b < 0x80) return result;
      multiplier *= 128;
    }
    throw const FormatException('Malformed varint in vector tile');
  }

  /// Reads a zigzag-encoded signed varint.
  int readSVarint() => zigZagDecode(readVarint());

  /// Decodes a zigzag-encoded unsigned value to its signed value.
  static int zigZagDecode(int n) => n.isEven ? n ~/ 2 : -((n + 1) ~/ 2);

  /// Reads a little-endian 32-bit float.
  double readFloat() {
    final v = _data.getFloat32(pos, Endian.little);
    pos += 4;
    return v;
  }

  /// Reads a little-endian 64-bit float.
  double readDouble() {
    final v = _data.getFloat64(pos, Endian.little);
    pos += 8;
    return v;
  }

  /// Reads a length-delimited UTF-8 string.
  String readString() {
    final length = readVarint();
    final s = utf8.decode(
      Uint8List.sublistView(bytes, pos, pos + length),
      allowMalformed: true,
    );
    pos += length;
    return s;
  }

  /// Returns a reader over the next length-delimited sub-message and skips
  /// this reader past it.
  PbfReader readMessage() {
    final length = readVarint();
    final sub = PbfReader(bytes, pos, pos + length);
    pos += length;
    return sub;
  }

  /// Reads a packed repeated varint field (or a single unpacked value).
  List<int> readPackedVarint() {
    if (wireType != 2) return [readVarint()];
    final length = readVarint();
    final stop = pos + length;
    final out = <int>[];
    while (pos < stop) {
      out.add(readVarint());
    }
    return out;
  }

  /// Skips the value of the field whose tag was just read.
  void skip() {
    switch (wireType) {
      case 0:
        readVarint();
      case 1:
        pos += 8;
      case 2:
        pos += readVarint();
      case 5:
        pos += 4;
      default:
        throw FormatException('Unsupported protobuf wire type $wireType');
    }
  }
}
