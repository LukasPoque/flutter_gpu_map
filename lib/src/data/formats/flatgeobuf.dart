import 'dart:convert';
import 'dart:typed_data';

import '../../geo/lat_lng.dart';
import '../map_feature.dart';
import 'crs.dart';
import 'feature_parts.dart';

/// Reads a FlatGeobuf file; see `MapFeature.fromFlatGeobuf`.
///
/// The format (https://github.com/flatgeobuf/flatgeobuf): 8 magic bytes, the
/// size of the header and the header (a FlatBuffers table), an optional
/// spatial index, then the features, each its size and a FlatBuffers
/// table.
List<MapFeature> readFlatGeobuf(Uint8List bytes) {
  if (bytes.length < 12 ||
      bytes[0] != 0x66 ||
      bytes[1] != 0x67 ||
      bytes[2] != 0x62 ||
      bytes[4] != 0x66 ||
      bytes[5] != 0x67 ||
      bytes[6] != 0x62) {
    throw const FormatException(
      'Not FlatGeobuf: the file does not begin with "fgb"',
    );
  }
  if (bytes[3] != 3) {
    throw FormatException(
      'FlatGeobuf: version ${bytes[3]} is not read, only version 3',
    );
  }
  final data = ByteData.sublistView(bytes);
  final headerSize = data.getUint32(8, Endian.little);
  if (12 + headerSize > bytes.length) {
    throw const FormatException('FlatGeobuf: the header is cut off');
  }
  final _Table header;
  final int type;
  final List<(String, int)> columns;
  final int count, nodeSize;
  try {
    header = _Table.root(ByteData.sublistView(bytes, 12, 12 + headerSize));
    type = header.u8(2);
    columns = _columns(header.tables(7));
    count = header.u64(8);
    nodeSize = header.u16(9, 16);
    _checkCrs(header.table(10));
    final envelope = header.doubles(1);
    if (header.table(10) == null && envelope != null && envelope.length >= 4) {
      checkDegrees(
        envelope[0],
        envelope[1],
        envelope[2],
        envelope[3],
        'The FlatGeobuf file',
      );
    }
  } on ArgumentError {
    // A read past the end: a RangeError on native platforms, an
    // ArgumentError on the web.
    throw const FormatException('FlatGeobuf: the header is broken');
  }

  var position = 12 + headerSize;
  if (nodeSize > 0 && count > 0) position += _indexSize(count, nodeSize);
  final out = <MapFeature>[];
  while (position + 4 <= bytes.length) {
    final size = data.getUint32(position, Endian.little);
    position += 4;
    // A feature cut off ends the file.
    if (size == 0 || position + size > bytes.length) break;
    try {
      final feature = _Table.root(
        ByteData.sublistView(bytes, position, position + size),
      );
      final featureColumns = switch (feature.tables(2)) {
        final own? => _columns(own),
        null => columns,
      };
      final parts = FeatureParts();
      if (feature.table(0) case final geometry?) {
        _geometry(geometry, type == 0 ? geometry.u8(6) : type, parts);
      }
      parts.addTo(out, _properties(feature.bytes(1), featureColumns));
    } on ArgumentError {
      // A broken feature is left out: one that is read past its end.
    } on FormatException {
      // So is one with broken properties.
    }
    position += size;
  }
  return out;
}

/// The size in bytes of the packed Hilbert R-tree of [count] features in
/// nodes of [nodeSize].
int _indexSize(int count, int nodeSize) {
  final size = nodeSize.clamp(2, 65535);
  var n = count, nodes = n;
  do {
    n = (n + size - 1) ~/ size;
    nodes += n;
  } while (n != 1);
  return nodes * 40;
}

List<(String, int)> _columns(List<_Table>? tables) => [
  for (final column in tables ?? const <_Table>[])
    (column.string(0) ?? '', column.u8(1)),
];

void _checkCrs(_Table? crs) {
  if (crs == null) return;
  const what = 'The FlatGeobuf file';
  final wkt = crs.string(4);
  if (wkt != null && wkt.trim().isNotEmpty) {
    checkGeographicWkt(wkt, what);
    return;
  }
  checkGeographicCode(crs.string(0), crs.i32(1), crs.string(5), what);
}

/// Geometry types, as in WKB.
const _point = 1,
    _lineString = 2,
    _polygon = 3,
    _multiPoint = 4,
    _multiLineString = 5,
    _multiPolygon = 6,
    _collection = 7;

void _geometry(_Table geometry, int type, FeatureParts parts) {
  final xy = geometry.doubles(1) ?? Float64List(0);
  List<LatLng> points(int from, int to) => [
    for (var i = from; i < to; i++)
      // An empty point is written as NaN.
      if (xy[i * 2].isFinite && xy[i * 2 + 1].isFinite)
        LatLng(xy[i * 2 + 1], xy[i * 2]),
  ];
  // The ends of the lines or rings, in points; none for a single one.
  List<List<LatLng>> pieces() {
    final ends = geometry.uints(0);
    final count = xy.length ~/ 2;
    if (ends == null || ends.isEmpty) return [points(0, count)];
    var start = 0;
    return [
      for (final end in ends)
        if (end > start && end <= count) points(start, start = end),
    ];
  }

  switch (type) {
    case _point || _multiPoint:
      parts.points.addAll(points(0, xy.length ~/ 2));
    case _lineString || _multiLineString:
      pieces().forEach(parts.addLine);
    case _polygon:
      parts.addPolygon(pieces());
    case _multiPolygon:
      for (final polygon in geometry.tables(7) ?? const <_Table>[]) {
        _geometry(polygon, _polygon, parts);
      }
    case _collection:
      for (final part in geometry.tables(7) ?? const <_Table>[]) {
        _geometry(part, part.u8(6), parts);
      }
    // Curves, surfaces and triangles are not read.
  }
}

Map<String, Object?> _properties(
  Uint8List? bytes,
  List<(String, int)> columns,
) {
  if (bytes == null) return const {};
  final data = ByteData.sublistView(bytes);
  final out = <String, Object?>{};
  var p = 0;
  Uint8List content() {
    final length = data.getUint32(p, Endian.little);
    final value = Uint8List.sublistView(bytes, p + 4, p + 4 + length);
    p += 4 + length;
    return value;
  }

  while (p + 2 <= bytes.length) {
    final index = data.getUint16(p, Endian.little);
    p += 2;
    if (index >= columns.length) {
      throw const FormatException('FlatGeobuf: a property without a column');
    }
    final (name, type) = columns[index];
    final Object? value;
    switch (type) {
      case 0: // Byte
        value = data.getInt8(p);
        p += 1;
      case 1: // UByte
        value = data.getUint8(p);
        p += 1;
      case 2: // Bool
        value = data.getUint8(p) != 0;
        p += 1;
      case 3: // Short
        value = data.getInt16(p, Endian.little);
        p += 2;
      case 4: // UShort
        value = data.getUint16(p, Endian.little);
        p += 2;
      case 5: // Int
        value = data.getInt32(p, Endian.little);
        p += 4;
      case 6: // UInt
        value = data.getUint32(p, Endian.little);
        p += 4;
      case 7: // Long
        value = _int64(data, p);
        p += 8;
      case 8: // ULong
        value = _uint64(data, p);
        p += 8;
      case 9: // Float
        value = data.getFloat32(p, Endian.little);
        p += 4;
      case 10: // Double
        value = data.getFloat64(p, Endian.little);
        p += 8;
      case 11: // String
        value = utf8.decode(content(), allowMalformed: true);
      case 12: // Json
        final text = utf8.decode(content(), allowMalformed: true);
        try {
          value = jsonDecode(text);
        } on FormatException {
          out[name] = text;
          continue;
        }
      case 13: // DateTime
        final text = utf8.decode(content(), allowMalformed: true);
        value = DateTime.tryParse(text) ?? text;
      case 14: // Binary
        value = Uint8List.fromList(content());
      default:
        throw const FormatException('FlatGeobuf: a column of unknown type');
    }
    out[name] = value;
  }
  return out;
}

// 64-bit integers from two halves: ByteData has no getInt64 on the web.
int _uint64(ByteData data, int at) =>
    data.getUint32(at + 4, Endian.little) * 0x100000000 +
    data.getUint32(at, Endian.little);

int _int64(ByteData data, int at) =>
    data.getInt32(at + 4, Endian.little) * 0x100000000 +
    data.getUint32(at, Endian.little);

/// A table of a FlatBuffers buffer: a position, and the vtable that says
/// where its fields are.
class _Table {
  _Table(this._data, this._at) {
    _vtable = _at - _data.getInt32(_at, Endian.little);
    _vtableSize = _data.getUint16(_vtable, Endian.little);
  }

  /// The root table of the buffer [data].
  factory _Table.root(ByteData data) =>
      _Table(data, data.getUint32(0, Endian.little));

  final ByteData _data;
  final int _at;
  late final int _vtable, _vtableSize;

  /// Where field [index] is, or 0 when it is not there.
  int _field(int index) {
    final entry = 4 + 2 * index;
    if (entry + 2 > _vtableSize) return 0;
    final offset = _data.getUint16(_vtable + entry, Endian.little);
    return offset == 0 ? 0 : _at + offset;
  }

  /// Where the object that field [index] points to is, or 0.
  int _target(int index) {
    final field = _field(index);
    return field == 0 ? 0 : field + _data.getUint32(field, Endian.little);
  }

  int u8(int index, [int fallback = 0]) {
    final field = _field(index);
    return field == 0 ? fallback : _data.getUint8(field);
  }

  int u16(int index, [int fallback = 0]) {
    final field = _field(index);
    return field == 0 ? fallback : _data.getUint16(field, Endian.little);
  }

  int i32(int index, [int fallback = 0]) {
    final field = _field(index);
    return field == 0 ? fallback : _data.getInt32(field, Endian.little);
  }

  int u64(int index) {
    final field = _field(index);
    return field == 0 ? 0 : _uint64(_data, field);
  }

  String? string(int index) {
    final bytes = this.bytes(index);
    return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
  }

  /// A vector of bytes.
  Uint8List? bytes(int index) {
    final at = _target(index);
    if (at == 0) return null;
    final length = _data.getUint32(at, Endian.little);
    return Uint8List.sublistView(_data, at + 4, at + 4 + length);
  }

  Float64List? doubles(int index) {
    final at = _target(index);
    if (at == 0) return null;
    final length = _data.getUint32(at, Endian.little);
    // Checked before the list is made: a broken length could ask for
    // gigabytes.
    if (at + 4 + length * 8 > _data.lengthInBytes) {
      throw RangeError('FlatGeobuf: a vector goes past the end');
    }
    final out = Float64List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _data.getFloat64(at + 4 + i * 8, Endian.little);
    }
    return out;
  }

  List<int>? uints(int index) {
    final at = _target(index);
    if (at == 0) return null;
    final length = _data.getUint32(at, Endian.little);
    return [
      for (var i = 0; i < length; i++)
        _data.getUint32(at + 4 + i * 4, Endian.little),
    ];
  }

  _Table? table(int index) {
    final at = _target(index);
    return at == 0 ? null : _Table(_data, at);
  }

  List<_Table>? tables(int index) {
    final at = _target(index);
    if (at == 0) return null;
    final length = _data.getUint32(at, Endian.little);
    return [
      for (var i = 0; i < length; i++)
        _Table(
          _data,
          at + 4 + i * 4 + _data.getUint32(at + 4 + i * 4, Endian.little),
        ),
    ];
  }
}
