import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

// A writer of shapefiles, as the format's description has them: a header of
// 100 bytes, then records of a big-endian header and a little-endian body.

const nullShape = 0,
    point = 1,
    polyline = 3,
    polygon = 5,
    multiPoint = 8,
    pointZ = 11,
    polylineZ = 13,
    multiPointZ = 18,
    pointM = 21,
    polygonM = 25,
    multiPatch = 31;

class _Body {
  final _data = BytesBuilder();
  void i32(int v) => _data.add(
    (ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List(),
  );
  void f64(double v) => _data.add(
    (ByteData(8)..setFloat64(0, v, Endian.little)).buffer.asUint8List(),
  );
  Uint8List take() => _data.takeBytes();
}

bool _hasZ(int type) => type >= 11 && type <= 18;
bool _hasM(int type) => _hasZ(type) || (type >= 21 && type <= 28);

/// The body of a record of a point.
Uint8List pointRecord(int type, double x, double y) {
  final body = _Body()
    ..i32(type)
    ..f64(x)
    ..f64(y);
  if (_hasZ(type)) body.f64(100);
  if (_hasM(type)) body.f64(7);
  return body.take();
}

/// The body of a record of points.
Uint8List multiPointRecord(int type, List<(double, double)> points) {
  final body = _Body()..i32(type);
  _box(body, [points]);
  body.i32(points.length);
  for (final (x, y) in points) {
    body
      ..f64(x)
      ..f64(y);
  }
  _extra(body, type, points.length);
  return body.take();
}

/// The body of a record of lines or rings.
Uint8List partsRecord(int type, List<List<(double, double)>> parts) {
  final body = _Body()..i32(type);
  _box(body, parts);
  final count = parts.fold<int>(0, (sum, part) => sum + part.length);
  body
    ..i32(parts.length)
    ..i32(count);
  var start = 0;
  for (final part in parts) {
    body.i32(start);
    start += part.length;
  }
  for (final part in parts) {
    for (final (x, y) in part) {
      body
        ..f64(x)
        ..f64(y);
    }
  }
  _extra(body, type, count);
  return body.take();
}

void _box(_Body body, List<List<(double, double)>> parts) {
  final all = parts.expand((p) => p);
  body
    ..f64(all.map((p) => p.$1).reduce((a, b) => a < b ? a : b))
    ..f64(all.map((p) => p.$2).reduce((a, b) => a < b ? a : b))
    ..f64(all.map((p) => p.$1).reduce((a, b) => a > b ? a : b))
    ..f64(all.map((p) => p.$2).reduce((a, b) => a > b ? a : b));
}

void _extra(_Body body, int type, int count) {
  for (final present in [_hasZ(type), _hasM(type)]) {
    if (!present) continue;
    body
      ..f64(0)
      ..f64(1);
    for (var i = 0; i < count; i++) {
      body.f64(i.toDouble());
    }
  }
}

Uint8List nullRecord() => (_Body()..i32(nullShape)).take();

/// A `.shp` file of [records] (their bodies).
Uint8List shp(
  int type,
  List<Uint8List> records, {
  List<double> box = const [-10, -10, 10, 10],
}) {
  final size = 100 + records.fold<int>(0, (sum, r) => sum + 8 + r.length);
  final header = ByteData(100)
    ..setInt32(0, 9994)
    ..setInt32(24, size ~/ 2)
    ..setInt32(28, 1000, Endian.little)
    ..setInt32(32, type, Endian.little);
  for (var i = 0; i < 4; i++) {
    header.setFloat64(36 + i * 8, box[i], Endian.little);
  }
  final out = BytesBuilder()..add(header.buffer.asUint8List());
  for (var i = 0; i < records.length; i++) {
    out
      ..add(
        (ByteData(8)
              ..setInt32(0, i + 1)
              ..setInt32(4, records[i].length ~/ 2))
            .buffer
            .asUint8List(),
      )
      ..add(records[i]);
  }
  return out.takeBytes();
}

/// A dBase III table: [fields] of a name, a type, a length and decimals;
/// [rows] of texts (written as Latin-1) or bytes. Rows in [deleted] are
/// marked as deleted.
Uint8List dbf(
  List<(String, String, int, int)> fields,
  List<List<Object>> rows, {
  Set<int> deleted = const {},
}) {
  final recordLength = 1 + fields.fold<int>(0, (sum, f) => sum + f.$3);
  final headerLength = 32 + 32 * fields.length + 1;
  final header = ByteData(32)
    ..setUint8(0, 3)
    ..setUint8(1, 126)
    ..setUint8(2, 12)
    ..setUint8(3, 19)
    ..setUint32(4, rows.length, Endian.little)
    ..setUint16(8, headerLength, Endian.little)
    ..setUint16(10, recordLength, Endian.little);
  final out = BytesBuilder()..add(header.buffer.asUint8List());
  for (final (name, type, length, decimals) in fields) {
    final descriptor = Uint8List(32)
      ..setRange(0, name.length, latin1.encode(name))
      ..[11] = type.codeUnitAt(0)
      ..[16] = length
      ..[17] = decimals;
    out.add(descriptor);
  }
  out.addByte(0x0D);
  for (var r = 0; r < rows.length; r++) {
    out.addByte(deleted.contains(r) ? 0x2A : 0x20);
    for (var f = 0; f < fields.length; f++) {
      final (_, type, length, _) = fields[f];
      final value = rows[r][f];
      var bytes = value is String ? latin1.encode(value) : value as List<int>;
      if (bytes.length > length) bytes = bytes.sublist(0, length);
      final padding = List.filled(length - bytes.length, 0x20);
      // Numbers stand to the right, everything else to the left.
      out.add(
        type == 'N' || type == 'F'
            ? [...padding, ...bytes]
            : [...bytes, ...padding],
      );
    }
  }
  out.addByte(0x1A);
  return out.takeBytes();
}

const _wgs84 =
    'GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",'
    'SPHEROID["WGS_1984",6378137.0,298.257223563]],'
    'PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]';

const _mercator =
    'PROJCS["WGS_1984_Web_Mercator_Auxiliary_Sphere",$_wgs84,'
    'PROJECTION["Mercator_Auxiliary_Sphere"],UNIT["Meter",1.0]]';

void main() {
  group('MapFeature.fromShapefile', () {
    const fields = [
      ('NAME', 'C', 12, 0),
      ('COUNT', 'N', 6, 0),
      ('RATIO', 'N', 8, 3),
      ('SCORE', 'F', 10, 2),
      ('OPEN', 'L', 1, 0),
      ('SINCE', 'D', 8, 0),
      ('NOTE', 'C', 8, 0),
    ];

    test('points with their attributes', () {
      final features = MapFeature.fromShapefile(
        shp: shp(point, [
          pointRecord(point, 13.3777, 52.5163),
          nullRecord(),
          pointRecord(point, 13.40, 52.52),
          pointRecord(point, 13.41, 52.53),
          pointRecord(point, 13.42, 52.54),
        ]),
        dbf: dbf(
          fields,
          [
            ['Gate', '42', '0.500', '1.25', 'T', '20260501', ''],
            ['Nothing', '', '', '', '?', '', ''],
            ['Tower', '', '***', '', 'n', '        ', 'tall'],
            ['Gone', '1', '1', '1', 'Y', '20260101', ''],
            ['Café', '-7', '-1.5', '3', 'y', '2026013x', '   '],
          ],
          deleted: {3},
        ),
        prj: _wgs84,
      );
      expect(features.map((f) => f.properties['NAME']), [
        'Gate',
        'Tower',
        'Café',
      ]);
      final gate = features.first;
      expect(gate.type, GeometryType.point);
      expect(gate.geometry.single.single, const LatLng(52.5163, 13.3777));
      expect(gate.properties, {
        'NAME': 'Gate',
        'COUNT': 42,
        'RATIO': 0.5,
        'SCORE': 1.25,
        'OPEN': true,
        'SINCE': DateTime.utc(2026, 5, 1),
      });
      // Empty values are left out, texts too.
      expect(features[1].properties, {
        'NAME': 'Tower',
        'OPEN': false,
        'NOTE': 'tall',
      });
      expect(features[2].properties, {
        'NAME': 'Café',
        'COUNT': -7,
        'RATIO': -1.5,
        'SCORE': 3.0,
        'OPEN': true,
      });
    });

    test('lines and points, also with Z and M', () {
      final lines = MapFeature.fromShapefile(
        shp: shp(polylineZ, [
          partsRecord(polylineZ, [
            [(0, 0), (1, 1), (2, 0)],
            [(5, 5), (6, 6)],
          ]),
          // A line of one point is left out.
          partsRecord(polylineZ, [
            [(3, 3)],
          ]),
        ]),
      );
      expect(lines.single.type, GeometryType.lineString);
      expect(lines.single.paths, [
        const [LatLng(0, 0), LatLng(1, 1), LatLng(0, 2)],
        const [LatLng(5, 5), LatLng(6, 6)],
      ]);
      expect(lines.single.properties, isEmpty);

      final points = MapFeature.fromShapefile(
        shp: shp(multiPointZ, [
          multiPointRecord(multiPointZ, [(1, 2), (3, 4)]),
        ]),
      );
      expect(points.single.geometry.single, const [LatLng(2, 1), LatLng(4, 3)]);
      for (final type in [pointZ, pointM]) {
        final single = MapFeature.fromShapefile(
          shp: shp(type, [pointRecord(type, 1, 2)]),
        );
        expect(single.single.geometry.single.single, const LatLng(2, 1));
      }
      expect(
        MapFeature.fromShapefile(
          shp: shp(multiPoint, [
            multiPointRecord(multiPoint, [(1, 2)]),
          ]),
        ).single.type,
        GeometryType.point,
      );
      expect(
        MapFeature.fromShapefile(
          shp: shp(polyline, [
            partsRecord(polyline, [
              [(0, 0), (1, 1)],
            ]),
          ]),
        ).single.type,
        GeometryType.lineString,
      );
    });

    test('rings: clockwise outlines, holes in the outline they lie in', () {
      for (final type in [polygon, polygonM]) {
        final features = MapFeature.fromShapefile(
          shp: shp(type, [
            partsRecord(type, [
              // A hole of the second outline, before it.
              [(11, 1), (12, 1), (12, 2), (11, 2), (11, 1)],
              [(0, 0), (0, 4), (4, 4), (4, 0), (0, 0)],
              [(10, 0), (10, 4), (14, 4), (14, 0), (10, 0)],
              [(1, 1), (2, 1), (2, 2), (1, 2), (1, 1)],
            ]),
          ]),
        );
        final area = features.single;
        expect(area.type, GeometryType.polygon);
        expect(area.paths, hasLength(4));
        expect(area.holes, [1, 3]);
        // Each outline is followed by its hole.
        expect(area.paths[0].first, const LatLng(0, 0));
        expect(area.paths[1].first, const LatLng(1, 1));
        expect(area.paths[2].first, const LatLng(0, 10));
        expect(area.paths[3].first, const LatLng(1, 11));
      }
      // Rings all the other way round are outlines too.
      final turned = MapFeature.fromShapefile(
        shp: shp(polygon, [
          partsRecord(polygon, [
            [(0, 0), (4, 0), (4, 4), (0, 4), (0, 0)],
          ]),
        ]),
      );
      expect(turned.single.paths, hasLength(1));
      expect(turned.single.holes, isEmpty);
    });

    test('texts in the code page of the .cpg file', () {
      List<MapFeature> read(List<int> name, String? cpg) =>
          MapFeature.fromShapefile(
            shp: shp(point, [pointRecord(point, 1, 2)]),
            dbf: dbf(
              [('NAME', 'C', 10, 0)],
              [
                [name],
              ],
            ),
            cpg: cpg,
          );
      String name(List<MapFeature> features) =>
          features.single.properties['NAME'] as String;
      expect(name(read(utf8.encode('Café'), 'UTF-8')), 'Café');
      expect(name(read(utf8.encode('Café'), ' utf8\n')), 'Café');
      expect(name(read(latin1.encode('Café'), null)), 'Café');
      expect(name(read(latin1.encode('Café'), 'ISO-8859-1')), 'Café');
      expect(name(read([0x80, 0x41], '1252')), '€A');
      expect(name(read([0x80, 0x41], 'ANSI 1252')), '€A');
      expect(
        () => read([0x41], '866'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('866'),
          ),
        ),
      );
    });

    test('only longitude and latitude', () {
      final file = shp(point, [pointRecord(point, 1, 2)]);
      expect(MapFeature.fromShapefile(shp: file, prj: _wgs84), hasLength(1));
      expect(MapFeature.fromShapefile(shp: file, prj: ''), hasLength(1));
      expect(
        () => MapFeature.fromShapefile(shp: file, prj: _mercator),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('WGS_1984_Web_Mercator_Auxiliary_Sphere'),
          ),
        ),
      );
      final projected = shp(
        point,
        [pointRecord(point, 1489000, 6894000)],
        box: [1489000, 6894000, 1489000, 6894000],
      );
      expect(
        () => MapFeature.fromShapefile(shp: projected),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('projected'),
          ),
        ),
      );
    });

    test('what is broken', () {
      final file = shp(point, [
        pointRecord(point, 1, 2),
        pointRecord(point, 3, 4),
      ]);
      // A record cut off: the ones before it are read.
      expect(
        MapFeature.fromShapefile(
          shp: Uint8List.sublistView(file, 0, file.length - 4),
        ),
        hasLength(1),
      );
      expect(
        () => MapFeature.fromShapefile(shp: Uint8List(50)),
        throwsFormatException,
      );
      expect(
        () => MapFeature.fromShapefile(
          shp: Uint8List.fromList(List.filled(120, 1)),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('shapefile'),
          ),
        ),
      );
      expect(
        () => MapFeature.fromShapefile(shp: shp(multiPatch, const [])),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('MultiPatch'),
          ),
        ),
      );
      expect(
        () => MapFeature.fromShapefile(shp: file, dbf: Uint8List(10)),
        throwsFormatException,
      );
      // Fewer rows than shapes: the rest have no properties.
      final short = MapFeature.fromShapefile(
        shp: file,
        dbf: dbf(
          [('NAME', 'C', 4, 0)],
          [
            ['One'],
          ],
        ),
      );
      expect(short.map((f) => f.properties), [
        {'NAME': 'One'},
        isEmpty,
      ]);
      expect(MapFeature.fromShapefile(shp: shp(point, const [])), isEmpty);
    });

    // Reads past the end of a record throw a RangeError on native platforms
    // and an ArgumentError on the web: both are caught.
    test('a record of a point cut off is left out', () {
      // The type and one coordinate of two: 12 bytes.
      final broken =
          (_Body()
                ..i32(point)
                ..f64(13.4))
              .take();
      final features = MapFeature.fromShapefile(
        shp: shp(point, [broken, pointRecord(point, 13.5, 52.6)]),
      );
      expect(features.single.geometry.single.single, const LatLng(52.6, 13.5));
    });

    test('files with broken bytes throw a FormatException or nothing', () {
      final random = math.Random(5);
      final good = shp(polygon, [
        for (var i = 0; i < 5; i++)
          partsRecord(polygon, [
            [(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)],
            [(0.2, 0.2), (0.4, 0.2), (0.4, 0.4), (0.2, 0.2)],
          ]),
      ]);
      for (var round = 0; round < 2000; round++) {
        final bytes = Uint8List.fromList(good);
        for (var k = 0; k <= random.nextInt(4); k++) {
          bytes[100 + random.nextInt(bytes.length - 100)] = random.nextInt(256);
        }
        try {
          MapFeature.fromShapefile(shp: bytes);
        } on FormatException {
          // What the reader may throw.
        }
      }
    });
  });

  test('MapData.shapefile', () {
    final data = MapData.shapefile(
      shp: shp(point, [pointRecord(point, 1, 2)]),
      dbf: dbf(
        [('NAME', 'C', 4, 0)],
        [
          ['One'],
        ],
      ),
      prj: _wgs84,
      cpg: 'UTF-8',
      maxZoom: 11,
    );
    expect(data.features.single.properties, {'NAME': 'One'});
    expect(data.maxZoom, 11);
  });

  test('a hole that touches its outline belongs to it', () {
    const outline = [
      (0.0, 0.0),
      (0.0, 10.0),
      (10.0, 10.0),
      (10.0, 0.0),
      (0.0, 0.0),
    ];
    // Counterclockwise, each with its first corner on the outline: on every
    // side and on a corner of it.
    for (final hole in const [
      [(5.0, 0.0), (6.0, 2.0), (4.0, 2.0), (5.0, 0.0)],
      [(5.0, 10.0), (4.0, 8.0), (6.0, 8.0), (5.0, 10.0)],
      [(0.0, 5.0), (2.0, 4.0), (2.0, 6.0), (0.0, 5.0)],
      [(10.0, 5.0), (8.0, 6.0), (8.0, 4.0), (10.0, 5.0)],
      [(10.0, 10.0), (8.0, 9.0), (9.0, 8.0), (10.0, 10.0)],
    ]) {
      final features = MapFeature.fromShapefile(
        shp: shp(polygon, [
          partsRecord(polygon, [outline, hole]),
        ]),
      );
      expect(features.single.paths, hasLength(2), reason: '$hole');
      expect(features.single.holes, {1}, reason: '$hole');
    }
  });

  test('a hole that touches a neighbor belongs to the outline it is in', () {
    final features = MapFeature.fromShapefile(
      shp: shp(polygon, [
        partsRecord(polygon, const [
          // The smaller one shares an edge with the larger one.
          [(10.0, 0.0), (10.0, 4.0), (14.0, 4.0), (14.0, 0.0), (10.0, 0.0)],
          [(0.0, 0.0), (0.0, 10.0), (10.0, 10.0), (10.0, 0.0), (0.0, 0.0)],
          [(10.0, 2.0), (8.0, 3.0), (8.0, 1.0), (10.0, 2.0)],
        ]),
      ]),
    );
    expect(features.single.paths, hasLength(3));
    expect(features.single.holes, {2});
  });
}
