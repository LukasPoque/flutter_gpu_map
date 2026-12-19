import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

const _kml = '''<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
<Document>
  <name>A walk</name>
  <Style id="red">
    <LineStyle><color>ff0000ff</color><width>4</width></LineStyle>
    <PolyStyle><color>7f00ff00</color></PolyStyle>
    <IconStyle>
      <color>ff00ffff</color>
      <scale>1.5</scale>
      <Icon><href>https://example.com/pin.png</href></Icon>
    </IconStyle>
  </Style>
  <StyleMap id="map">
    <Pair><key>normal</key><styleUrl>#red</styleUrl></Pair>
    <Pair><key>highlight</key><styleUrl>#missing</styleUrl></Pair>
  </StyleMap>
  <Schema id="facts" name="facts">
    <SimpleField name="count" type="int"/>
    <SimpleField name="ratio" type="double"/>
    <SimpleField name="open" type="bool"/>
    <SimpleField name="label" type="string"/>
  </Schema>
  <Folder>
    <name>Places</name>
    <Folder>
      <Placemark id="gate">
        <name> Gate </name>
        <description><![CDATA[<b>Big</b> gate]]></description>
        <styleUrl>#map</styleUrl>
        <ExtendedData>
          <Data name="height"><displayName>Height</displayName><value>26</value></Data>
          <Data name="nothing"/>
          <SchemaData schemaUrl="#facts">
            <SimpleData name="count">3</SimpleData>
            <SimpleData name="ratio">0.5</SimpleData>
            <SimpleData name="open">1</SimpleData>
            <SimpleData name="label">x</SimpleData>
            <SimpleData name="other">y</SimpleData>
          </SchemaData>
        </ExtendedData>
        <Point><coordinates>13.3777,52.5163,34</coordinates></Point>
      </Placemark>
    </Folder>
  </Folder>
  <Placemark>
    <name>Path</name>
    <Style><LineStyle><color>80ff0000</color><width>2.5</width></LineStyle></Style>
    <LineString>
      <altitudeMode>clampToGround</altitudeMode>
      <coordinates>
        13.37,52.51,30 13.38,52.52,31
        13.39, 52.53, 32
      </coordinates>
    </LineString>
  </Placemark>
  <Placemark>
    <name>Ring</name>
    <LinearRing><coordinates>0,0 1,0 1,1 0,0</coordinates></LinearRing>
  </Placemark>
  <Placemark>
    <name>Park</name>
    <styleUrl>#red</styleUrl>
    <Style><PolyStyle><fill>0</fill><outline>0</outline></PolyStyle></Style>
    <Polygon>
      <outerBoundaryIs><LinearRing><coordinates>0,0 4,0 4,4 0,4 0,0</coordinates></LinearRing></outerBoundaryIs>
      <innerBoundaryIs><LinearRing><coordinates>1,1 2,1 2,2 1,1</coordinates></LinearRing></innerBoundaryIs>
      <innerBoundaryIs>
        <LinearRing><coordinates>3,3 3.5,3 3.5,3.5 3,3</coordinates></LinearRing>
        <LinearRing><coordinates>0.2,3 0.5,3 0.5,3.5 0.2,3</coordinates></LinearRing>
      </innerBoundaryIs>
    </Polygon>
  </Placemark>
  <Placemark>
    <name>Mixed</name>
    <MultiGeometry>
      <Point><coordinates>5,5</coordinates></Point>
      <Point><coordinates>6,6</coordinates></Point>
      <LineString><coordinates>5,5 6,6</coordinates></LineString>
      <MultiGeometry>
        <Polygon><outerBoundaryIs><LinearRing><coordinates>7,7 8,7 8,8 7,7</coordinates></LinearRing></outerBoundaryIs></Polygon>
        <Point><coordinates>bad</coordinates></Point>
      </MultiGeometry>
    </MultiGeometry>
  </Placemark>
  <Placemark>
    <name>Drive</name>
    <gx:Track>
      <when>2026-05-01T10:00:00Z</when>
      <when>not a time</when>
      <gx:coord>13.0 52.0 100</gx:coord>
      <gx:coord>13.1 52.1 110</gx:coord>
    </gx:Track>
  </Placemark>
  <Placemark>
    <name>Two drives</name>
    <gx:MultiTrack>
      <gx:Track><gx:coord>1 1</gx:coord><gx:coord>2 2</gx:coord></gx:Track>
      <gx:Track><gx:coord>3 3</gx:coord><gx:coord>4 4</gx:coord></gx:Track>
    </gx:MultiTrack>
  </Placemark>
  <Placemark><name>Empty</name></Placemark>
  <Placemark><name>Broken</name><Point><coordinates>x,y</coordinates></Point></Placemark>
  <Placemark><name>Short</name><LineString><coordinates>1,1</coordinates></LineString></Placemark>
  <Placemark>
    <name>Flat</name>
    <Polygon><outerBoundaryIs><LinearRing><coordinates>1,1 2,2</coordinates></LinearRing></outerBoundaryIs></Polygon>
  </Placemark>
  <GroundOverlay><name>Picture</name></GroundOverlay>
</Document>
</kml>''';

void main() {
  group('MapFeature.fromKml', () {
    final features = MapFeature.fromKml(_kml);
    MapFeature named(String name, [GeometryType? type]) => features.firstWhere(
      (f) => f.properties['name'] == name && (type == null || f.type == type),
    );

    test('reads placemarks in nested folders, and leaves out broken ones', () {
      expect(features.map((f) => f.properties['name']), [
        'Gate',
        'Path',
        'Ring',
        'Park',
        'Mixed',
        'Mixed',
        'Mixed',
        'Drive',
        'Two drives',
      ]);
    });

    test('a point with its name, description, data and style', () {
      final gate = named('Gate');
      expect(gate.type, GeometryType.point);
      expect(gate.id, 'gate');
      expect(gate.geometry.single.single, const LatLng(52.5163, 13.3777));
      final properties = gate.properties;
      expect(properties['name'], 'Gate');
      expect(properties['description'], '<b>Big</b> gate');
      // Data is text, SchemaData is typed by its schema.
      expect(properties['height'], '26');
      expect(properties.containsKey('nothing'), isFalse);
      expect(properties['count'], 3);
      expect(properties['ratio'], 0.5);
      expect(properties['open'], true);
      expect(properties['label'], 'x');
      expect(properties['other'], 'y');
      // The style through the style map's normal style.
      expect(properties['stroke'], '#ff0000');
      expect(properties['stroke-opacity'], 1.0);
      expect(properties['stroke-width'], 4.0);
      expect(properties['fill'], '#00ff00');
      expect(properties['fill-opacity'], closeTo(127 / 255, 1e-9));
      expect(properties['icon'], 'https://example.com/pin.png');
      expect(properties['icon-color'], '#ffff00');
      expect(properties['icon-scale'], 1.5);
    });

    test('lines, with their heights', () {
      final path = named('Path');
      expect(path.type, GeometryType.lineString);
      expect(path.paths.single, const [
        LatLng(52.51, 13.37),
        LatLng(52.52, 13.38),
        LatLng(52.53, 13.39),
      ]);
      expect(path.properties['stroke'], '#0000ff');
      expect(path.properties['stroke-opacity'], closeTo(128 / 255, 1e-9));
      expect(path.properties['stroke-width'], 2.5);
      expect(path.properties['elevations'], [
        [30.0, 31.0, 32.0],
      ]);
      // A ring on its own is a closed line.
      final ring = named('Ring');
      expect(ring.type, GeometryType.lineString);
      expect(ring.paths.single, hasLength(4));
      expect(ring.properties.containsKey('elevations'), isFalse);
    });

    test('a polygon with holes, and a style of its own over a shared one', () {
      final park = named('Park');
      expect(park.type, GeometryType.polygon);
      expect(park.paths, hasLength(4));
      expect(park.holes, [1, 2, 3]);
      expect(park.paths[1].first, const LatLng(1, 1));
      expect(park.properties['fill'], '#00ff00');
      expect(park.properties['fill-opacity'], 0.0);
      expect(park.properties['stroke-opacity'], 0.0);
      expect(park.properties['stroke'], '#ff0000');
    });

    test('multi-geometries become a feature per kind of geometry', () {
      final points = named('Mixed', GeometryType.point);
      expect(points.geometry.single, const [LatLng(5, 5), LatLng(6, 6)]);
      final lines = named('Mixed', GeometryType.lineString);
      expect(lines.paths, hasLength(1));
      final polygons = named('Mixed', GeometryType.polygon);
      expect(polygons.paths.single.first, const LatLng(7, 7));
    });

    test('tracks with their times and heights', () {
      final drive = named('Drive');
      expect(drive.type, GeometryType.lineString);
      expect(drive.paths.single, const [
        LatLng(52.0, 13.0),
        LatLng(52.1, 13.1),
      ]);
      expect(drive.properties['times'], [
        [DateTime.utc(2026, 5, 1, 10), null],
      ]);
      expect(drive.properties['elevations'], [
        [100.0, 110.0],
      ]);
      final two = named('Two drives');
      expect(two.paths, hasLength(2));
      expect(two.properties.containsKey('times'), isFalse);
    });

    test('reads the bytes of a file', () {
      final fromBytes = MapFeature.fromKml(utf8.encode(_kml));
      expect(fromBytes, hasLength(features.length));
      final latin = latin1.encode(
        '<?xml version="1.0" encoding="ISO-8859-1"?>'
        '<kml><Placemark><name>Café</name>'
        '<Point><coordinates>1,2</coordinates></Point></Placemark></kml>',
      );
      expect(MapFeature.fromKml(latin).single.properties['name'], 'Café');
    });

    test('a placemark right under the root, without namespace', () {
      final single = MapFeature.fromKml(
        '<kml><Placemark><Point><coordinates>1,2</coordinates></Point>'
        '</Placemark></kml>',
      ).single;
      expect(single.geometry.single.single, const LatLng(2, 1));
      expect(single.properties, isEmpty);
      expect(single.id, isNull);
    });

    test('what is not KML is refused', () {
      expect(
        () => MapFeature.fromKml('<gpx></gpx>'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('KML'),
          ),
        ),
      );
      expect(
        () => MapFeature.fromKml('<kml><Document></kml>'),
        throwsFormatException,
      );
      expect(
        () => MapFeature.fromKml([0x50, 0x4B, 0x03, 0x04, 0, 0]),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('KMZ'),
          ),
        ),
      );
      expect(MapFeature.fromKml('<kml/>'), isEmpty);
    });

    test('documents with broken text throw a FormatException or nothing', () {
      final random = math.Random(13);
      const alphabet = '<>/!?-[]&;#"\'= \nabcx:0123456789.,';
      for (var round = 0; round < 2000; round++) {
        final chars = _kml.split('');
        for (var k = 0; k <= random.nextInt(4); k++) {
          final at = random.nextInt(chars.length);
          final char = alphabet[random.nextInt(alphabet.length)];
          switch (random.nextInt(3)) {
            case 0:
              chars[at] = char;
            case 1:
              chars.removeAt(at);
            default:
              chars.insert(at, char);
          }
        }
        final text = chars.join();
        try {
          MapFeature.fromKml(text);
          MapFeature.fromKml(utf8.encode(text));
        } on FormatException {
          // What the reader may throw.
        }
      }
    });
  });

  test('MapData.kml', () {
    final data = MapData.kml(_kml, maxZoom: 14, attribution: 'Me');
    expect(data.features, hasLength(9));
    expect(data.maxZoom, 14);
    expect(data.attribution, 'Me');
    expect(data.bounds, isNotNull);
  });
}
