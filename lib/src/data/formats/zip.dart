import 'dart:convert';
import 'dart:typed_data';

import 'inflate.dart';

/// Whether [bytes] begin like a zip archive.
bool isZip(List<int> bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x50 &&
    bytes[1] == 0x4B &&
    bytes[2] == 0x03 &&
    bytes[3] == 0x04;

/// A file in a zip archive.
class ZipEntry {
  ZipEntry._(
    this._archive,
    this.name,
    this._flags,
    this._method,
    this._offset,
    this._compressedSize,
    this._size,
  );

  final Uint8List _archive;

  /// The path of the file in the archive, with `/` between folders.
  final String name;

  final int _flags, _method, _offset, _compressedSize, _size;

  /// Whether the entry is a folder.
  bool get isDirectory => name.endsWith('/');

  /// The content of the file. Throws a [FormatException] when it cannot be
  /// read: encrypted, compressed in a way other than DEFLATE, or broken.
  Uint8List read() {
    if (_flags & 1 != 0) {
      throw FormatException('Zip: $name is encrypted');
    }
    final data = ByteData.sublistView(_archive);
    if (_offset + 30 > _archive.length ||
        data.getUint32(_offset, Endian.little) != 0x04034b50) {
      throw FormatException('Zip: the entry of $name is broken');
    }
    final start =
        _offset +
        30 +
        data.getUint16(_offset + 26, Endian.little) +
        data.getUint16(_offset + 28, Endian.little);
    final end = start + _compressedSize;
    if (end > _archive.length) {
      throw FormatException('Zip: $name goes past the end of the archive');
    }
    return switch (_method) {
      0 => Uint8List.sublistView(_archive, start, end),
      8 => inflate(_archive, start: start, end: end, sizeHint: _size),
      _ => throw FormatException(
        'Zip: $name is compressed with method $_method, which is not read',
      ),
    };
  }

  @override
  String toString() => 'ZipEntry($name)';
}

/// The files of the zip archive [bytes], read from its central directory.
/// Throws a [FormatException] when [bytes] is not a zip archive, or one
/// in the ZIP64 format.
List<ZipEntry> readZip(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  // The end record: 22 bytes and a comment of up to 65535.
  var record = -1;
  for (
    var i = bytes.length - 22;
    i >= 0 && i >= bytes.length - 22 - 0xFFFF;
    i--
  ) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      record = i;
      break;
    }
  }
  if (record < 0) {
    throw const FormatException(
      'Not a zip archive, or a broken one: it has no central directory',
    );
  }
  final count = data.getUint16(record + 10, Endian.little);
  var at = data.getUint32(record + 16, Endian.little);
  if (count == 0xFFFF || at == 0xFFFFFFFF) {
    throw const FormatException('Zip: ZIP64 archives are not read');
  }
  final entries = <ZipEntry>[];
  for (var k = 0; k < count; k++) {
    if (at + 46 > bytes.length ||
        data.getUint32(at, Endian.little) != 0x02014b50) {
      throw const FormatException('Zip: the central directory is broken');
    }
    final flags = data.getUint16(at + 8, Endian.little);
    final method = data.getUint16(at + 10, Endian.little);
    final compressedSize = data.getUint32(at + 20, Endian.little);
    final size = data.getUint32(at + 24, Endian.little);
    final nameLength = data.getUint16(at + 28, Endian.little);
    final extraLength = data.getUint16(at + 30, Endian.little);
    final commentLength = data.getUint16(at + 32, Endian.little);
    final offset = data.getUint32(at + 42, Endian.little);
    if (at + 46 + nameLength > bytes.length) {
      throw const FormatException('Zip: the central directory is broken');
    }
    if (compressedSize == 0xFFFFFFFF || offset == 0xFFFFFFFF) {
      throw const FormatException('Zip: ZIP64 archives are not read');
    }
    final nameBytes = Uint8List.sublistView(
      bytes,
      at + 46,
      at + 46 + nameLength,
    );
    // Names are UTF-8 when the archive says so, else in the code page of
    // DOS, which agrees with Latin-1 for the usual names.
    final name = flags & 0x800 != 0
        ? utf8.decode(nameBytes, allowMalformed: true)
        : latin1.decode(nameBytes);
    entries.add(
      ZipEntry._(bytes, name, flags, method, offset, compressedSize, size),
    );
    at += 46 + nameLength + extraLength + commentLength;
  }
  return entries;
}
