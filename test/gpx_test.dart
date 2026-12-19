import 'dart:convert';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

const _gpx = '''<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="a test"
    xmlns="http://www.topografix.com/GPX/1/1"
    xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
  <metadata><name>A day out</name></metadata>
  <wpt lat="47.4211" lon="10.9853">
    <ele>2962</ele>
    <time>2026-07-01T09:30:00Z</time>
    <name>Summit</name>
    <cmt>Windy</cmt>
    <desc>The top</desc>
    <src>GPS</src>
    <link href="https://example.com/summit"><text>More</text></link>
    <sym>Summit</sym>
    <type>peak</type>
  </wpt>
  <wpt lat="47.40" lon="10.97"><name>Hut</name></wpt>
  <wpt lat="x" lon="10.97"><name>Broken</name></wpt>
  <wpt lon="10.97"><name>No latitude</name></wpt>
  <rte>
    <name>Plan</name>
    <number>1</number>
    <rtept lat="47.40" lon="10.97"><ele>2100</ele></rtept>
    <rtept lat="47.41" lon="10.98"/>
    <rtept lat="47.42" lon="10.99"><ele>2900</ele></rtept>
  </rte>
  <rte><name>Too short</name><rtept lat="1" lon="1"/></rte>
  <trk>
    <name>Ascent</name>
    <desc>Morning</desc>
    <type>hiking</type>
    <trkseg>
      <trkpt lat="47.40" lon="10.97">
        <ele>2100.5</ele>
        <time>2026-07-01T07:00:00Z</time>
        <extensions>
          <gpxtpx:TrackPointExtension><gpxtpx:hr>120</gpxtpx:hr></gpxtpx:TrackPointExtension>
        </extensions>
      </trkpt>
      <trkpt lat="47.41" lon="10.98"><ele>2500</ele><time>2026-07-01T08:00:00+02:00</time></trkpt>
    </trkseg>
    <trkseg>
      <trkpt lat="47.415" lon="10.985"/>
      <trkpt lat="bad" lon="10.986"/>
      <trkpt lat="47.42" lon="10.99"><time>later</time></trkpt>
    </trkseg>
    <trkseg/>
  </trk>
  <trk><name>Empty</name><trkseg><trkpt lat="1" lon="1"/></trkseg></trk>
</gpx>''';

void main() {
  group('MapFeature.fromGpx', () {
    final features = MapFeature.fromGpx(_gpx);

    test('waypoints, routes and tracks, without what is broken', () {
      expect(features.map((f) => f.properties['name']), [
        'Summit',
        'Hut',
        'Plan',
        'Ascent',
      ]);
      expect(features.map((f) => f.type), [
        GeometryType.point,
        GeometryType.point,
        GeometryType.lineString,
        GeometryType.lineString,
      ]);
      expect(features.map((f) => f.properties['kind']), [
        'waypoint',
        'waypoint',
        'route',
        'track',
      ]);
    });

    test('a waypoint with everything it says about itself', () {
      final summit = features.first;
      expect(summit.geometry.single.single, const LatLng(47.4211, 10.9853));
      expect(summit.properties, {
        'kind': 'waypoint',
        'name': 'Summit',
        'cmt': 'Windy',
        'desc': 'The top',
        'src': 'GPS',
        'link': 'https://example.com/summit',
        'sym': 'Summit',
        'type': 'peak',
        'ele': 2962.0,
        'time': DateTime.utc(2026, 7, 1, 9, 30),
      });
      expect(features[1].properties, {'kind': 'waypoint', 'name': 'Hut'});
    });

    test('a route with the heights of its points', () {
      final plan = features[2];
      expect(plan.paths.single, const [
        LatLng(47.40, 10.97),
        LatLng(47.41, 10.98),
        LatLng(47.42, 10.99),
      ]);
      expect(plan.properties['number'], 1);
      expect(plan.properties['elevations'], [
        [2100.0, null, 2900.0],
      ]);
      expect(plan.properties.containsKey('times'), isFalse);
    });

    test('a track: a line per segment, heights and times per point', () {
      final ascent = features[3];
      expect(ascent.paths, hasLength(2));
      expect(ascent.paths[1], const [
        LatLng(47.415, 10.985),
        LatLng(47.42, 10.99),
      ]);
      expect(ascent.properties['desc'], 'Morning');
      expect(ascent.properties['type'], 'hiking');
      expect(ascent.properties['elevations'], [
        [2100.5, 2500.0],
        [null, null],
      ]);
      expect(ascent.properties['times'], [
        [DateTime.utc(2026, 7, 1, 7), DateTime.utc(2026, 7, 1, 6)],
        [null, null],
      ]);
    });

    test('GPX 1.0, and the bytes of a file', () {
      final old = MapFeature.fromGpx(
        latin1.encode(
          '<?xml version="1.0" encoding="ISO-8859-1"?>'
          '<gpx version="1.0" xmlns="http://www.topografix.com/GPX/1/0">'
          '<wpt lat="1" lon="2"><name>Café</name>'
          '<url>https://example.com</url><urlname>Home</urlname></wpt>'
          '</gpx>',
        ),
      ).single;
      expect(old.properties, {
        'kind': 'waypoint',
        'name': 'Café',
        'link': 'https://example.com',
      });
      expect(MapFeature.fromGpx(utf8.encode(_gpx)), hasLength(4));
    });

    test('what is not GPX is refused', () {
      expect(
        () => MapFeature.fromGpx('<kml/>'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('GPX'),
          ),
        ),
      );
      expect(() => MapFeature.fromGpx('<gpx>'), throwsFormatException);
      expect(MapFeature.fromGpx('<gpx/>'), isEmpty);
    });
  });

  test('MapData.gpx', () {
    final data = MapData.gpx(_gpx, maxZoom: 15);
    expect(data.features, hasLength(4));
    expect(data.maxZoom, 15);
    final bounds = data.bounds!;
    expect(bounds.southwest.latitude, closeTo(47.40, 1e-9));
    expect(bounds.southwest.longitude, closeTo(10.97, 1e-9));
    expect(bounds.northeast.latitude, closeTo(47.4211, 1e-9));
  });
}
