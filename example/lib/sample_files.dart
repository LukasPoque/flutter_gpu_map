import 'dart:convert';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';

/// The data of a small file of each format that `MapData` reads, made up
/// for the example (`&file=gpx`): places, paths and areas in the
/// Tiergarten in Berlin.
MapData readSampleFile(String format) => switch (format) {
  'kml' => MapData.kml(_kml),
  'kmz' => MapData.kmz(base64Decode(_kmz)),
  'gpx' => MapData.gpx(_gpx),
  'topojson' => MapData.topoJson(_topoJson),
  'fgb' => MapData.flatGeobuf(base64Decode(_flatGeobuf)),
  'shp' => MapData.shapefile(
    shp: base64Decode(_shp),
    dbf: base64Decode(_dbf),
    prj: _prj,
    cpg: 'UTF-8',
  ),
  _ => throw ArgumentError.value(format, 'format', 'No sample file'),
};

/// A walk with sights, paths in their own colors, a meadow with a pond and
/// a lake, with shared styles, a style of its own and extended data.
const _kml = '''<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2">
<Document>
  <name>A walk in the Tiergarten</name>
  <Style id="path">
    <LineStyle><color>ffc0392b</color><width>5</width></LineStyle>
  </Style>
  <Style id="meadow">
    <LineStyle><color>ff327d2e</color><width>2</width></LineStyle>
    <PolyStyle><color>66327d2e</color></PolyStyle>
  </Style>
  <Style id="sight">
    <IconStyle><color>ffe5881e</color><scale>1.2</scale></IconStyle>
  </Style>
  <Folder>
    <name>Sights</name>
    <Placemark>
      <name>Brandenburg Gate</name>
      <description>Start and end of the walk</description>
      <styleUrl>#sight</styleUrl>
      <Point><coordinates>13.37770,52.51627</coordinates></Point>
    </Placemark>
    <Placemark>
      <name>Victory Column</name>
      <styleUrl>#sight</styleUrl>
      <ExtendedData><Data name="height"><value>67</value></Data></ExtendedData>
      <Point><coordinates>13.35010,52.51450</coordinates></Point>
    </Placemark>
    <Placemark>
      <name>Bellevue Palace</name>
      <styleUrl>#sight</styleUrl>
      <Point><coordinates>13.35340,52.51750</coordinates></Point>
    </Placemark>
  </Folder>
  <Placemark>
    <name>Walk</name>
    <styleUrl>#path</styleUrl>
    <LineString><coordinates>
      13.37770,52.51627 13.37000,52.51600 13.36000,52.51540
      13.35300,52.51480 13.35010,52.51450 13.35200,52.51600
      13.35340,52.51750
    </coordinates></LineString>
  </Placemark>
  <Placemark>
    <name>Shortcut</name>
    <Style><LineStyle><color>ff00a5ff</color><width>3</width></LineStyle></Style>
    <LineString><coordinates>
      13.35340,52.51750 13.35900,52.51800 13.36500,52.51860 13.37300,52.51700
      13.37770,52.51627
    </coordinates></LineString>
  </Placemark>
  <Placemark>
    <name>Meadow</name>
    <styleUrl>#meadow</styleUrl>
    <Polygon>
      <outerBoundaryIs><LinearRing><coordinates>
        13.3550,52.5120 13.3650,52.5120 13.3650,52.5148 13.3550,52.5148 13.3550,52.5120
      </coordinates></LinearRing></outerBoundaryIs>
      <innerBoundaryIs><LinearRing><coordinates>
        13.3585,52.5128 13.3615,52.5128 13.3615,52.5138 13.3585,52.5138 13.3585,52.5128
      </coordinates></LinearRing></innerBoundaryIs>
    </Polygon>
  </Placemark>
  <Placemark>
    <name>Lake</name>
    <Style>
      <LineStyle><color>ffc0761e</color><width>1</width></LineStyle>
      <PolyStyle><color>aaf0c890</color></PolyStyle>
    </Style>
    <ExtendedData><Data name="depth"><value>2 m</value></Data></ExtendedData>
    <Polygon><outerBoundaryIs><LinearRing><coordinates>
      13.3420,52.5095 13.3470,52.5098 13.3480,52.5112 13.3430,52.5115 13.3420,52.5095
    </coordinates></LinearRing></outerBoundaryIs></Polygon>
  </Placemark>
</Document>
</kml>''';

/// A morning run with heights and times, two waypoints and the route that
/// was planned.
const _gpx = '''<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="flutter_gpu_map example"
    xmlns="http://www.topografix.com/GPX/1/1">
  <metadata><name>Morning run</name></metadata>
  <wpt lat="52.51627" lon="13.37770"><ele>34</ele><name>Start</name><sym>Flag</sym></wpt>
  <wpt lat="52.51450" lon="13.35010"><ele>38</ele><name>Halfway</name><sym>Monument</sym></wpt>
  <rte>
    <name>Plan</name>
    <rtept lat="52.51627" lon="13.37770"/>
    <rtept lat="52.51450" lon="13.35010"/>
    <rtept lat="52.51120" lon="13.36400"/>
    <rtept lat="52.51627" lon="13.37770"/>
  </rte>
  <trk>
    <name>Run</name>
    <type>running</type>
    <trkseg>
      <trkpt lat="52.51627" lon="13.37770"><ele>34.0</ele><time>2026-06-01T06:00:00Z</time></trkpt>
      <trkpt lat="52.51610" lon="13.37200"><ele>34.6</ele><time>2026-06-01T06:01:50Z</time></trkpt>
      <trkpt lat="52.51580" lon="13.36500"><ele>35.4</ele><time>2026-06-01T06:04:05Z</time></trkpt>
      <trkpt lat="52.51540" lon="13.35900"><ele>36.1</ele><time>2026-06-01T06:06:00Z</time></trkpt>
      <trkpt lat="52.51490" lon="13.35300"><ele>37.5</ele><time>2026-06-01T06:07:55Z</time></trkpt>
      <trkpt lat="52.51530" lon="13.35050"><ele>38.0</ele><time>2026-06-01T06:08:50Z</time></trkpt>
      <trkpt lat="52.51450" lon="13.34900"><ele>38.2</ele><time>2026-06-01T06:09:40Z</time></trkpt>
      <trkpt lat="52.51380" lon="13.35050"><ele>37.9</ele><time>2026-06-01T06:10:35Z</time></trkpt>
    </trkseg>
    <trkseg>
      <trkpt lat="52.51300" lon="13.35300"><ele>37.0</ele><time>2026-06-01T06:13:00Z</time></trkpt>
      <trkpt lat="52.51200" lon="13.35800"><ele>36.2</ele><time>2026-06-01T06:14:50Z</time></trkpt>
      <trkpt lat="52.51120" lon="13.36400"><ele>35.5</ele><time>2026-06-01T06:16:45Z</time></trkpt>
      <trkpt lat="52.51200" lon="13.37000"><ele>34.8</ele><time>2026-06-01T06:18:40Z</time></trkpt>
      <trkpt lat="52.51450" lon="13.37600"><ele>34.2</ele><time>2026-06-01T06:21:00Z</time></trkpt>
      <trkpt lat="52.51627" lon="13.37770"><ele>34.0</ele><time>2026-06-01T06:22:15Z</time></trkpt>
    </trkseg>
  </trk>
</gpx>''';

/// Three quarters that share their borders, quantized, and the shared
/// borders as lines of their own.
const _topoJson = '''{
  "type": "Topology",
  "transform": {"scale": [0.001075, 0.001], "translate": [13.335, 52.509]},
  "objects": {
    "quarters": {
      "type": "GeometryCollection",
      "geometries": [
        {"type": "Polygon", "id": "w", "properties": {"name": "West quarter"}, "arcs": [[0, 2]]},
        {"type": "Polygon", "id": "m", "properties": {"name": "Middle quarter"}, "arcs": [[3, 1, 4, -1]]},
        {"type": "Polygon", "id": "e", "properties": {"name": "East quarter"}, "arcs": [[-2, -6]]}
      ]
    },
    "borders": {"type": "MultiLineString", "arcs": [[0], [1]]}
  },
  "arcs": [
    [[14, 0], [0, 10]],
    [[28, 0], [0, 10]],
    [[14, 10], [-14, 0], [0, -10], [14, 0]],
    [[14, 0], [14, 0]],
    [[28, 10], [-14, 0]],
    [[28, 10], [12, 0], [0, -10], [-12, 0]]
  ]
}''';

const _prj =
    'GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",'
    'SPHEROID["WGS_1984",6378137.0,298.257223563]],'
    'PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]';

/// The KML above in a KMZ archive.
const _kmz =
    'UEsDBBQAAAgIAAAAAAAAAAAAEQMAAMEKAAAHAAMAZG9jLmttbAECA61W32+bMBB+z19hsdct'
    'BhN+ZHKo1nWdKnVStbTbswtOYgXsyDhN899PxhDAhTad+oJ85zv7u++O8+GL5yIHT1SWTPCF'
    '401dB1Ceiozx9cJ5uL/+EjsXyQRvixw8FzkvF85Gqd1XCA+Hw1TsKF+zcsqpgtsih2iKnGSC'
    'r0S6LyhXyQQAzElBk2/gQPItYByoDQX3jMo1kYpyDKttbbdUx5wCli2cHVEbR+sAwLeM02on'
    'wanIhUxWq9T15+gRQyPjA8vUJgkwNAsMWxd9LGyX7Q0FJZk4vHKHj6IMUesONHIHAPhO5Mfe'
    'EWFoHQFbk1FYJVtvVIPqJhXcQkWDOPbaI8uU5DTxpghDs8SwdbIuuRZ5RmV9dMX5Ul9WtgnQ'
    'UeQkpQWRWyM3lpeS8Izyx71cg59E0a4PADijZSrZTjHBk6UiUgHCM0B5BsSqSrdOPYZds8a1'
    '1PgeZJ58qkLH8KRoLO4E40ozIGTGOFG0TDx/6kdR5H4O0DTwQhRpQtptzTQztacpsGIai/EP'
    'S5WQR/Bd5PuCWxG+DfPHs6I8o9kVUSTB+gv0CQtnQ01O8RPJ9zQJIwzNCkNjC3uub4QduF4d'
    '9ixwPyLsS5rn9GlPwR3RBu+OewynP6txRu/BiWFbpjZig/dvVUqdkm0h6q5hI6x/bcn4ug+y'
    'xv+ilIzGdRuN61aa8KQJZm7HN/Ab/Sw2lr0MGQ3qnNbz7XBUs9EnqgN+8pKrQX6WGyFVulc9'
    'juouMtDmXJcEq5XV5vyhNtfpJefR2gvPaOYNEXFDa3DShEYTnQiNemT1kvRRZP2qXoGRcirq'
    'TaugdBdfdzqY2CsqL8WeZ0Qeb0rDMpG/x6ipyQnqaNCJiGF5FvftbRk1JA3R0cCANsjGh3H+'
    'P+DjoL7cgAm9EdmP+/a2jOJzwNsgm8bRJuKsZN+SLR34KxoEg3NGFHr2DOCNzgBDUwAhKzeN'
    '5+7IFNB7ol97RTK60yNR/YggUJzxipxK9d01qpM0Q6bC3Hlg5KiRTRJncV2BHjKy38iB7T/6'
    'u47W53h2MWxnS6xHzuQfUEsBAhQAFAAACAgAAAAAAAAAAAARAwAAwQoAAAcAAAAAAAAAAAAA'
    'AAAAAAAAAGRvYy5rbWxQSwUGAAAAAAEAAQA1AAAAOQMAAA4AbWFkZSBpbiBhIHRlc3Q=';

/// Sights, a path and a square, with columns of several types.
const _flatGeobuf =
    'ZmdiA2ZnYgCRAQAAJAAAABoAXAAEAAwAFAAAAAAAAAAAADwARABMAFQAAAAAAAAAIAAAAFgA'
    'AAAAAAAAXAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'UAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAA/AAAAAAAAAAEAAAAdGVzdAAAAAAEAAAAexSuR+G6'
    'KkBgdk8eFkJKQMP1KFyPwipAtMh2vp9CSkAEAAAAGAAAADwAAABgAAAAjAAAAAgAFAAEAAwA'
    'CAAAABAAAAAAAAAACwAAAAAAAAAEAAAAbmFtZQAAAAAIABQABAAMAAgAAAAQAAAAAAAAAAsA'
    'AAAAAAAABAAAAGtpbmQAAAAACAAUAAQADAAIAAAAEAAAAAAAAAAFAAAAAAAAAAgAAAB2aXNp'
    'dG9ycwAAAAAIABQABAAMAAAAAAAMAAAAEAAAAAAAAAANAAAAAAAAAAYAAABvcGVuZWQAAAgA'
    'FAAEAAwACAAAABAAAAAAAAAA5hAAAAAAAAAEAAAARVBTRwC8AAAADAAAAAgAFAAEAAwACAAA'
    'ACQAAAAAAAAAcAAAAAAAAAASADwAAAAMAAAAAAAAAAAANAAAABQAAAAAAAAAAAAAADQAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAACAAAAGw3g'
    'LZDAKkBR2ht8YUJKQDAAAAAAAAkAAABSZWljaHN0YWcBAAUAAABzaWdodAIAwMYtAAMACgAA'
    'ADE4OTQtMTItMDW9AAAADAAAAAgAFAAEAAwACAAAACQAAAAAAAAAcAAAAAAAAAASADwAAAAM'
    'AAAAAAAAAAAANAAAABQAAAAAAAAAAAAAADQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAABAAAAAAAAAAAAAAACAAAA/mX35GHBKkBgdk8eFkJKQDEAAAAAABAAAABC'
    'cmFuZGVuYnVyZyBHYXRlAQAFAAAAc2lnaHQDAAoAAAAxNzkxLTA4LTA21gAAAAwAAAAIABQA'
    'BAAMAAgAAAAkAAAAAAAAAKAAAAAAAAAAEgA8AAAADAAAAAAAAAAAADQAAAAUAAAAAAAAAAAA'
    'AAA0AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAAAAAAAAAAAA'
    'CAAAAHsUrkfhuipAw/UoXI9CSkA9CtejcL0qQLTIdr6fQkpAAAAAAADAKkDRItv5fkJKQMP1'
    'KFyPwipA30+Nl25CSkAaAAAAAAAKAAAAU3ByZWUgcGF0aAEABAAAAHBhdGjwAAAADAAAAAgA'
    'FAAEAAwACAAAACQAAAAAAAAAsAAAAAAAAAASADwAAAAMAAAAAAAAAAAANAAAABQAAAAAAAAA'
    'AAAAADQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAADAAAAAAAAAAAA'
    'AAAKAAAAke18PzW+KkAK16NwPUJKQMdLN4lBwCpACtejcD1CSkDHSzeJQcAqQO58PzVeQkpA'
    'ke18PzW+KkDufD81XkJKQJHtfD81vipACtejcD1CSkAkAAAAAAASAAAAUGxhdHogZGVyIFJl'
    'cHVibGlrAQAGAAAAc3F1YXJl';

/// Gardens: polygons, one with a hole, with their names in UTF-8.
const _shp =
    'AAAnCgAAAAAAAAAAAAAAAAAAAAAAAAAAAAABKOgDAAAFAAAAi2zn+6mxKkDhehSuR0FKQGDl'
    '0CLbuSpA7nw/NV5CSkAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAABA'
    'BQAAALgehetRuCpA4XoUrkdBSkBg5dAi27kqQLbz/dR4QUpAAQAAAAUAAAAAAAAAuB6F61G4'
    'KkDhehSuR0FKQLgehetRuCpAtvP91HhBSkBg5dAi27kqQLbz/dR4QUpAYOXQItu5KkDhehSu'
    'R0FKQLgehetRuCpA4XoUrkdBSkAAAAACAAAAagUAAACmm8QgsLIqQKhXyjLEQUpA3bWEfNCz'
    'KkAZc9cS8kFKQAIAAAAKAAAAAAAAAAUAAACmm8QgsLIqQKhXyjLEQUpAppvEILCyKkAZc9cS'
    '8kFKQN21hHzQsypAGXPXEvJBSkDdtYR80LMqQKhXyjLEQUpAppvEILCyKkCoV8oyxEFKQInS'
    '3uALsypANs07TtFBSkD6fmq8dLMqQDbNO07RQUpA+n5qvHSzKkCL/WX35EFKQInS3uALsypA'
    'i/1l9+RBSkCJ0t7gC7MqQDbNO07RQUpAAAAAAwAAAEAFAAAAi2zn+6mxKkA1XrpJDEJKQNv5'
    'fmq8tCpA7nw/NV5CSkABAAAABQAAAAAAAACLbOf7qbEqQDVeukkMQkpAi2zn+6mxKkDufD81'
    'XkJKQNv5fmq8tCpA7nw/NV5CSkDb+X5qvLQqQDVeukkMQkpAi2zn+6mxKkA1XrpJDEJKQA==';

const _dbf =
    'A34MEwMAAAChADoAAAAAAAAAAAAAAAAAAAAAAAAAAABOQU1FAAAAAAAAAEMAAAAAKAAAAAAA'
    'AAAAAAAAAAAAAEFSRUFfSEEAAAAATgAAAAAIAQAAAAAAAAAAAAAAAAAAT1BFTkVEAAAAAABE'
    'AAAAAAgAAAAAAAAAAAAAAAAAAABGUkVFAAAAAAAAAEwAAAAAAQAAAAAAAAAAAAAAAAAAAA0g'
    'Um9zZW5nYXJ0ZW4gICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgMi4xMTkzMTA2'
    'MDFUIEdyb8OfZXIgU3Rlcm4gICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIDEuMDE5'
    'MzgwNDIwVCBFbmdsaXNjaGVyIEdhcnRlbiAgICAgICAgICAgICAgICAgICAgICAgICAgICA2'
    'LjUxOTUyMDYwMVQa';
