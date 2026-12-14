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

class _Pbf {
  final BytesBuilder _out = BytesBuilder(copy: false);

  // By division, so that it holds on the web too, where shifts are 32 bits.
  void varint(int value) {
    var v = value;
    while (v >= 0x80) {
      _out.addByte((v % 0x80) | 0x80);
      v = v ~/ 0x80;
    }
    _out.addByte(v);
  }

  void intField(int field, int value) {
    varint(field << 3);
    varint(value);
  }

  void bytesField(int field, List<int> bytes) {
    varint((field << 3) | 2);
    varint(bytes.length);
    _out.add(bytes);
  }

  void doubleField(int field, double value) {
    varint((field << 3) | 1);
    _out.add(
      (ByteData(8)..setFloat64(0, value, Endian.little)).buffer.asUint8List(),
    );
  }

  Uint8List take() => _out.toBytes();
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

List<int> _geometry(TileFeature feature) {
  final out = _Pbf();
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
  return out.take();
}

/// Writes [features] as a vector tile (Mapbox Vector Tile format) with one
/// layer named [layer], or null when there are none.
Uint8List? encodeVectorTile(
  List<TileFeature> features, {
  String layer = '',
  int extent = 4096,
}) {
  if (features.isEmpty) return null;
  final body = _Pbf()
    ..intField(15, 2)
    ..bytesField(1, utf8.encode(layer));
  final keys = <String, int>{};
  final values = <Object, int>{};
  final valueBytes = <Uint8List>[];
  for (final feature in features) {
    final tags = _Pbf();
    for (final entry in feature.properties.entries) {
      final value = entry.value;
      if (value == null) continue;
      tags.varint(keys[entry.key] ??= keys.length);
      // 1 and 1.0 are different values of a tile, and equal keys of a map.
      final key = (value.runtimeType, value);
      var index = values[key];
      if (index == null) {
        index = values[key] = valueBytes.length;
        valueBytes.add(_value(value));
      }
      tags.varint(index);
    }
    final message = _Pbf();
    final id = feature.id;
    if (id != null && id >= 0) message.intField(1, id);
    message
      ..bytesField(2, tags.take())
      ..intField(3, feature.type.index)
      ..bytesField(4, _geometry(feature));
    body.bytesField(2, message.take());
  }
  for (final key in keys.keys) {
    body.bytesField(3, utf8.encode(key));
  }
  for (final value in valueBytes) {
    body.bytesField(4, value);
  }
  body.intField(5, extent);
  return (_Pbf()..bytesField(3, body.take())).take();
}
