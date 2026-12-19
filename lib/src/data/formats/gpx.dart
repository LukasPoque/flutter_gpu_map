import '../../geo/lat_lng.dart';
import '../map_feature.dart';
import 'feature_parts.dart';
import 'xml.dart';

/// Reads a GPX document, as text or as the bytes of a file; see
/// `MapFeature.fromGpx`.
List<MapFeature> readGpx(Object gpx) {
  final String text;
  if (gpx is String) {
    text = gpx;
  } else if (gpx is List<int>) {
    text = decodeXmlBytes(gpx);
  } else {
    throw ArgumentError.value(gpx, 'gpx', 'Not text or bytes');
  }
  final root = parseXml(text);
  if (root.local != 'gpx') {
    throw FormatException(
      'Not GPX: the root element is <${root.name}>, not <gpx>',
    );
  }
  final out = <MapFeature>[];
  for (final element in root.elements) {
    switch (element.local) {
      case 'wpt':
        final point = _point(element);
        if (point == null) continue;
        out.add(
          MapFeature.point(
            point,
            properties: {
              'kind': 'waypoint',
              ..._about(element),
              'ele': ?_number(element, 'ele'),
              'time': ?_time(element),
            },
          ),
        );
      case 'rte':
        final parts = FeatureParts();
        _line(element.elementsNamed('rtept'), parts);
        parts.addTo(out, {'kind': 'route', ..._about(element)});
      case 'trk':
        final parts = FeatureParts();
        for (final segment in element.elementsNamed('trkseg')) {
          _line(segment.elementsNamed('trkpt'), parts);
        }
        parts.addTo(out, {'kind': 'track', ..._about(element)});
    }
  }
  return out;
}

/// The texts that describe a waypoint, a route or a track, and the
/// number of a route or track.
Map<String, Object?> _about(XmlElement element) {
  final out = <String, Object?>{};
  for (final child in element.elements) {
    switch (child.local) {
      case 'name' || 'cmt' || 'desc' || 'src' || 'sym' || 'type':
        final text = child.text.trim();
        if (text.isNotEmpty) out[child.local] = text;
      case 'number':
        if (int.tryParse(child.text.trim()) case final number?) {
          out['number'] = number;
        }
      // GPX 1.1 has links, GPX 1.0 an address.
      case 'link':
        if (child.attribute('href') case final href? when href.isNotEmpty) {
          out['link'] ??= href;
        }
      case 'url':
        final text = child.text.trim();
        if (text.isNotEmpty) out['link'] ??= text;
    }
  }
  return out;
}

void _line(Iterable<XmlElement> points, FeatureParts parts) {
  final line = <LatLng>[];
  final heights = <double?>[];
  final times = <DateTime?>[];
  for (final element in points) {
    final point = _point(element);
    if (point == null) continue;
    line.add(point);
    heights.add(_number(element, 'ele'));
    times.add(_time(element));
  }
  parts.addLine(line, heights: heights, times: times);
}

LatLng? _point(XmlElement element) {
  final lat = double.tryParse(element.attribute('lat')?.trim() ?? '');
  final lon = double.tryParse(element.attribute('lon')?.trim() ?? '');
  if (lat == null || lon == null || !lat.isFinite || !lon.isFinite) {
    return null;
  }
  return LatLng(lat, lon);
}

double? _number(XmlElement element, String name) {
  final value = double.tryParse(element.element(name)?.text.trim() ?? '');
  return value != null && value.isFinite ? value : null;
}

DateTime? _time(XmlElement element) {
  final text = element.element('time')?.text.trim();
  return text == null ? null : DateTime.tryParse(text);
}
