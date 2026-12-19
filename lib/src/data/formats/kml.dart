import 'dart:typed_data';

import '../../geo/lat_lng.dart';
import '../map_feature.dart';
import 'feature_parts.dart';
import 'xml.dart';
import 'zip.dart';

/// Reads a KML document, as text or as the bytes of a file; see
/// `MapFeature.fromKml`.
List<MapFeature> readKml(Object kml) {
  final String text;
  if (kml is String) {
    text = kml;
  } else if (kml is List<int>) {
    if (isZip(kml)) {
      throw const FormatException(
        'This is a KMZ file (a zip archive): read it with MapFeature.fromKmz',
      );
    }
    text = decodeXmlBytes(kml);
  } else {
    throw ArgumentError.value(kml, 'kml', 'Not text or bytes');
  }
  return readKmlDocument(parseXml(text));
}

/// Reads a KMZ file, a zip archive with a KML document; see
/// `MapFeature.fromKmz`.
List<MapFeature> readKmz(Uint8List kmz) {
  final entries = readZip(kmz);
  final document =
      entries.where((entry) => entry.name == 'doc.kml').firstOrNull ??
      entries
          .where(
            (entry) =>
                !entry.isDirectory && entry.name.toLowerCase().endsWith('.kml'),
          )
          .firstOrNull;
  if (document == null) {
    throw const FormatException('The KMZ archive holds no KML document');
  }
  return readKmlDocument(parseXml(decodeXmlBytes(document.read())));
}

/// Reads the features of the KML document whose root element is [root].
List<MapFeature> readKmlDocument(XmlElement root) {
  if (root.local != 'kml') {
    throw FormatException(
      'Not KML: the root element is <${root.name}>, not <kml>',
    );
  }
  return (_KmlReader()
        ..collect(root)
        ..walk(root))
      .out;
}

final _spaceAroundComma = RegExp(r'\s*,\s*');
final _space = RegExp(r'\s+');

class _KmlReader {
  final out = <MapFeature>[];

  /// Shared styles and style maps by their id.
  final _styles = <String, XmlElement>{};

  /// The fields of each schema by its id (and name): their types by name.
  final _schemas = <String, Map<String, String>>{};

  void collect(XmlElement container) {
    for (final child in container.elements) {
      switch (child.local) {
        case 'Style' || 'StyleMap':
          final id = child.attribute('id');
          if (id != null) _styles[id] = child;
        case 'Schema':
          final fields = {
            for (final field in child.elementsNamed('SimpleField'))
              ?field.attribute('name'): (field.attribute('type') ?? 'string')
                  .toLowerCase(),
          };
          for (final key in [child.attribute('id'), child.attribute('name')]) {
            if (key != null) _schemas[key] = fields;
          }
        case 'Document' || 'Folder':
          collect(child);
      }
    }
  }

  void walk(XmlElement container) {
    for (final child in container.elements) {
      switch (child.local) {
        case 'Document' || 'Folder':
          walk(child);
        case 'Placemark':
          _placemark(child);
      }
    }
  }

  void _placemark(XmlElement placemark) {
    final parts = FeatureParts();
    for (final child in placemark.elements) {
      _geometry(child, parts);
    }
    if (parts.isEmpty) return;

    final properties = <String, Object?>{};
    if (placemark.element('styleUrl') case final url?) {
      _styleOf(url.text.trim(), properties, 0);
    }
    for (final child in placemark.elements) {
      if (child.local == 'Style' || child.local == 'StyleMap') {
        _styleSelector(child, properties, 0);
      }
    }
    for (final key in const ['name', 'description']) {
      final text = placemark.element(key)?.text.trim();
      if (text != null && text.isNotEmpty) properties[key] = text;
    }
    if (placemark.element('ExtendedData') case final data?) {
      _extendedData(data, properties);
    }
    parts.addTo(out, properties, id: placemark.attribute('id'));
  }

  void _geometry(XmlElement element, FeatureParts parts) {
    switch (element.local) {
      case 'Point':
        final points = <LatLng>[];
        _coordinates(element, points, []);
        if (points.isNotEmpty) parts.points.add(points.first);
      case 'LineString' || 'LinearRing':
        final points = <LatLng>[];
        final heights = <double?>[];
        _coordinates(element, points, heights);
        parts.addLine(points, heights: heights);
      case 'Polygon':
        List<LatLng> ring(XmlElement? boundary) {
          final points = <LatLng>[];
          _coordinates(boundary, points, []);
          return points;
        }
        final outer = element.element('outerBoundaryIs')?.element('LinearRing');
        parts.addPolygon([
          ring(outer),
          for (final inner in element.elementsNamed('innerBoundaryIs'))
            for (final hole in inner.elementsNamed('LinearRing')) ring(hole),
        ]);
      case 'MultiGeometry' || 'MultiTrack':
        for (final child in element.elements) {
          _geometry(child, parts);
        }
      case 'Track':
        _track(element, parts);
    }
  }

  /// A `gx:Track`: a time for each point, the points as `lon lat alt`.
  void _track(XmlElement track, FeatureParts parts) {
    final whens = track.elementsNamed('when').toList();
    final points = <LatLng>[];
    final heights = <double?>[];
    final times = <DateTime?>[];
    var index = 0;
    for (final coord in track.elementsNamed('coord')) {
      final values = coord.text.trim().split(_space);
      final when = index < whens.length ? whens[index] : null;
      index++;
      if (values.length < 2) continue;
      final lng = double.tryParse(values[0]), lat = double.tryParse(values[1]);
      if (lng == null || lat == null || !lng.isFinite || !lat.isFinite) {
        continue;
      }
      points.add(LatLng(lat, lng));
      heights.add(values.length > 2 ? double.tryParse(values[2]) : null);
      times.add(when == null ? null : DateTime.tryParse(when.text.trim()));
    }
    parts.addLine(points, heights: heights, times: times);
  }

  /// Reads the `coordinates` of [element]: tuples of `lon,lat[,alt]`
  /// apart by white space. Tuples that are not numbers are left out.
  static void _coordinates(
    XmlElement? element,
    List<LatLng> points,
    List<double?> heights,
  ) {
    final text = element?.element('coordinates')?.text.trim();
    if (text == null || text.isEmpty) return;
    for (final tuple in text.replaceAll(_spaceAroundComma, ',').split(_space)) {
      final values = tuple.split(',');
      if (values.length < 2) continue;
      final lng = double.tryParse(values[0]), lat = double.tryParse(values[1]);
      if (lng == null || lat == null || !lng.isFinite || !lat.isFinite) {
        continue;
      }
      points.add(LatLng(lat, lng));
      heights.add(values.length > 2 ? double.tryParse(values[2]) : null);
    }
  }

  void _styleOf(String url, Map<String, Object?> out, int depth) {
    // Only styles of this document; style maps can point at style maps.
    final hash = url.indexOf('#');
    if (hash != 0 || depth > 4) return;
    final style = _styles[url.substring(1)];
    if (style != null) _styleSelector(style, out, depth + 1);
  }

  void _styleSelector(XmlElement element, Map<String, Object?> out, int depth) {
    if (element.local == 'Style') {
      _style(element, out);
      return;
    }
    for (final pair in element.elementsNamed('Pair')) {
      if (pair.element('key')?.text.trim() != 'normal') continue;
      if (pair.element('styleUrl') case final url?) {
        _styleOf(url.text.trim(), out, depth);
      }
      if (pair.element('Style') case final style?) _style(style, out);
    }
  }

  static void _style(XmlElement style, Map<String, Object?> out) {
    if (style.element('LineStyle') case final line?) {
      _color(line, out, 'stroke', 'stroke-opacity');
      if (_number(line, 'width') case final width?) out['stroke-width'] = width;
    }
    if (style.element('PolyStyle') case final poly?) {
      _color(poly, out, 'fill', 'fill-opacity');
      if (_isOff(poly.element('fill'))) out['fill-opacity'] = 0.0;
      if (_isOff(poly.element('outline'))) out['stroke-opacity'] = 0.0;
    }
    if (style.element('IconStyle') case final icon?) {
      _color(icon, out, 'icon-color', null);
      if (_number(icon, 'scale') case final scale?) out['icon-scale'] = scale;
      final href = icon.element('Icon')?.element('href')?.text.trim();
      if (href != null && href.isNotEmpty) out['icon'] = href;
    }
  }

  static bool _isOff(XmlElement? flag) {
    final text = flag?.text.trim();
    return text == '0' || text == 'false';
  }

  static double? _number(XmlElement element, String name) {
    final value = double.tryParse(element.element(name)?.text.trim() ?? '');
    return value != null && value.isFinite ? value : null;
  }

  /// Reads a KML color, `aabbggrr` in hex, as `#rrggbb` into [key] and its
  /// alpha from 0 to 1 into [opacityKey].
  static void _color(
    XmlElement style,
    Map<String, Object?> out,
    String key,
    String? opacityKey,
  ) {
    var text = style.element('color')?.text.trim();
    if (text == null) return;
    if (text.startsWith('#')) text = text.substring(1);
    if (text.length != 8) return;
    final value = int.tryParse(text, radix: 16);
    if (value == null) return;
    String hex(int byte) => byte.toRadixString(16).padLeft(2, '0');
    out[key] =
        '#${hex(value & 0xFF)}${hex(value >> 8 & 0xFF)}${hex(value >> 16 & 0xFF)}';
    if (opacityKey != null) out[opacityKey] = (value >> 24 & 0xFF) / 255;
  }

  void _extendedData(XmlElement data, Map<String, Object?> out) {
    for (final child in data.elements) {
      switch (child.local) {
        case 'Data':
          final name = child.attribute('name');
          final value = child.element('value')?.text.trim();
          if (name != null && value != null) out[name] = value;
        case 'SchemaData':
          var url = child.attribute('schemaUrl') ?? '';
          if (url.startsWith('#')) url = url.substring(1);
          final fields = _schemas[url] ?? const {};
          for (final simple in child.elementsNamed('SimpleData')) {
            final name = simple.attribute('name');
            if (name == null) continue;
            out[name] = _typed(simple.text.trim(), fields[name]);
          }
      }
    }
  }

  static Object _typed(String value, String? type) => switch (type) {
    'int' ||
    'uint' ||
    'short' ||
    'ushort' => int.tryParse(value) ?? double.tryParse(value) ?? value,
    'float' || 'double' => double.tryParse(value) ?? value,
    'bool' => switch (value.toLowerCase()) {
      '1' || 'true' => true,
      '0' || 'false' => false,
      _ => value,
    },
    _ => value,
  };
}
