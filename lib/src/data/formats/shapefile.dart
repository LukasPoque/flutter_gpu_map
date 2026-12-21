import 'dart:convert';
import 'dart:typed_data';

import '../../geo/lat_lng.dart';
import '../map_feature.dart';
import 'code_pages.dart';
import 'crs.dart';
import 'feature_parts.dart';

/// Reads a shapefile; see `MapFeature.fromShapefile`.
///
/// The format is ESRI's "Shapefile Technical Description" (1998): a `.shp`
/// file of a header of 100 bytes and records of shapes, and a `.dbf` file
/// (dBase III) with a row of attributes for each record.
List<MapFeature> readShapefile({
  required Uint8List shp,
  Uint8List? dbf,
  String? prj,
  String? cpg,
}) {
  const what = 'The shapefile';
  if (shp.length < 100) {
    throw const FormatException(
      'Not a shapefile: the .shp file is shorter than its header',
    );
  }
  final data = ByteData.sublistView(shp);
  if (data.getInt32(0) != 9994) {
    throw const FormatException(
      'Not a shapefile: the .shp file does not begin with the code 9994',
    );
  }
  final type = data.getInt32(32, Endian.little);
  if (type == 31) {
    throw const FormatException(
      'Shapefile: shapes of the type MultiPatch are not read',
    );
  }
  if (!const {0, 1, 3, 5, 8, 11, 13, 15, 18, 21, 23, 25, 28}.contains(type)) {
    throw FormatException('Shapefile: shapes of the type $type are not known');
  }
  if (prj != null && prj.trim().isNotEmpty) {
    checkGeographicWkt(prj, what);
  } else {
    checkDegrees(
      data.getFloat64(36, Endian.little),
      data.getFloat64(44, Endian.little),
      data.getFloat64(52, Endian.little),
      data.getFloat64(60, Endian.little),
      what,
    );
  }
  final table = dbf == null ? null : _DbfTable(dbf, _decoder(cpg));

  final out = <MapFeature>[];
  var position = 100, record = 0;
  while (position + 8 <= shp.length) {
    // The record header is big-endian, its length in 16-bit words.
    final length = data.getInt32(position + 4) * 2;
    final start = position + 8;
    // A record cut off ends the file.
    if (length < 4 || start + length > shp.length) break;
    position = start + length;
    final properties = table == null
        ? const <String, Object?>{}
        : table.row(record);
    record++;
    // A row marked as deleted.
    if (properties == null) continue;
    final parts = FeatureParts();
    try {
      _shape(ByteData.sublistView(shp, start, start + length), parts);
    } on ArgumentError {
      // A record read past its end, which throws a RangeError on native
      // platforms and an ArgumentError on the web, is left out.
      continue;
    }
    parts.addTo(out, properties);
  }
  return out;
}

void _shape(ByteData data, FeatureParts parts) {
  LatLng? point(int at) {
    final x = data.getFloat64(at, Endian.little);
    final y = data.getFloat64(at + 8, Endian.little);
    return x.isFinite && y.isFinite ? LatLng(y, x) : null;
  }

  switch (data.getInt32(0, Endian.little)) {
    case 1 || 11 || 21: // Point, PointZ, PointM
      if (point(4) case final p?) parts.points.add(p);
    case 8 || 18 || 28: // MultiPoint and its Z and M kinds
      final count = data.getInt32(36, Endian.little);
      if (count < 0 || 40 + count * 16 > data.lengthInBytes) return;
      for (var i = 0; i < count; i++) {
        if (point(40 + i * 16) case final p?) parts.points.add(p);
      }
    case final type && (3 || 13 || 23 || 5 || 15 || 25):
      final partCount = data.getInt32(36, Endian.little);
      final count = data.getInt32(40, Endian.little);
      final first = 44 + partCount * 4;
      if (partCount < 0 ||
          count < 0 ||
          first + count * 16 > data.lengthInBytes) {
        return;
      }
      final pieces = <List<LatLng>>[];
      for (var k = 0; k < partCount; k++) {
        final from = data.getInt32(44 + k * 4, Endian.little);
        final to = k + 1 < partCount
            ? data.getInt32(48 + k * 4, Endian.little)
            : count;
        if (from < 0 || to > count || from > to) return;
        pieces.add([for (var i = from; i < to; i++) ?point(first + i * 16)]);
      }
      if (type % 10 == 3) {
        pieces.forEach(parts.addLine);
      } else {
        _rings(pieces, parts);
      }
  }
}

/// Sorts [rings] into polygons: clockwise rings are outlines, the others
/// holes of the smallest outline they lie in.
void _rings(List<List<LatLng>> rings, FeatureParts parts) {
  var outlines = <List<LatLng>>[], holes = <List<LatLng>>[];
  for (final ring in rings) {
    if (ring.length < 3) continue;
    final area = _signedArea(ring);
    if (area < 0) {
      outlines.add(ring);
    } else if (area > 0) {
      holes.add(ring);
    }
  }
  // Rings that all turn the other way: outlines of a careless writer.
  if (outlines.isEmpty) (outlines, holes) = (holes, outlines);
  final polygons = [
    for (final outline in outlines) [outline],
  ];
  for (final hole in holes) {
    var best = -1;
    var bestArea = double.infinity;
    for (var k = 0; k < outlines.length; k++) {
      final area = -_signedArea(outlines[k]);
      if (area < bestArea && _holds(outlines[k], hole)) {
        best = k;
        bestArea = area;
      }
    }
    if (best < 0) {
      polygons.add([hole]);
    } else {
      polygons[best].add(hole);
    }
  }
  polygons.forEach(parts.addPolygon);
}

/// Twice the area of [ring], with longitude as x and latitude as y:
/// negative when the ring turns clockwise.
double _signedArea(List<LatLng> ring) {
  var sum = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i], b = ring[(i + 1) % ring.length];
    sum += a.longitude * b.latitude - b.longitude * a.latitude;
  }
  return sum;
}

/// Whether [hole] lies in [outline]. A hole may touch its outline in a
/// corner, about which rounding decides: the first corner that is clearly
/// on one side counts, or the middle of an edge.
bool _holds(List<LatLng> outline, List<LatLng> hole) {
  for (final corner in hole) {
    if (!_isOn(outline, corner)) return _contains(outline, corner);
  }
  for (var i = 0; i < hole.length; i++) {
    final a = hole[i], b = hole[(i + 1) % hole.length];
    final middle = LatLng(
      (a.latitude + b.latitude) / 2,
      (a.longitude + b.longitude) / 2,
    );
    if (!_isOn(outline, middle)) return _contains(outline, middle);
  }
  return _contains(outline, hole.first);
}

/// Whether [point] lies on [ring], to a tenth of a millimeter.
bool _isOn(List<LatLng> ring, LatLng point) {
  const near = 1e-9;
  final x = point.longitude, y = point.latitude;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final a = ring[i], b = ring[j];
    final dx = b.longitude - a.longitude, dy = b.latitude - a.latitude;
    final squared = dx * dx + dy * dy;
    final t = squared == 0
        ? 0.0
        : (((x - a.longitude) * dx + (y - a.latitude) * dy) / squared).clamp(
            0.0,
            1.0,
          );
    final ex = a.longitude + t * dx - x, ey = a.latitude + t * dy - y;
    if (ex * ex + ey * ey <= near * near) return true;
  }
  return false;
}

bool _contains(List<LatLng> ring, LatLng point) {
  var inside = false;
  final x = point.longitude, y = point.latitude;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final a = ring[i], b = ring[j];
    if ((a.latitude > y) != (b.latitude > y) &&
        x <
            (b.longitude - a.longitude) *
                    (y - a.latitude) /
                    (b.latitude - a.latitude) +
                a.longitude) {
      inside = !inside;
    }
  }
  return inside;
}

/// How the texts of the `.dbf` file are decoded, by the code page that
/// the `.cpg` file names.
String Function(List<int>) _decoder(String? cpg) {
  final name = (cpg ?? '').trim();
  final key = name.toUpperCase().replaceAll(RegExp(r'[\s_-]'), '');
  return switch (key) {
    '' ||
    'ISO88591' ||
    '88591' ||
    'LATIN1' ||
    '28591' ||
    'ASCII' ||
    'USASCII' ||
    '20127' => latin1.decode,
    'UTF8' || '65001' => (bytes) => utf8.decode(bytes, allowMalformed: true),
    '1252' ||
    'CP1252' ||
    'WINDOWS1252' ||
    'WIN1252' ||
    'ANSI1252' ||
    'ANSI' => decodeWindows1252,
    _ => throw FormatException(
      'Shapefile: the code page "$name" of the .cpg file is not read. '
      'Known are UTF-8, ISO-8859-1 and Windows-1252; without a .cpg, texts '
      'are read as ISO-8859-1',
    ),
  };
}

/// A field of a dBase table.
typedef _Field = ({
  String name,
  int type,
  int offset,
  int length,
  int decimals,
});

/// The table of a `.dbf` file (dBase III and IV).
class _DbfTable {
  _DbfTable(this._bytes, this._decode) {
    if (_bytes.length < 33) {
      throw const FormatException(
        'Shapefile: the .dbf file is shorter than its header',
      );
    }
    final data = ByteData.sublistView(_bytes);
    _count = data.getUint32(4, Endian.little);
    _headerLength = data.getUint16(8, Endian.little);
    _recordLength = data.getUint16(10, Endian.little);
    if (_headerLength < 33 ||
        _headerLength > _bytes.length ||
        _recordLength < 1) {
      throw const FormatException(
        'Shapefile: the header of the .dbf file is broken',
      );
    }
    var offset = 1;
    for (
      var at = 32;
      at + 32 <= _headerLength && _bytes[at] != 0x0D;
      at += 32
    ) {
      var end = at;
      while (end < at + 11 && _bytes[end] != 0) {
        end++;
      }
      final length = _bytes[at + 16];
      _fields.add((
        name: latin1.decode(_bytes.sublist(at, end)).trim(),
        type: _bytes[at + 11],
        offset: offset,
        length: length,
        decimals: _bytes[at + 17],
      ));
      offset += length;
    }
    if (offset > _recordLength) {
      throw const FormatException(
        'Shapefile: the fields of the .dbf file are longer than its rows',
      );
    }
  }

  final Uint8List _bytes;
  final String Function(List<int>) _decode;
  late final int _count, _headerLength, _recordLength;
  final _fields = <_Field>[];

  /// The attributes of row [index]: empty when there is no such row, null
  /// when the row is marked as deleted.
  Map<String, Object?>? row(int index) {
    final at = _headerLength + index * _recordLength;
    if (index >= _count || at + _recordLength > _bytes.length) return const {};
    if (_bytes[at] == 0x2A) return null;
    return {
      for (final field in _fields)
        field.name: ?_value(field, at + field.offset),
    };
  }

  Object? _value(_Field field, int at) {
    // Without the spaces (and the zeros some writers use) around it.
    var start = at, end = at + field.length;
    while (end > start && (_bytes[end - 1] == 0x20 || _bytes[end - 1] == 0)) {
      end--;
    }
    // dBase does not tell empty from missing: both are left out.
    if (end == start) return null;
    if (field.type == 0x43) {
      // C: text, in the code page of the file.
      return _decode(Uint8List.sublistView(_bytes, start, end));
    }
    while (start < end && _bytes[start] == 0x20) {
      start++;
    }
    final text = latin1.decode(Uint8List.sublistView(_bytes, start, end));
    switch (field.type) {
      case 0x4E || 0x46: // N, F: numbers; stars where one did not fit.
        if (text.contains('*')) return null;
        if (field.type == 0x4E && field.decimals == 0) {
          return int.tryParse(text) ?? double.tryParse(text);
        }
        return double.tryParse(text);
      case 0x4C: // L: a logical value
        return switch (text[0]) {
          'T' || 't' || 'Y' || 'y' => true,
          'F' || 'f' || 'N' || 'n' => false,
          _ => null,
        };
      case 0x44: // D: a date, YYYYMMDD
        if (text.length != 8) return null;
        final year = int.tryParse(text.substring(0, 4));
        final month = int.tryParse(text.substring(4, 6));
        final day = int.tryParse(text.substring(6));
        if (year == null || month == null || day == null) return null;
        if (month < 1 || month > 12 || day < 1 || day > 31) return null;
        return DateTime.utc(year, month, day);
    }
    // Memos and binary fields are not read.
    return null;
  }
}
