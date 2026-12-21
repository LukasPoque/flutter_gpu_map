import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

// A small FlatBuffers writer: enough for the tables of FlatGeobuf. It lays
// the buffer out front to back, every table before what it points to.

/// A value of a table field.
sealed class Fb {
  const Fb();
}

class FbU8 extends Fb {
  const FbU8(this.value);
  final int value;
}

class FbU16 extends Fb {
  const FbU16(this.value);
  final int value;
}

class FbI32 extends Fb {
  const FbI32(this.value);
  final int value;
}

class FbU64 extends Fb {
  const FbU64(this.value);
  final int value;
}

class FbString extends Fb {
  const FbString(this.value);
  final String value;
}

class FbBytes extends Fb {
  const FbBytes(this.value);
  final List<int> value;
}

class FbUints extends Fb {
  const FbUints(this.value);
  final List<int> value;
}

class FbDoubles extends Fb {
  const FbDoubles(this.value);
  final List<double> value;
}

class FbTable extends Fb {
  const FbTable(this.fields);
  final Map<int, Fb> fields;
}

class FbTables extends Fb {
  const FbTables(this.value);
  final List<FbTable> value;
}

class _FbWriter {
  final _out = BytesBuilder();
  final _patches = <(int, Fb)>[];

  int get _length => _out.length;

  void _pad(int alignment, [int shift = 0]) {
    while ((_length + shift) % alignment != 0) {
      _out.addByte(0);
    }
  }

  void _u16(int v) => _out.add([v & 0xFF, v >> 8 & 0xFF]);
  void _u32(int v) =>
      _out.add([v & 0xFF, v >> 8 & 0xFF, v >> 16 & 0xFF, v >> 24 & 0xFF]);

  Uint8List write(FbTable root) {
    _u32(0); // the offset of the root table, patched below
    final rootAt = _table(root);
    final bytes = _out.takeBytes();
    ByteData.sublistView(bytes).setUint32(0, rootAt, Endian.little);
    return bytes;
  }

  /// Writes [table] and everything it points to; returns where it is.
  int _table(FbTable table) {
    final indexes = table.fields.keys.toList()..sort();
    final slots = indexes.isEmpty ? 0 : indexes.last + 1;
    // Each field in an 8-byte slot after the 4 bytes of the vtable offset.
    _pad(4);
    final vtableAt = _length;
    _u16(4 + 2 * slots);
    _u16(4 + 8 * slots);
    for (var i = 0; i < slots; i++) {
      _u16(table.fields.containsKey(i) ? 4 + 8 * i : 0);
    }
    _pad(8, 4);
    final tableAt = _length;
    _u32(tableAt - vtableAt);
    final references = <(int, Fb)>[];
    for (var i = 0; i < slots; i++) {
      final slot = _length;
      final field = table.fields[i];
      final bytes = ByteData(8);
      switch (field) {
        case FbU8(:final value):
          bytes.setUint8(0, value);
        case FbU16(:final value):
          bytes.setUint16(0, value, Endian.little);
        case FbI32(:final value):
          bytes.setInt32(0, value, Endian.little);
        case FbU64(:final value):
          bytes.setUint32(0, value & 0xFFFFFFFF, Endian.little);
          bytes.setUint32(4, value >> 32, Endian.little);
        case null:
          break;
        default:
          references.add((slot, field));
      }
      _out.add(bytes.buffer.asUint8List());
    }
    for (final (slot, field) in references) {
      final at = _reference(field);
      _patches.add((slot, FbU64(at - slot)));
    }
    return tableAt;
  }

  int _reference(Fb field) {
    switch (field) {
      case FbString(:final value):
        _pad(4);
        final at = _length;
        final bytes = utf8.encode(value);
        _u32(bytes.length);
        _out.add(bytes);
        _out.addByte(0);
        return at;
      case FbBytes(:final value):
        _pad(4);
        final at = _length;
        _u32(value.length);
        _out.add(value);
        return at;
      case FbUints(:final value):
        _pad(4);
        final at = _length;
        _u32(value.length);
        value.forEach(_u32);
        return at;
      case FbDoubles(:final value):
        _pad(8, 4);
        final at = _length;
        _u32(value.length);
        final bytes = ByteData(value.length * 8);
        for (var i = 0; i < value.length; i++) {
          bytes.setFloat64(i * 8, value[i], Endian.little);
        }
        _out.add(bytes.buffer.asUint8List());
        return at;
      case FbTable():
        return _table(field);
      case FbTables(:final value):
        _pad(4);
        final at = _length;
        _u32(value.length);
        final slots = [for (var i = 0; i < value.length; i++) at + 4 + i * 4];
        for (var i = 0; i < value.length; i++) {
          _u32(0);
        }
        for (var i = 0; i < value.length; i++) {
          _patches.add((slots[i], FbU64(_table(value[i]) - slots[i])));
        }
        return at;
      default:
        throw ArgumentError(field);
    }
  }

  Uint8List finish(FbTable root) {
    final bytes = write(root);
    final data = ByteData.sublistView(bytes);
    for (final (slot, FbU64(:value)) in _patches.cast<(int, FbU64)>()) {
      data.setUint32(slot, value, Endian.little);
    }
    return bytes;
  }
}

Uint8List flatBuffer(FbTable root) => _FbWriter().finish(root);

// FlatGeobuf.

/// The geometry types of FlatGeobuf.
const point = 1,
    lineString = 2,
    polygon = 3,
    multiPoint = 4,
    multiLineString = 5,
    multiPolygon = 6,
    collection = 7,
    circularString = 8;

/// The column types of FlatGeobuf.
enum Column {
  byte,
  ubyte,
  boolean,
  short,
  ushort,
  int32,
  uint32,
  long,
  ulong,
  float,
  double,
  string,
  json,
  dateTime,
  binary,
}

FbTable geometry({
  List<double> xy = const [],
  List<int>? ends,
  int? type,
  List<FbTable>? parts,
  List<double>? z,
}) => FbTable({
  if (ends != null) 0: FbUints(ends),
  if (xy.isNotEmpty) 1: FbDoubles(xy),
  if (z != null) 2: FbDoubles(z),
  if (type != null) 6: FbU8(type),
  if (parts != null) 7: FbTables(parts),
});

/// The properties of a feature: values by column index.
List<int> properties(List<Column> columns, Map<int, Object> values) {
  final out = BytesBuilder();
  for (final MapEntry(key: index, value: value) in values.entries) {
    final head = ByteData(2)..setUint16(0, index, Endian.little);
    out.add(head.buffer.asUint8List());
    final data = ByteData(8);
    List<int> bytes(int count) => data.buffer.asUint8List(0, count);
    List<int> text(List<int> content) => [
      ...(ByteData(
        4,
      )..setUint32(0, content.length, Endian.little)).buffer.asUint8List(),
      ...content,
    ];
    switch (columns[index]) {
      case Column.byte:
        data.setInt8(0, value as int);
        out.add(bytes(1));
      case Column.ubyte:
        data.setUint8(0, value as int);
        out.add(bytes(1));
      case Column.boolean:
        out.addByte(value == true ? 1 : 0);
      case Column.short:
        data.setInt16(0, value as int, Endian.little);
        out.add(bytes(2));
      case Column.ushort:
        data.setUint16(0, value as int, Endian.little);
        out.add(bytes(2));
      case Column.int32:
        data.setInt32(0, value as int, Endian.little);
        out.add(bytes(4));
      case Column.uint32:
        data.setUint32(0, value as int, Endian.little);
        out.add(bytes(4));
      case Column.long || Column.ulong:
        // In two halves: ByteData has no 64-bit accessors on the web.
        final low = (value as int) & 0xFFFFFFFF;
        data
          ..setUint32(0, low, Endian.little)
          ..setInt32(4, (value - low) ~/ 0x100000000, Endian.little);
        out.add(bytes(8));
      case Column.float:
        data.setFloat32(0, value as double, Endian.little);
        out.add(bytes(4));
      case Column.double:
        data.setFloat64(0, value as double, Endian.little);
        out.add(bytes(8));
      case Column.string || Column.json || Column.dateTime:
        out.add(text(utf8.encode(value as String)));
      case Column.binary:
        out.add(text(value as List<int>));
    }
  }
  return out.takeBytes();
}

/// A FlatGeobuf file.
Uint8List fgb({
  required int type,
  List<(String, Column)> columns = const [],
  required List<(FbTable, List<int>)> features,
  FbTable? crs,
  bool index = false,
  bool countFeatures = true,
  List<double>? envelope,
  bool hasZ = false,
  int majorVersion = 3,
}) {
  final header = flatBuffer(
    FbTable({
      0: const FbString('test'),
      if (envelope != null) 1: FbDoubles(envelope),
      2: FbU8(type),
      if (hasZ) 3: const FbU8(1),
      if (columns.isNotEmpty)
        7: FbTables([
          for (final (name, column) in columns)
            FbTable({0: FbString(name), 1: FbU8(column.index)}),
        ]),
      if (countFeatures) 8: FbU64(features.length),
      // Without an index the size of its nodes is 0.
      9: FbU16(index ? 4 : 0),
      10: ?crs,
    }),
  );
  final out = BytesBuilder()
    ..add([0x66, 0x67, 0x62, majorVersion, 0x66, 0x67, 0x62, 0x00])
    ..add(
      (ByteData(
        4,
      )..setUint32(0, header.length, Endian.little)).buffer.asUint8List(),
    )
    ..add(header);
  if (index) {
    // A packed R-tree of nodes of 4: what the reader has to step over.
    var n = features.length, nodes = n;
    do {
      n = (n + 3) ~/ 4;
      nodes += n;
    } while (n != 1);
    out.add(Uint8List(nodes * 40));
  }
  for (final (geometry, properties) in features) {
    final feature = flatBuffer(
      FbTable({0: geometry, if (properties.isNotEmpty) 1: FbBytes(properties)}),
    );
    out
      ..add(
        (ByteData(
          4,
        )..setUint32(0, feature.length, Endian.little)).buffer.asUint8List(),
      )
      ..add(feature);
  }
  return out.takeBytes();
}

FbTable epsg(int code, {String? wkt}) => FbTable({
  0: const FbString('EPSG'),
  1: FbI32(code),
  if (wkt != null) 4: FbString(wkt),
});

void main() {
  group('MapFeature.fromFlatGeobuf', () {
    const columns = [
      ('byte', Column.byte),
      ('ubyte', Column.ubyte),
      ('bool', Column.boolean),
      ('short', Column.short),
      ('ushort', Column.ushort),
      ('int', Column.int32),
      ('uint', Column.uint32),
      ('long', Column.long),
      ('ulong', Column.ulong),
      ('float', Column.float),
      ('double', Column.double),
      ('name', Column.string),
      ('json', Column.json),
      ('when', Column.dateTime),
      ('blob', Column.binary),
    ];
    final types = [for (final (_, type) in columns) type];

    test('points with a property of every type, after an index', () {
      final bytes = fgb(
        type: point,
        columns: columns,
        index: true,
        crs: epsg(4326),
        envelope: [13, 52, 14, 53],
        features: [
          (
            geometry(xy: [13.3777, 52.5163]),
            properties(types, {
              0: -5,
              1: 200,
              2: true,
              3: -300,
              4: 60000,
              5: -70000,
              6: 3000000000,
              7: -5000000000,
              8: 6000000000,
              9: 0.5,
              10: 1.25,
              11: 'Gate',
              12: '{"a": [1, 2]}',
              13: '2026-05-01T10:00:00Z',
              14: [1, 2, 3],
            }),
          ),
          (geometry(xy: [13.4, 52.52]), properties(types, {11: 'Tower'})),
          (geometry(xy: [13.5, 52.53]), const <int>[]),
        ],
      );
      final features = MapFeature.fromFlatGeobuf(bytes);
      expect(features, hasLength(3));
      final gate = features.first;
      expect(gate.type, GeometryType.point);
      expect(gate.geometry.single.single, const LatLng(52.5163, 13.3777));
      expect(gate.properties, {
        'byte': -5,
        'ubyte': 200,
        'bool': true,
        'short': -300,
        'ushort': 60000,
        'int': -70000,
        'uint': 3000000000,
        'long': -5000000000,
        'ulong': 6000000000,
        'float': 0.5,
        'double': 1.25,
        'name': 'Gate',
        'json': {
          'a': [1, 2],
        },
        'when': DateTime.utc(2026, 5, 1, 10),
        'blob': [1, 2, 3],
      });
      expect(features[1].properties, {'name': 'Tower'});
      expect(features[2].properties, isEmpty);
    });

    test('every kind of geometry, typed per feature', () {
      final bytes = fgb(
        type: 0, // unknown: each feature says
        countFeatures: false,
        hasZ: true,
        features: [
          (
            geometry(type: lineString, xy: [0, 0, 1, 1, 2, 0], z: [5, 6, 7]),
            const [],
          ),
          (
            geometry(
              type: polygon,
              xy: [0, 0, 4, 0, 4, 4, 0, 4, 0, 0, 1, 1, 1, 2, 2, 2, 1, 1],
              ends: [5, 9],
            ),
            const [],
          ),
          (geometry(type: multiPoint, xy: [1, 2, 3, 4]), const []),
          (
            geometry(
              type: multiLineString,
              xy: [0, 0, 1, 1, 5, 5, 6, 6, 7, 7],
              ends: [2, 5],
            ),
            const [],
          ),
          (
            geometry(
              type: multiPolygon,
              parts: [
                geometry(xy: [0, 0, 1, 0, 1, 1, 0, 0]),
                geometry(
                  xy: [5, 5, 9, 5, 9, 9, 5, 5, 6, 5.5, 8, 5.5, 8, 7, 6, 5.5],
                  ends: [4, 8],
                ),
              ],
            ),
            const [],
          ),
          (
            geometry(
              type: collection,
              parts: [
                geometry(type: point, xy: [7, 8]),
                geometry(type: lineString, xy: [7, 8, 9, 9]),
              ],
            ),
            const [],
          ),
          // Curves are not read.
          (geometry(type: circularString, xy: [0, 0, 1, 1, 2, 0]), const []),
          (geometry(type: lineString, xy: [3, 3]), const []),
        ],
      );
      final features = MapFeature.fromFlatGeobuf(bytes);
      expect(features.map((f) => f.type), [
        GeometryType.lineString,
        GeometryType.polygon,
        GeometryType.point,
        GeometryType.lineString,
        GeometryType.polygon,
        GeometryType.point,
        GeometryType.lineString,
      ]);
      expect(features[0].paths.single, const [
        LatLng(0, 0),
        LatLng(1, 1),
        LatLng(0, 2),
      ]);
      expect(features[1].paths, hasLength(2));
      expect(features[1].holes, [1]);
      expect(features[2].geometry.single, const [LatLng(2, 1), LatLng(4, 3)]);
      expect(features[3].paths.map((p) => p.length), [2, 3]);
      expect(features[4].paths, hasLength(3));
      expect(features[4].holes, [2]);
      expect(features[5].geometry.single.single, const LatLng(8, 7));
      expect(features[6].paths.single, hasLength(2));
    });

    test('only longitude and latitude', () {
      List<MapFeature> read(FbTable? crs, {List<double>? envelope}) =>
          MapFeature.fromFlatGeobuf(
            fgb(
              type: point,
              crs: crs,
              envelope: envelope,
              features: [
                (geometry(xy: [1, 2]), const []),
              ],
            ),
          );
      expect(read(null), hasLength(1));
      expect(read(epsg(4326)), hasLength(1));
      expect(read(epsg(4979)), hasLength(1));
      expect(
        read(const FbTable({1: FbI32(4326)})),
        hasLength(1),
        reason: 'no organization means EPSG',
      );
      expect(
        read(const FbTable({0: FbString('OGC'), 5: FbString('CRS84')})),
        hasLength(1),
      );
      expect(
        read(
          epsg(
            0,
            wkt:
                'GEOGCRS["WGS 84",DATUM["World Geodetic System 1984",'
                'ELLIPSOID["WGS 84",6378137,298.257223563]],'
                'CS[ellipsoidal,2],AXIS["latitude",north],'
                'AXIS["longitude",east],UNIT["degree",0.0174532925199433]]',
          ),
        ),
        hasLength(1),
      );
      for (final crs in [
        epsg(3857),
        epsg(25832),
        epsg(
          0,
          wkt:
              'PROJCRS["WGS 84 / Pseudo-Mercator",BASEGEOGCRS["WGS 84"],'
              'CONVERSION["Popular Visualisation Pseudo-Mercator"]]',
        ),
      ]) {
        expect(
          () => read(crs),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('WGS 84'),
            ),
          ),
        );
      }
      // Without a CRS, coordinates far out of range are not degrees.
      expect(
        () => read(null, envelope: [1000000, 6000000, 1100000, 6100000]),
        throwsFormatException,
      );
    });

    test('what is broken', () {
      final good = fgb(
        type: point,
        features: [
          (geometry(xy: [1, 2]), const []),
          (geometry(xy: [3, 4]), const []),
        ],
      );
      // The last feature cut off: the others are read.
      expect(
        MapFeature.fromFlatGeobuf(
          Uint8List.sublistView(good, 0, good.length - 10),
        ),
        hasLength(1),
      );
      expect(
        () => MapFeature.fromFlatGeobuf(Uint8List.fromList(utf8.encode('{}'))),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('FlatGeobuf'),
          ),
        ),
      );
      expect(
        () => MapFeature.fromFlatGeobuf(Uint8List.sublistView(good, 0, 20)),
        throwsFormatException,
      );
      expect(
        () => MapFeature.fromFlatGeobuf(
          fgb(type: point, majorVersion: 2, features: const []),
        ),
        throwsFormatException,
      );
      expect(
        MapFeature.fromFlatGeobuf(fgb(type: point, features: const [])),
        isEmpty,
      );
    });

    // Reads past the end of a buffer throw a RangeError on native
    // platforms and an ArgumentError on the web: both are caught.
    test('a feature with a property cut off is left out', () {
      final features = MapFeature.fromFlatGeobuf(
        fgb(
          type: point,
          columns: [('n', Column.int32)],
          features: [
            // Column 0, then two of the four bytes of an Int.
            (geometry(xy: [13.4, 52.5]), [0, 0, 1, 2]),
            (geometry(xy: [13.5, 52.6]), properties([Column.int32], {0: 7})),
          ],
        ),
      );
      expect(features.single.properties, {'n': 7});
    });

    test('a header that points past its end', () {
      final header = Uint8List.fromList([
        ...[0x66, 0x67, 0x62, 3, 0x66, 0x67, 0x62, 0],
        ...[4, 0, 0, 0],
        // The root table at byte 65535 of a header of four.
        ...[0xFF, 0xFF, 0, 0],
      ]);
      expect(
        () => MapFeature.fromFlatGeobuf(header),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('header'),
          ),
        ),
      );
    });

    test('a vector longer than the file', () {
      final bytes = fgb(
        type: point,
        features: [
          (geometry(xy: [1, 2]), const []),
          (geometry(xy: [3, 4]), const []),
        ],
      );
      // The length of the first vector of coordinates: 2 doubles.
      final data = ByteData.sublistView(bytes);
      var at = -1;
      for (var i = 0; i + 4 <= bytes.length; i++) {
        if (data.getUint32(i, Endian.little) == 2 &&
            data.getFloat64(i + 4, Endian.little) == 1) {
          at = i;
          break;
        }
      }
      expect(at, greaterThan(0));
      data.setUint32(at, 0xFFFFFFF0, Endian.little);
      final features = MapFeature.fromFlatGeobuf(bytes);
      expect(features.single.geometry.single.single, const LatLng(4, 3));
    });

    test('files with broken bytes throw a FormatException or nothing', () {
      final random = math.Random(9);
      final good = fgb(
        type: polygon,
        columns: [('name', Column.string), ('n', Column.int32)],
        features: [
          for (var i = 0; i < 5; i++)
            (
              geometry(xy: [0, 0, 0, 1, 1, 1, 1, 0, 0, 0], ends: [5]),
              properties([Column.string, Column.int32], {0: 'abc', 1: 7}),
            ),
        ],
      );
      for (var round = 0; round < 2000; round++) {
        final bytes = Uint8List.fromList(good);
        for (var k = 0; k <= random.nextInt(4); k++) {
          bytes[8 + random.nextInt(bytes.length - 8)] = random.nextInt(256);
        }
        try {
          MapFeature.fromFlatGeobuf(bytes);
        } on FormatException {
          // What the reader may throw.
        }
      }
    });
  });

  test('MapData.flatGeobuf', () {
    final data = MapData.flatGeobuf(
      fgb(
        type: point,
        features: [
          (geometry(xy: [1, 2]), const []),
        ],
      ),
      maxZoom: 13,
    );
    expect(data.features.single.type, GeometryType.point);
    expect(data.maxZoom, 13);
  });

  test('points without a place are left out', () async {
    const nan = double.nan, far = double.infinity;
    final features = MapFeature.fromFlatGeobuf(
      fgb(
        type: 0,
        features: [
          (geometry(type: point, xy: [nan, nan]), const <int>[]),
          (geometry(type: point, xy: [13, 52]), const <int>[]),
          (
            geometry(type: lineString, xy: [13, 52, nan, 52, 14, far, 15, 53]),
            const <int>[],
          ),
        ],
      ),
    );
    expect(features, hasLength(2));
    expect(features[0].geometry.single, const [LatLng(52, 13)]);
    expect(features[1].paths.single, const [LatLng(52, 13), LatLng(53, 15)]);
    // Clusters are found by the places.
    final data = MapData(features, cluster: const MapClustering());
    expect(await data.source.provider!(const TileId(0, 0, 0)), isNotNull);
  });
}
