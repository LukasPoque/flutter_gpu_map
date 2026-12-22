import 'dart:convert';
import 'dart:typed_data';

import 'vector_tile.dart';

/// A feature to write into a vector tile.
class TileFeature {
  /// Creates a feature. [paths] are as [MvtFeature.decodeGeometry] returns
  /// them: interleaved `x, y` in the tile's extent, one path with every
  /// point, one path per line, or one per ring (exterior rings clockwise on
  /// screen, holes the other way around, neither closed).
  TileFeature(this.type, this.paths, {this.properties = const {}, this.id});

  /// The kind of geometry.
  final GeometryType type;

  /// The geometry.
  final List<Int32List> paths;

  /// The properties. Texts, numbers and booleans are kept as they are;
  /// anything else is written as its JSON text.
  final Map<String, Object?> properties;

  /// The feature id, if it has one (not negative).
  final int? id;
}

/// Bytes that grow, written as protobuf. Written to directly: a tile of
/// own data may have tens of thousands of features.
class _Pbf {
  Uint8List _bytes = Uint8List(256);
  int length = 0;

  void clear() => length = 0;

  void _room(int more) {
    final needed = length + more;
    if (needed <= _bytes.length) return;
    var size = _bytes.length * 2;
    while (size < needed) {
      size *= 2;
    }
    _bytes = Uint8List(size)..setRange(0, length, _bytes);
  }

  // By division, so that it holds on the web too, where shifts are 32 bits.
  void varint(int value) {
    // A number of 64 bits takes ten bytes.
    _room(10);
    var v = value;
    while (v >= 0x80) {
      _bytes[length++] = (v % 0x80) | 0x80;
      v = v ~/ 0x80;
    }
    _bytes[length++] = v;
  }

  void intField(int field, int value) {
    varint(field << 3);
    varint(value);
  }

  void bytesField(int field, List<int> bytes) {
    varint((field << 3) | 2);
    varint(bytes.length);
    _room(bytes.length);
    _bytes.setRange(length, length + bytes.length, bytes);
    length += bytes.length;
  }

  void field(int field, _Pbf message) {
    varint((field << 3) | 2);
    varint(message.length);
    _room(message.length);
    _bytes.setRange(length, length + message.length, message._bytes);
    length += message.length;
  }

  void doubleField(int field, double value) {
    varint((field << 3) | 1);
    _room(8);
    ByteData.sublistView(_bytes).setFloat64(length, value, Endian.little);
    length += 8;
  }

  /// A copy of what was written.
  Uint8List take() => _bytes.sublist(0, length);
}

int _zigzag(int n) => n < 0 ? -2 * n - 1 : 2 * n;

Uint8List _value(Object value) {
  final out = _Pbf();
  switch (value) {
    case final String text:
      out.bytesField(1, utf8.encode(text));
    case final bool flag:
      out.intField(7, flag ? 1 : 0);
    // Whole numbers that fit everywhere as such, the rest as doubles.
    case final int number when number.abs() < 0x40000000:
      out.intField(6, _zigzag(number));
    case final num number:
      out.doubleField(3, number.toDouble());
    default:
      out.bytesField(1, utf8.encode(jsonEncode(value)));
  }
  return out.take();
}

void _geometry(TileFeature feature, _Pbf out) {
  var cx = 0, cy = 0;
  void point(Int32List path, int i) {
    final x = path[i], y = path[i + 1];
    out
      ..varint(_zigzag(x - cx))
      ..varint(_zigzag(y - cy));
    cx = x;
    cy = y;
  }

  for (final path in feature.paths) {
    final count = path.length ~/ 2;
    if (count == 0) continue;
    if (feature.type == GeometryType.point) {
      // One move per point.
      out.varint(1 | (count << 3));
      for (var i = 0; i < count; i++) {
        point(path, i * 2);
      }
      continue;
    }
    out.varint(1 | (1 << 3));
    point(path, 0);
    if (count > 1) {
      out.varint(2 | ((count - 1) << 3));
      for (var i = 1; i < count; i++) {
        point(path, i * 2);
      }
    }
    // Rings are closed by a command of their own.
    if (feature.type == GeometryType.polygon) out.varint(7 | (1 << 3));
  }
}

/// Writes [features] as a vector tile (Mapbox Vector Tile format) with one
/// layer named [layer], or null when there are none.
Uint8List? encodeVectorTile(
  List<TileFeature> features, {
  String layer = '',
  int extent = 4096,
}) {
  final tile = VectorTileWriter(layer: layer, extent: extent);
  features.forEach(tile.add);
  return tile.finish();
}

/// Writes a vector tile with one layer, a feature at a time.
class VectorTileWriter {
  /// Creates a writer of a tile whose layer is named [layer].
  VectorTileWriter({String layer = '', this.extent = 4096}) {
    _body
      ..intField(15, 2)
      ..bytesField(1, utf8.encode(layer));
  }

  /// The size of the tile in its own units.
  final int extent;

  final _body = _Pbf();
  final _keys = <String, int>{};
  // 1 and 1.0 are different values of a tile, and equal keys of a map.
  final _integers = <int, int>{};
  final _others = <Object, int>{};
  final _values = <Uint8List>[];
  // Used again for every feature.
  final _message = _Pbf(), _tags = _Pbf(), _path = _Pbf();
  bool _empty = true;

  int _indexOf(Object value) {
    final (Map<Object, int> known, Object key) = switch (value) {
      // On the web 1.0 is an int as well, and written as one.
      final int number => (_integers, number),
      final String text => (_others, text),
      _ => (_others, (value.runtimeType, value)),
    };
    final index = known[key];
    if (index != null) return index;
    _values.add(_value(value));
    return known[key] = _values.length - 1;
  }

  /// Adds [feature] to the tile.
  void add(TileFeature feature) {
    _empty = false;
    _tags.clear();
    for (final entry in feature.properties.entries) {
      final value = entry.value;
      if (value == null) continue;
      _tags
        ..varint(_keys[entry.key] ??= _keys.length)
        ..varint(_indexOf(value));
    }
    _path.clear();
    _geometry(feature, _path);
    _message.clear();
    final id = feature.id;
    if (id != null && id >= 0) _message.intField(1, id);
    _message
      ..field(2, _tags)
      ..intField(3, feature.type.index)
      ..field(4, _path);
    _body.field(2, _message);
  }

  /// The bytes of the tile, or null when nothing was added. The writer is
  /// done then.
  Uint8List? finish() {
    if (_empty) return null;
    for (final key in _keys.keys) {
      _body.bytesField(3, utf8.encode(key));
    }
    for (final value in _values) {
      _body.bytesField(4, value);
    }
    _body.intField(5, extent);
    return (_Pbf()..field(3, _body)).take();
  }
}
