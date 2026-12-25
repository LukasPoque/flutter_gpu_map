import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_scene/scene.dart'
    show GradientSkySource, Scene, SkySource;
import 'package:vector_math/vector_math.dart' show Vector3;

import 'remote_stub.dart' if (dart.library.js_interop) 'remote_web.dart';
import 'sample_files.dart';

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'flutter_gpu_map',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2B6CB0)),
      home: const MapPage(),
    );
  }
}

/// The three kinds of map this package draws.
enum Demo {
  flat('2D', Icons.map_outlined),
  buildings('2.5D', Icons.location_city),
  tiles3d('3D Tiles', Icons.view_in_ar);

  const Demo(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// What the ground is drawn from.
enum BaseMap {
  vector('Vector (OpenFreeMap)', null),
  cyclingVector('Vector, for cycling', null),
  osm('OpenStreetMap', RasterSources.osm),
  topo('OpenTopoMap', RasterSources.openTopoMap),
  cycle('CyclOSM', RasterSources.cyclOsm),
  humanitarian('Humanitarian', RasterSources.osmHumanitarian),
  wms('OpenStreetMap WMS (terrestris)', _terrestrisWms);

  const BaseMap(this.label, this.source);

  final String label;

  /// The image tiles of this map, or null for the vector map.
  final RasterTileSource? source;
}

/// The free OpenStreetMap WMS of terrestris, without a key: one GetMap image
/// per tile, in EPSG:3857 (https://terrestris.de/en/products/free-osm-wms/).
/// Free up to a scale of about 1:25 000, which zoom 14 is still within;
/// closer in, the images of zoom 14 are enlarged.
const _terrestrisWms = RasterTileSource.wms(
  'https://ows.terrestris.de/osm/service',
  layers: ['OSM-WMS'],
  transparent: false,
  maxZoom: 14,
  attribution:
      '© OpenStreetMap contributors, © Natural Earth Data, '
      '© GEBCO Bathymetric Compilation Group 2019, © terrestris',
);

const _brandenburgGate = LatLng(52.5163, 13.3777);

/// Berlin's main station, whose floors are mapped in OpenStreetMap.
const _hauptbahnhof = LatLng(52.5251, 13.3694);

/// The Cesium Milk Truck of the glTF sample models: © Cesium, CC BY 4.0
/// (https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/CesiumMilkTruck).
/// The Cesium logo on it is a trademark of Cesium.
const _truck = ModelSource.url(
  'https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/main/'
  'Models/CesiumMilkTruck/glTF-Binary/CesiumMilkTruck.glb',
);

/// The scan of a statue of a horned lizard as Gaussian splats, from the
/// samples of the SPZ format (Niantic, MIT License).
const _statue = ModelSource.url(
  'https://raw.githubusercontent.com/nianticlabs/spz/main/samples/'
  'hornedlizard.spz',
);

/// Keys for the services that need one. Keep them out of the source: put
/// `GOOGLE_MAPS_API_KEY=...`, `CESIUM_ION_TOKEN=...` and
/// `INDOOREQUAL_API_KEY=...` in a file and run with
/// `--dart-define-from-file=<that file>`.
const _googleKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY');
const _ionToken = String.fromEnvironment('CESIUM_ION_TOKEN');
const _indoorKey = String.fromEnvironment('INDOOREQUAL_API_KEY');

/// What the 3D Tiles mode shows: Google's photorealistic model of the Earth
/// (with a key), or one of the free sample tilesets of the 3D Tiles
/// repository (Apache 2.0). The 1.0 samples stand near Philadelphia; the 1.1
/// samples have no place on the globe and are put there.
enum Tileset {
  google('Google photorealistic', ''),
  city('City blocks', '1.0/TilesetWithRequestVolume'),
  dragon('Dragon, levels of detail', '1.0/TilesetWithDiscreteLOD'),
  trees('Instanced trees', '1.0/TilesetWithTreeBillboards'),
  quadtree('Implicit quadtree', '1.1/SparseImplicitQuadtree', local: true),
  octree('Implicit octree', '1.1/SparseImplicitOctree', local: true),
  contents('Several contents', '1.1/MultipleContents', local: true),

  /// A radio mast as Gaussian splats, a test file of CesiumJS (Apache 2.0).
  /// The file has it 2.5 km up in the air.
  splats('Gaussian splats', '', heightOffset: -2815.5);

  const Tileset(
    this.label,
    this.path, {
    this.local = false,
    this.heightOffset = 0,
  });

  final String label;
  final String path;

  /// Whether the tileset is a model in its own coordinates.
  final bool local;

  /// Meters to put the tileset on the flat map.
  final double heightOffset;

  String get url => this == splats
      ? 'https://raw.githubusercontent.com/CesiumGS/cesium/main/Specs/Data/'
            'Cesium3DTiles/GaussianSplats/tower/tileset.json'
      : 'https://raw.githubusercontent.com/CesiumGS/3d-tiles-samples/main/'
            '$path/tileset.json';

  /// Where to look at it from.
  MapCamera get camera => this == splats
      ? const MapCamera(
          center: LatLng(44.516825, -93.17152),
          zoom: 19.6,
          pitch: 72,
          bearing: 25,
        )
      : const MapCamera(
          center: _sampleTilesetCenter,
          zoom: 18.2,
          pitch: 60,
          bearing: 25,
        );
}

const _sampleTilesetCenter = LatLng(40.0425, -75.6125);

/// Only the buildings of the vector map, to stand on an image map.
final _buildingsOnly = MapStyles.openFreeMap().copyWith(
  name: 'buildings',
  layers: [
    for (final layer in MapStyles.openFreeMap().layers)
      if (layer is ExtrusionStyle) layer,
  ],
);

class MapPage extends StatefulWidget {
  const MapPage({super.key});

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> with SingleTickerProviderStateMixin {
  late final MapController _controller;
  late Demo _demo;
  late BaseMap _base;
  TrailKind? _trails;
  bool _dark = false;
  bool _terrain = false;
  bool _hillshade = false;
  bool _contours = false;

  /// A style read from a MapLibre style document (the `style` parameter).
  MapStyle? _jsonStyle;

  /// The tileset of the 3D Tiles mode, and one put on top of it that
  /// replaces it where it stands.
  Tileset _tileset = Tileset.city;
  Tileset? _overlay;

  /// The address of a tileset to show instead of the samples.
  String? _tilesetUrl;

  /// Captures of one place at different times (`&timeline=url,url`), and the
  /// one that is shown.
  List<Tiles3DLayer> _captures = const [];
  int _capture = 0;

  /// Whether the start parameters say where to look at first.
  bool _placed = false;

  /// A Cesium ion asset put on top of everything (a survey of a building,
  /// say), replacing what is under it.
  int? _ionAsset;

  /// `&cut=7`: cuts a hole into what is under the asset, that many meters
  /// around its middle, instead of lowering it; with 0 along the outline of
  /// the asset.
  double? _cut;
  List<LatLng>? _cutOutline;

  /// Whether Google's model comes through Cesium ion, which serves it also
  /// where Google itself does not (the European Economic Area). With a token
  /// of ion, unless `&google=key` asks for Google's own server.
  bool _googleThroughIon = _ionToken.isNotEmpty;

  bool get _hasGoogle => _googleKey.isNotEmpty || _ionToken.isNotEmpty;

  /// Whether the tilesets on top replace what is under them (`&replace=0`
  /// turns that off, to compare).
  bool _replace = true;

  /// Keeps what the map downloads, in the app's own folder; null until it
  /// is open. `&offline=1` starts without the network, `&download=1`
  /// saves the first view for that.
  MapCache? _cache;
  bool _offline = false;
  bool _flat = false;

  /// The sky above the horizon: `&sky=0` for none, `&sky=sun` for one with
  /// a low sun in the southeast, `&sky=sunset` for a sky of the app's own
  /// (any sky source of flutter_scene; here its gradient sky in the colors
  /// of an evening).
  MapSky? _sky = const MapSky();

  /// Dots on the points of interest (`&circles=1`) and a heatmap of them
  /// (`&heat=1`), on the vector map.
  bool _circles = false;
  bool _heat = false;

  /// Values worked out from the properties of each feature
  /// (`&expressions=1`), on the vector map: buildings colored by their
  /// height, the names of major roads with their numbers, the names of
  /// places larger the more important they are.
  bool _expressions = false;

  /// Data of the app's own on the map (`&shapes=1`): a route, an area with
  /// a hole, and places from GeoJSON.
  bool _shapes = false;

  /// The floors of buildings from indoor= (`&indoor=1`, with a key), and
  /// the level they show.
  bool _indoor = false;
  final _floors = MapFloorController();

  static const _route = [
    LatLng(52.51628, 13.37771),
    LatLng(52.51610, 13.37300),
    LatLng(52.51520, 13.36650),
    LatLng(52.51455, 13.35010),
    LatLng(52.51190, 13.35050),
    LatLng(52.50960, 13.35900),
    LatLng(52.50985, 13.37600),
    LatLng(52.51370, 13.37700),
    LatLng(52.51628, 13.37771),
  ];

  /// Lines of every kind (`&lines=1`): a boulevard colored from green to
  /// red along its length, a ride colored by its speed at every point, two
  /// routes side by side on one street, a street of arrows, flights along
  /// great circles (zoom out to see them), and a tour whose travelled part
  /// disappears behind the traveller.
  bool _lines = false;

  /// How far along the tour the traveller is, from 0 to 1.
  double _travelled = 0;
  Ticker? _travel;

  /// From the Brandenburg Gate along Unter den Linden to Alexanderplatz.
  static const _boulevard = [
    LatLng(52.51628, 13.37771),
    LatLng(52.51700, 13.38900),
    LatLng(52.51785, 13.39700),
    LatLng(52.51900, 13.40300),
    LatLng(52.52190, 13.41320),
  ];

  /// A ride south along Friedrichstraße, and how fast it went at every
  /// point: blue slow, red fast.
  static final _ride = [
    for (var i = 0; i <= 40; i++)
      LatLng(52.5255 - i * 0.00055, 13.3884 + 0.0003 * math.sin(i / 4)),
  ];
  static final _rideSpeeds = [
    for (var i = 0; i <= 40; i++)
      HSVColor.fromAHSV(
        1,
        240 * (0.5 + 0.5 * math.sin(i / 5)),
        0.85,
        0.95,
      ).toColor(),
  ];

  /// Leipziger Straße, which two routes share.
  static const _sharedStreet = [
    LatLng(52.50960, 13.37600),
    LatLng(52.51045, 13.38800),
    LatLng(52.51090, 13.39600),
    LatLng(52.51130, 13.40400),
  ];

  /// Wilhelmstraße, drawn with arrows that point the way.
  static final _oneWay = MapData([
    MapFeature.line(const [
      LatLng(52.50500, 13.38350),
      LatLng(52.51250, 13.38280),
      LatLng(52.51600, 13.38120),
    ]),
  ]);

  /// The arrow the street of arrows is drawn with, painted here.
  late final _arrows = SpriteSheet.paint({
    'arrow': SpritePainter(const Size(14, 8), (canvas, size) {
      canvas.drawPath(
        Path()
          ..moveTo(4, 1.5)
          ..lineTo(10, size.height / 2)
          ..lineTo(4, size.height - 1.5),
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }),
  });

  /// A tour from Gendarmenmarkt around the Museum Island.
  static const _tour = [
    LatLng(52.51370, 13.39250),
    LatLng(52.51690, 13.39420),
    LatLng(52.51950, 13.39880),
    LatLng(52.51830, 13.40580),
    LatLng(52.51420, 13.40490),
    LatLng(52.51210, 13.40000),
  ];

  /// Where on the tour the traveller is at [travelled] of its length.
  static LatLng _alongTour(double travelled) {
    final lengths = [
      for (var i = 1; i < _tour.length; i++) _tour[i - 1].distanceTo(_tour[i]),
    ];
    var left = travelled * lengths.fold(0.0, (a, b) => a + b);
    for (var i = 0; i < lengths.length; i++) {
      if (left <= lengths[i] || i == lengths.length - 1) {
        final t = (left / lengths[i]).clamp(0.0, 1.0);
        final a = _tour[i], b = _tour[i + 1];
        return LatLng(
          a.latitude + (b.latitude - a.latitude) * t,
          a.longitude + (b.longitude - a.longitude) * t,
        );
      }
      left -= lengths[i];
    }
    return _tour.last;
  }

  static final _places = MapData.geoJson({
    'type': 'FeatureCollection',
    'features': [
      for (final (name, lng, lat) in const [
        ('Start', 13.37771, 52.51628),
        ('Victory Column', 13.35010, 52.51455),
        ('Zoo', 13.35900, 52.50960),
        ('Potsdamer Platz', 13.37600, 52.50985),
      ])
        {
          'type': 'Feature',
          'properties': {'name': name},
          'geometry': {
            'type': 'Point',
            'coordinates': [lng, lat],
          },
        },
    ],
  });

  /// The data of a small file of the app's own (`&file=gpx`): KML, KMZ,
  /// GPX, TopoJSON, FlatGeobuf or a shapefile, with the style layers it is
  /// drawn with.
  MapData? _file;
  List<StyleLayer> _fileStyles = const [];

  /// Style layers for the data of a file: the colors of a KML file's own
  /// styles where it has them, plain ones for the rest.
  static List<StyleLayer> _stylesFor(MapData data) {
    final fills = <String, double>{}, strokes = <String, double>{};
    for (final feature in data.features) {
      final properties = feature.properties;
      if (properties['fill'] case final String fill) {
        fills[fill] ??= (properties['fill-opacity'] as num?)?.toDouble() ?? 1;
      }
      if (properties['stroke'] case final String stroke) {
        strokes[stroke] ??=
            (properties['stroke-width'] as num?)?.toDouble() ?? 2;
      }
    }
    Color color(String css, [double opacity = 1]) =>
        (parseCssColor(css) ?? const Color(0xFF000000)).withValues(
          alpha: opacity,
        );
    return [
      const FillStyle(
        id: 'areas',
        filter: Filter.notHas('fill'),
        color: ZoomColor(Color(0x552E7D32)),
      ),
      for (final MapEntry(key: fill, value: opacity) in fills.entries)
        FillStyle(
          id: 'fill $fill',
          filter: Filter.eq('fill', fill),
          color: ZoomColor(color(fill, opacity)),
        ),
      const LineStyle(
        id: 'lines',
        filter: Filter.notHas('stroke'),
        color: ZoomColor(Color(0xFF1565C0)),
        width: ZoomDouble(3),
        cap: LineCap.round,
        join: LineJoin.round,
      ),
      for (final MapEntry(key: stroke, value: width) in strokes.entries)
        LineStyle(
          id: 'stroke $stroke',
          filter: Filter.eq('stroke', stroke),
          color: ZoomColor(color(stroke)),
          width: ZoomDouble(width),
          cap: LineCap.round,
          join: LineJoin.round,
        ),
      const CircleStyle(
        id: 'points',
        filter: Filter.geometry(GeometryType.point),
        radius: ZoomDouble(6),
        color: ZoomColor(Color(0xFFFFFFFF)),
        strokeWidth: ZoomDouble(3),
        strokeColor: ZoomColor(Color(0xFF1565C0)),
      ),
      const SymbolStyle(
        id: 'names',
        textProperties: ['name', 'NAME'],
        size: ZoomDouble(13),
        fontWeight: 700,
        color: ZoomColor(Color(0xFF0D47A1)),
        haloWidth: ZoomDouble(2),
      ),
    ];
  }

  /// Reads the sample file of [format], and flies to it unless the start
  /// parameters set the camera.
  void _openFile(String format, {required bool fit}) {
    try {
      final data = readSampleFile(format);
      _file = data;
      _fileStyles = _stylesFor(data);
      _cacheStatus = '$format: ${data.features.length} features';
      // What a GPX track says about itself: length, time and climb.
      for (final feature in data.features) {
        if (feature.properties['kind'] != 'track') continue;
        final times = feature.properties['times'] as List<List<DateTime?>>?;
        final heights =
            feature.properties['elevations'] as List<List<double?>>?;
        var meters = 0.0, climb = 0.0;
        for (final (i, line) in feature.paths.indexed) {
          for (var k = 1; k < line.length; k++) {
            meters += line[k - 1].distanceTo(line[k]);
            final (h0, h1) = (heights?[i][k - 1], heights?[i][k]);
            if (h0 != null && h1 != null && h1 > h0) climb += h1 - h0;
          }
        }
        final stamps = [...?times?.expand((t) => t).nonNulls];
        final minutes = stamps.length < 2
            ? null
            : stamps.last.difference(stamps.first).inMinutes;
        _cacheStatus =
            '${feature.properties['name']}: '
            '${(meters / 1000).toStringAsFixed(1)} km'
            '${minutes == null ? '' : ', $minutes min'}, '
            '${climb.round()} m up';
      }
      debugPrint('File: $_cacheStatus');
      final bounds = data.bounds;
      if (fit && bounds != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _controller.fitBounds(bounds, duration: Duration.zero),
        );
      }
    } on Object catch (error) {
      debugPrint('Could not read the $format sample: $error');
    }
  }

  /// Markers drawn on the GPU (`&markers=5000`): that many of them spread
  /// over Berlin, gathered into clusters unless `&cluster=0`. Each place
  /// has a number of seats; a cluster adds them up.
  List<MapPin> _markers = const [];
  bool _cluster = true;

  /// Whether the markers and the names of the app's places leave the
  /// labels of the map under them alone (`&ignore=1`): by default they
  /// keep those labels away (`ignorePlacement`).
  bool _ignorePlacement = false;

  static const _clustering = MapClustering(
    totals: {
      'seats': ClusterTotal.sum('seats'),
      'most': ClusterTotal.max('seats'),
    },
  );

  static List<MapPin> _randomMarkers(int count, {bool draggable = false}) {
    final random = math.Random(1);
    // A random of its own, so the places stay where they were.
    final seats = math.Random(2);
    // Around a few centers, as places of a city are.
    const centers = [
      LatLng(52.5200, 13.4050),
      LatLng(52.5163, 13.3777),
      LatLng(52.5075, 13.3320),
      LatLng(52.4990, 13.4180),
      LatLng(52.5400, 13.4130),
    ];
    double spread() =>
        (random.nextDouble() +
            random.nextDouble() +
            random.nextDouble() -
            1.5) *
        0.02;
    return [
      for (var i = 0; i < count; i++)
        MapPin(
          position: LatLng(
            centers[i % centers.length].latitude + spread(),
            centers[i % centers.length].longitude + spread() * 1.6,
          ),
          icon: i % 7 == 0
              ? const MarkerIcon.dot(color: Color(0xFF2E7D32))
              : const MarkerIcon.pin(),
          label: i % 50 == 0 ? 'Place $i' : null,
          data: i,
          properties: {'seats': 4 + seats.nextInt(120)},
        ),
      // One that is easy to find: on the Brandenburg Gate.
      if (count > 0)
        MapPin(
          position: _brandenburgGate,
          icon: const MarkerIcon.pin(color: Color(0xFF6A1B9A), size: 44),
          label: 'Gate',
          data: 'gate',
          draggable: draggable,
        ),
    ];
  }

  /// `&dots=200000`: that many small markers in made-up places around the
  /// cities of Europe, colored by how far from the city they are.
  List<MapPin> _dots = const [];

  static List<MapPin> _cityDots(int count) {
    const cities = [
      (52.52, 13.40, 9), (53.55, 9.99, 5), (48.14, 11.58, 5), //
      (50.94, 6.96, 6), (50.11, 8.68, 4), (48.86, 2.35, 12),
      (45.76, 4.84, 4), (43.30, 5.37, 4), (44.84, -0.58, 3),
      (51.51, -0.13, 12), (53.48, -2.24, 6), (55.86, -4.25, 3),
      (53.35, -6.26, 3), (52.37, 4.90, 6), (50.85, 4.35, 5),
      (47.38, 8.54, 3), (48.21, 16.37, 5), (50.08, 14.44, 4),
      (52.23, 21.01, 5), (50.06, 19.94, 4), (47.50, 19.04, 4),
      (45.46, 9.19, 7), (41.90, 12.50, 6), (40.85, 14.27, 5),
      (40.42, -3.70, 8), (41.39, 2.17, 6), (38.72, -9.14, 5),
      (55.68, 12.57, 4), (59.33, 18.07, 4), (59.91, 10.75, 3),
      (44.43, 26.10, 4), (42.70, 23.32, 3), (37.98, 23.73, 5),
      (44.79, 20.45, 3), (45.81, 15.98, 2), (54.69, 25.28, 2),
    ];
    const colors = [
      MarkerIcon.dot(color: Color(0xFFFFF3B0), size: 9, borderWidth: 0),
      MarkerIcon.dot(color: Color(0xFFFFC145), size: 8, borderWidth: 0),
      MarkerIcon.dot(color: Color(0xFFFF6B35), size: 7, borderWidth: 0),
      MarkerIcon.dot(color: Color(0xFFD7316B), size: 6, borderWidth: 0),
      MarkerIcon.dot(color: Color(0xFF7B4BDB), size: 5, borderWidth: 0),
    ];
    final random = math.Random(3);
    final drawn = [
      for (final city in cities)
        for (var i = 0; i < city.$3; i++) city,
    ];
    return [
      for (var i = 0; i < count; i++)
        () {
          final (latitude, longitude, size) = drawn[i % drawn.length];
          // Dense in the middle, thinner outside.
          final far = -math.log(1 - random.nextDouble() * 0.998) / 6.2;
          final distance = far * (0.7 + size * 0.09);
          final angle = random.nextDouble() * 2 * math.pi;
          return MapPin(
            position: LatLng(
              latitude + distance * math.sin(angle),
              longitude +
                  distance *
                      math.cos(angle) /
                      math.cos(latitude * math.pi / 180),
            ),
            icon: colors[math.min(4, (far * 9).floor())],
            data: i,
          );
        }(),
    ];
  }

  /// `&bounds=1` keeps the whole view over Berlin, `&bounds=center` only
  /// the center of the camera; `&gestures=flat` leaves out turning and
  /// tilting, `&events=1` prints when the camera comes to rest.
  CameraBoundsMode? _bounds;
  bool _flatGestures = false;
  bool _events = false;

  /// `&hover=1` shows what the mouse is over; `&features=1` prints what the
  /// map draws in view whenever a view is completely drawn.
  bool _hoverInfo = false;

  // `&state=1`: places light up under the mouse and stay marked once
  // tapped (feature state).
  bool _featureStates = false;
  int? _hoveredPlace;
  MapLayer? _placesLayer;
  bool _listFeatures = false;

  /// `&drag=1`: the red marker and the violet GPU marker on the Brandenburg
  /// Gate can be dragged; `&popup=1`: a tap on the vector map opens a popup
  /// with what was tapped.
  bool _drag = false;
  bool _popups = false;

  /// `&models=1`: milk trucks on Pariser Platz, 3D models of a glTF file
  /// that is loaded once. They face different ways, one stands in the air
  /// leaning into a turn, one flies at 60 m above sea level, and the one
  /// in front of the Brandenburg Gate can be dragged.
  List<MapModel> _models = const [];
  String? _modelCredit;

  /// `&splats=1`: the scan of a statue and what stands around it as Gaussian
  /// splats, on the open field of Berlin's old airport. It can be dragged.
  static const _statues = [
    MapModel(
      source: _statue,
      position: LatLng(52.4750, 13.4030),
      altitude: 6,
      scale: 6,
      draggable: true,
      data: 'Statue',
    ),
  ];

  static const _fleet = [
    MapModel(
      source: _truck,
      position: LatLng(52.51628, 13.37862),
      heading: 90,
      minPixelSize: 24,
      draggable: true,
      data: 'truck at the gate (drag it)',
    ),
    MapModel(
      source: _truck,
      position: LatLng(52.51645, 13.37905),
      heading: 270,
      minPixelSize: 24,
      data: 'truck heading west',
    ),
    MapModel(
      source: _truck,
      position: LatLng(52.51608, 13.37925),
      minPixelSize: 24,
      data: 'truck heading north',
    ),
    MapModel(
      source: _truck,
      position: LatLng(52.51660, 13.37960),
      heading: 135,
      minPixelSize: 24,
      data: 'truck heading southeast',
    ),
    MapModel(
      source: _truck,
      position: LatLng(52.51625, 13.37990),
      altitude: 25,
      heading: 60,
      pitch: 15,
      roll: 20,
      minPixelSize: 24,
      data: 'truck 25 m above the ground, nose up, leaning right',
    ),
    MapModel(
      source: _truck,
      position: LatLng(52.51600, 13.37860),
      altitude: 60,
      altitudeMode: AltitudeMode.sea,
      heading: 200,
      scale: 2,
      minPixelSize: 24,
      data: 'truck twice as large, 60 m above sea level',
    ),
  ];

  /// `&location=1`: a made-up walk around the Tiergarten as the location of
  /// the user, one place a second, with an accuracy and a heading.
  Timer? _walk;
  MapUserLocation? _here;

  void _startWalk() {
    const center = LatLng(52.5145, 13.3600);
    var step = 0;
    void next() {
      // A loop of about 1.4 km, once around in four minutes.
      final a = step / 240 * 2 * math.pi;
      final position = LatLng(
        center.latitude + 0.0025 * math.cos(a),
        center.longitude + 0.0045 * math.sin(a),
      );
      // Moving clockwise: the heading is along the loop.
      final heading =
          (math.atan2(math.cos(a) * 0.0045 * 0.61, -math.sin(a) * 0.0025) *
                  180 /
                  math.pi +
              360) %
          360;
      setState(
        () => _here = MapUserLocation(
          position: position,
          accuracy: 12 + 10 * math.sin(step / 7),
          heading: heading,
        ),
      );
      step++;
    }

    next();
    _walk = Timer.periodic(const Duration(seconds: 1), (_) => next());
  }

  /// `&vehicles=200`: vehicles that drive through Berlin, a marker each of
  /// a `MarkerLayer` without clusters that the app builds again every
  /// second: flat arrows and upright ones turned to their heading, pins in
  /// a z order, half transparent dots. They glide to each new place.
  List<MapPin> _vehicles = const [];
  int _vehicleCount = 0;
  Timer? _vehicleTimer;
  ui.Image? _arrow;

  /// Streets of Berlin the vehicles drive to and fro.
  static const _streets = [
    // Unter den Linden and Karl-Liebknecht-Straße.
    [
      LatLng(52.5163, 13.3777),
      LatLng(52.5172, 13.3890),
      LatLng(52.5185, 13.3990),
      LatLng(52.5219, 13.4132),
    ],
    // Friedrichstraße.
    [
      LatLng(52.5313, 13.3849),
      LatLng(52.5200, 13.3880),
      LatLng(52.5070, 13.3903),
      LatLng(52.5009, 13.3904),
    ],
    // Leipziger Straße.
    [
      LatLng(52.5095, 13.3768),
      LatLng(52.5104, 13.3905),
      LatLng(52.5113, 13.4040),
    ],
    // Straße des 17. Juni.
    [
      LatLng(52.5126, 13.3270),
      LatLng(52.5145, 13.3500),
      LatLng(52.5163, 13.3777),
    ],
  ];

  void _startVehicles(int count) {
    _vehicleCount = count;
    // An arrow that points up, drawn at three pixels per logical pixel.
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(3);
    final arrow = Path()
      ..moveTo(11, 1)
      ..lineTo(20, 21)
      ..lineTo(11, 16)
      ..lineTo(2, 21)
      ..close();
    canvas
      ..drawPath(
        arrow,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round,
      )
      ..drawPath(arrow, Paint()..color = const Color(0xFF1565C0));
    _arrow = recorder.endRecording().toImageSync(66, 66);
    final start = DateTime.now();
    void move() {
      final t = DateTime.now().difference(start).inMilliseconds / 1000;
      setState(() => _vehicles = _vehiclesAt(t));
    }

    move();
    _vehicleTimer = Timer.periodic(const Duration(seconds: 1), (_) => move());
  }

  /// Where vehicle [i] is [t] seconds after the start.
  static LatLng _vehicleAt(int i, double t) {
    final random = math.Random(i);
    if (i.isEven) {
      // To and fro along a street, at 8 to 20 m/s.
      final street = _streets[(i ~/ 2) % _streets.length];
      final lengths = [0.0];
      for (var k = 1; k < street.length; k++) {
        lengths.add(lengths.last + street[k - 1].distanceTo(street[k]));
      }
      final total = lengths.last;
      final speed = 8 + random.nextDouble() * 12;
      var s = (random.nextDouble() * 2 * total + speed * t) % (2 * total);
      if (s > total) s = 2 * total - s;
      var k = 1;
      while (k < street.length - 1 && lengths[k] < s) {
        k++;
      }
      final a = street[k - 1], b = street[k];
      final f = ((s - lengths[k - 1]) / (lengths[k] - lengths[k - 1])).clamp(
        0.0,
        1.0,
      );
      // Beside each other, not on one line.
      final side = (random.nextDouble() - 0.5) * 0.0004;
      return LatLng(
        a.latitude + (b.latitude - a.latitude) * f + side,
        a.longitude + (b.longitude - a.longitude) * f + side,
      );
    }
    // Around a loop of 300 m to 1.5 km.
    const centers = [
      LatLng(52.5200, 13.4050),
      LatLng(52.5145, 13.3600),
      LatLng(52.5075, 13.3900),
    ];
    final center = centers[(i ~/ 2) % centers.length];
    final radius = 0.003 + random.nextDouble() * 0.011;
    final speed = (5 + random.nextDouble() * 10) / (radius * 111000);
    final angle = random.nextDouble() * 2 * math.pi + speed * t;
    return LatLng(
      center.latitude + radius * math.cos(angle),
      center.longitude + radius * 1.64 * math.sin(angle),
    );
  }

  List<MapPin> _vehiclesAt(double t) {
    final arrow = _arrow!;
    return [
      for (var i = 0; i < _vehicleCount; i++)
        () {
          final here = _vehicleAt(i, t);
          final ahead = _vehicleAt(i, t + 0.5);
          // Degrees clockwise from north, the way it drives.
          final heading =
              (math.atan2(
                        (ahead.longitude - here.longitude) *
                            math.cos(here.latitude * math.pi / 180),
                        ahead.latitude - here.latitude,
                      ) *
                      180 /
                      math.pi +
                  360) %
              360;
          return switch (i % 5) {
            // A flat arrow on the street.
            0 => MapPin(
              id: i,
              position: here,
              icon: MarkerIcon.image(arrow, size: 22),
              rotation: heading,
              flat: true,
            ),
            // Upright, turned to its heading.
            1 || 4 => MapPin(
              id: i,
              position: here,
              icon: MarkerIcon.image(arrow, size: i % 5 == 4 ? 30 : 22),
              rotation: heading,
              zIndex: i % 5 == 4 ? 2 : 1,
            ),
            // Pins in three z orders: red over orange over grey.
            2 => MapPin(
              id: i,
              position: here,
              icon: MarkerIcon.pin(
                color: const [
                  Color(0xFF9E9E9E),
                  Color(0xFFF57C00),
                  Color(0xFFD32F2F),
                ][(i ~/ 5) % 3],
                size: 30,
              ),
              zIndex: (i ~/ 5) % 3,
              label: i % 20 == 2 ? 'Bus $i' : null,
            ),
            // Half transparent.
            _ => MapPin(
              id: i,
              position: here,
              icon: const MarkerIcon.dot(color: Color(0xFF2E7D32), size: 18),
              opacity: 0.5,
            ),
          };
        }(),
    ];
  }

  /// `&badges=1`: markers whose icons are widgets of the app, rounded
  /// badges with a symbol and a number, each drawn once into a picture
  /// (`MarkerIcon.fromWidget`).
  List<MapPin> _badges = const [];
  List<MarkerIcon> _badgeIcons = const [];

  Future<void> _makeBadges() async {
    const kinds = [
      (Icons.local_cafe, Color(0xFF6D4C41)),
      (Icons.restaurant, Color(0xFFE65100)),
      (Icons.local_bar, Color(0xFF6A1B9A)),
      (Icons.bakery_dining, Color(0xFF00897B)),
    ];
    final icons = <MarkerIcon>[];
    for (var i = 0; i < 8; i++) {
      if (!mounted) break;
      final (symbol, color) = kinds[i % kinds.length];
      icons.add(
        await MarkerIcon.fromWidget(
          // Drawn outside the app's Material: this gives the number the
          // text style of the theme instead of Flutter's fallback, with its
          // yellow underline.
          Material(
            type: MaterialType.transparency,
            child: _Badge(symbol: symbol, color: color, count: 3 + i * 7),
          ),
          context: context,
          // The tip of the badge's tail on the place.
          anchor: SymbolAnchor.bottom,
        ),
      );
    }
    if (!mounted) {
      for (final icon in icons) {
        icon.dispose();
      }
      return;
    }
    final random = math.Random(3);
    setState(() {
      _badgeIcons = icons;
      _badges = [
        for (var i = 0; i < 40; i++)
          MapPin(
            position: LatLng(
              52.505 + random.nextDouble() * 0.03,
              13.36 + random.nextDouble() * 0.06,
            ),
            icon: icons[i % icons.length],
            data: 'Badge $i',
          ),
      ];
    });
  }

  LatLng _redPin = _brandenburgGate;
  MapFeatureHit? _popup;
  StreamSubscription<MapEvent>? _eventSubscription;

  /// `&padding=0,0,0,300` (left, top, right, bottom): a panel covers that
  /// part of the map, and the camera center moves to the middle of the
  /// rest.
  EdgeInsets? _padding;

  /// The traveller of the tour of `&lines=1`, where its line is trimmed.
  Widget? get _traveller => _lines && !_photorealistic
      ? MapMarker(
          position: _alongTour(_travelled),
          child: Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: const Color(0xFF00897B),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFFFFFFF), width: 2),
            ),
          ),
        )
      : null;

  Widget? get _coveredArea => switch (_padding) {
    final padding? => _CoveredArea(padding),
    null => null,
  };

  /// Place and street names on Google's 3D model (`&labels=0` for none).
  bool _labels = true;

  /// A picture lying on the map by its four corners (`&image=1`): a plan
  /// the app paints itself, turned and skewed, around the place the map
  /// starts at. Null until it is painted.
  ImageOverlayLayer? _plan;

  /// Paints the plan and lays it around [center], about 400 pixels wide at
  /// [zoom].
  Future<void> _paintPlan(LatLng center, double zoom) async {
    final bytes = await _planPicture();
    final width = 400 * WebMercator.metersPerPixel(center.latitude, zoom);
    // Turned by 15 degrees and wider at the top than at the bottom; the
    // corners in widths east and north of the center.
    const turn = 15 * math.pi / 180;
    LatLng at(double east, double north) {
      final x = (east * math.cos(turn) + north * math.sin(turn)) * width;
      final y = (north * math.cos(turn) - east * math.sin(turn)) * width;
      return LatLng(
        center.latitude + y / 111320,
        center.longitude +
            x / (111320 * math.cos(center.latitude * math.pi / 180)),
      );
    }

    if (!mounted) return;
    setState(() {
      _plan = ImageOverlayLayer(
        image: MemoryImage(bytes),
        corners: ImageCorners(
          topLeft: at(-0.55, 0.42),
          topRight: at(0.55, 0.42),
          bottomRight: at(0.40, -0.40),
          bottomLeft: at(-0.40, -0.40),
        ),
        opacity: 0.85,
        attribution: 'Plan: flutter_gpu_map example',
      );
    });
  }

  /// A floor plan on a grid, painted in code: its straight walls and grid
  /// lines show that a skewed picture keeps its lines straight on the map.
  static Future<Uint8List> _planPicture() async {
    const width = 1024, height = 768;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1024, 768),
      Paint()..color = const Color(0xFFF6F0DC),
    );
    final grid = Paint()
      ..color = const Color(0xFF9DB7D5)
      ..strokeWidth = 2;
    for (var x = 0; x <= width; x += 64) {
      canvas.drawLine(Offset(x.toDouble(), 0), Offset(x.toDouble(), 768), grid);
    }
    for (var y = 0; y <= height; y += 64) {
      canvas.drawLine(
        Offset(0, y.toDouble()),
        Offset(1024, y.toDouble()),
        grid,
      );
    }
    final wall = Paint()
      ..color = const Color(0xFF2B2B2B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 14;
    canvas
      ..drawRect(const Rect.fromLTRB(128, 128, 896, 640), wall)
      ..drawLine(const Offset(512, 128), const Offset(512, 448), wall)
      ..drawLine(const Offset(128, 448), const Offset(704, 448), wall)
      ..drawLine(const Offset(704, 448), const Offset(704, 640), wall)
      ..drawRect(
        const Rect.fromLTRB(560, 176, 848, 400),
        Paint()..color = const Color(0x55D84315),
      );
    // A border, so the edges of the picture show.
    canvas.drawRect(
      const Rect.fromLTRB(8, 8, 1016, 760),
      Paint()
        ..color = const Color(0xFFD84315)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 16,
    );
    for (final (text, at) in const [
      ('Hall', Offset(220, 260)),
      ('Archive', Offset(600, 260)),
      ('Reading room', Offset(240, 520)),
      ('Stairs', Offset(740, 520)),
    ]) {
      TextPainter(
          text: TextSpan(
            text: text,
            style: const TextStyle(
              color: Color(0xFF1F2A44),
              fontSize: 44,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )
        ..layout()
        ..paint(canvas, at);
    }
    // An arrow at the top, to see which way the picture lies.
    canvas.drawPath(
      Path()
        ..moveTo(960, 40)
        ..lineTo(990, 110)
        ..lineTo(930, 110)
        ..close(),
      Paint()..color = const Color(0xFFD84315),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  /// A style read as a whole (`&document=demo`, or the address of a style):
  /// image tiles, hillshade, circles, a heatmap, terrain and sky, all from
  /// one style document.
  MapStyleDocument? _document;

  static const _planet = VectorTileSource.tileJson(
    'https://tiles.openfreemap.org/planet',
    attribution: 'OpenFreeMap © OpenMapTiles Data from OpenStreetMap',
  );

  /// A style document that uses every kind of layer the package reads.
  static const _demoDocument = <String, Object?>{
    'version': 8,
    'name': 'Demo',
    'sources': {
      'osm': {
        'type': 'raster',
        'tiles': ['https://tile.openstreetmap.org/{z}/{x}/{y}.png'],
        'tileSize': 256,
        'maxzoom': 19,
        'attribution': '© OpenStreetMap contributors',
      },
      'heights': {
        'type': 'raster-dem',
        'tiles': [
          'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png',
        ],
        'encoding': 'terrarium',
        'maxzoom': 15,
        'attribution': 'Terrain: Mapzen, AWS Terrain Tiles',
      },
      'planet': {
        'type': 'vector',
        'url': 'https://tiles.openfreemap.org/planet',
        'attribution': 'OpenFreeMap © OpenMapTiles Data from OpenStreetMap',
      },
    },
    'terrain': {'source': 'heights', 'exaggeration': 1.2},
    'sky': {'sky-color': '#3d7fc4', 'horizon-color': '#f3e9dc'},
    'layers': [
      {'id': 'map', 'type': 'raster', 'source': 'osm'},
      {
        'id': 'relief',
        'type': 'hillshade',
        'source': 'heights',
        'paint': {'hillshade-exaggeration': 0.6},
      },
      {
        'id': 'heat',
        'type': 'heatmap',
        'source': 'planet',
        'source-layer': 'poi',
        'paint': {
          'heatmap-radius': 24,
          'heatmap-intensity': 0.25,
          'heatmap-opacity': 0.75,
        },
      },
      {
        'id': 'peaks',
        'type': 'circle',
        'source': 'planet',
        'source-layer': 'mountain_peak',
        'paint': {
          'circle-radius': 5,
          'circle-color': '#d7301f',
          'circle-stroke-width': 1.5,
          'circle-stroke-color': '#ffffff',
        },
      },
      {
        'id': 'peak-names',
        'type': 'symbol',
        'source': 'planet',
        'source-layer': 'mountain_peak',
        'layout': {
          'text-field': '{name}',
          'text-size': 12,
          'text-offset': [0, 1],
          'text-font': ['Noto Sans Bold'],
        },
        'paint': {
          'text-color': '#402010',
          'text-halo-color': '#ffffff',
          'text-halo-width': 1.5,
        },
      },
    ],
  };

  /// The font of the labels (`&font=Georgia`): a font family of the app or
  /// of the system. Null uses the font of the platform.
  String? _font;

  /// A PMTiles archive in place of the base map (`&pmtiles=demo`, or the
  /// address of an archive): its layer, made once the archive's header
  /// says what it holds.
  MapLayer? _archiveLayer;

  /// Florence from the Protomaps basemap, the sample archive of the PMTiles
  /// specification (ODbL, © OpenStreetMap contributors).
  static const _demoArchive =
      'https://pmtiles.io/protomaps(vector)ODbL_firenze.pmtiles';

  static SkySource _sunsetSky(Scene scene) => GradientSkySource(
    zenithColor: Vector3(0.04, 0.07, 0.22),
    horizonColor: Vector3(0.95, 0.42, 0.16),
    groundColor: Vector3(0.80, 0.50, 0.33),
    // Low in the southeast, where &bearing=135 looks.
    sunDirection: Vector3(0.70, 0.07, -0.70),
    sunColor: Vector3(1.6, 1.1, 0.6),
    sunSharpness: 900,
  );
  String? _cacheStatus;

  /// `&ui=0` shows the map alone, for recordings.
  bool _ui = true;

  @override
  void initState() {
    super.initState();
    // Optional start parameters. On the web they come from the URL:
    // ?demo=buildings&lat=40.7&lng=-74&zoom=15&pitch=60&bearing=20&theme=dark
    // &base=topo&trails=hiking&terrain=1&hillshade=1&contours=1
    // Elsewhere pass the same string with --dart-define=MAP_QUERY=...
    final query = {
      ...Uri.splitQueryString(const String.fromEnvironment('MAP_QUERY')),
      ...Uri.base.queryParameters,
    };
    double? number(String key) => double.tryParse(query[key] ?? '');
    _demo = Demo.values.asNameMap()[query['demo']] ?? Demo.flat;
    _base = BaseMap.values.asNameMap()[query['base']] ?? BaseMap.vector;
    _trails = TrailKind.values.asNameMap()[query['trails']];
    _dark = query['theme'] == 'dark';
    _terrain = query['terrain'] == '1';
    _hillshade = query['hillshade'] == '1';
    _contours = query['contours'] == '1';
    // &tiles=quadtree&overlay=dragon
    // &tiles=google&asset=<Cesium ion asset id>
    _tileset = Tileset.values.asNameMap()[query['tiles']] ?? Tileset.city;
    if (_googleKey.isNotEmpty && query['google'] == 'key') {
      _googleThroughIon = false;
    }
    if (_tileset == Tileset.google && !_hasGoogle) {
      _tileset = Tileset.city;
    }
    _overlay = Tileset.values.asNameMap()[query['overlay']];
    // &tileset=<address of a tileset.json>
    _tilesetUrl = query['tileset'];
    // &timeline=<addresses of tilesets of the same place, the oldest first>
    if (query['timeline'] case final addresses? when addresses.isNotEmpty) {
      _captures = [
        for (final (i, url) in addresses.split(',').indexed)
          Tiles3DLayer(
            url: url,
            onTap: _onModelTap,
            moveCameraOnLoad:
                i == 0 &&
                !(query.containsKey('lat') && query.containsKey('lng')),
          ),
      ];
    }
    if (_ionToken.isNotEmpty) _ionAsset = int.tryParse(query['asset'] ?? '');
    _replace = query['replace'] != '0';
    _cut = number('cut');
    _offline = query['offline'] == '1';
    // &flat=1 keeps the map flat when zoomed out, instead of a globe.
    _flat = query['flat'] == '1';
    // &haze=10,25: the map fades between 10 and 25 camera distances.
    final haze = (query['haze'] ?? '').split(',').map(double.tryParse).toList();
    final hazeStart = haze.length == 2 && haze[0] != null && haze[0]! > 0
        ? haze[0]!
        : MapSky.defaultHazeStart;
    final hazeEnd = haze.length == 2 && haze[1] != null && haze[1]! > hazeStart
        ? haze[1]!
        : math.max(MapSky.defaultHazeEnd, hazeStart + 1);
    _sky = switch (query['sky']) {
      '0' => null,
      'sun' => MapSky(
        sun: const MapSun(azimuth: 135, elevation: 5),
        hazeStart: hazeStart,
        hazeEnd: hazeEnd,
      ),
      'sunset' => MapSky.custom(
        _sunsetSky,
        hazeColor: const Color(0xFFE7B291),
        hazeStart: hazeStart,
        hazeEnd: hazeEnd,
      ),
      _ => MapSky(hazeStart: hazeStart, hazeEnd: hazeEnd),
    };
    _font = query['font'];
    _circles = query['circles'] == '1';
    _heat = query['heat'] == '1';
    _expressions = query['expressions'] == '1';
    _labels = query['labels'] != '0';
    _shapes = query['shapes'] == '1';
    _lines = query['lines'] == '1';
    if (_lines) {
      // Once around the tour every 20 seconds.
      _travel = createTicker(
        (elapsed) =>
            setState(() => _travelled = elapsed.inMilliseconds / 20000 % 1),
      )..start();
    }
    _indoor = query['indoor'] == '1';
    if (_indoor && _indoorKey.isEmpty) {
      _cacheStatus =
          'Indoor maps need a free key from indoorequal.com: '
          'INDOOREQUAL_API_KEY in the file of --dart-define-from-file';
    }
    _bounds = switch (query['bounds']) {
      '1' => CameraBoundsMode.view,
      'center' => CameraBoundsMode.center,
      _ => null,
    };
    final padding = (query['padding'] ?? '')
        .split(',')
        .map(double.tryParse)
        .toList();
    if (padding.length == 4 && padding.every((v) => v != null && v >= 0)) {
      _padding = EdgeInsets.fromLTRB(
        padding[0]!,
        padding[1]!,
        padding[2]!,
        padding[3]!,
      );
    }
    _flatGestures = query['gestures'] == 'flat';
    _events = query['events'] == '1';
    _hoverInfo = query['hover'] == '1';
    _featureStates = query['state'] == '1';
    if (_featureStates) _shapes = true;
    _listFeatures = query['features'] == '1';
    _drag = query['drag'] == '1';
    if (query['location'] == '1') _startWalk();
    final vehicles = int.tryParse(query['vehicles'] ?? '') ?? 0;
    if (vehicles > 0) _startVehicles(vehicles);
    if (query['badges'] == '1') {
      // With the theme and the screen of the app, once they are there.
      WidgetsBinding.instance.addPostFrameCallback((_) => _makeBadges());
    }
    _popups = query['popup'] == '1';
    _markers = _randomMarkers(
      int.tryParse(query['markers'] ?? '') ?? 0,
      draggable: _drag,
    );
    _dots = _cityDots(int.tryParse(query['dots'] ?? '') ?? 0);
    _cluster = query['cluster'] != '0';
    _ignorePlacement = query['ignore'] == '1';
    if (query['models'] == '1') {
      _models = _fleet;
      _modelCredit = 'Cesium Milk Truck: © Cesium, CC BY 4.0';
    }
    if (query['splats'] == '1') {
      _models = _statues;
      _modelCredit = 'Statue: Niantic, SPZ samples';
    }
    // &probe=1 asks, once the map has loaded, what lies under the middle of
    // the screen, as a tap there would: for trying picking without a
    // finger. &probe=x,y asks about that point of the map instead.
    if (query['probe'] case final probe?) {
      Future<void>.delayed(const Duration(seconds: 14), () {
        final size = _controller.size;
        if (!mounted || size == null) return;
        final at = probe.split(',').map(double.tryParse).toList();
        final point = at.length == 2 && at[0] != null && at[1] != null
            ? Offset(at[0]!, at[1]!)
            : size.center(Offset.zero);
        final hit = _controller.hitTest(point);
        debugPrint('Probe: $hit');
        if (hit is Tiles3DHit) _onModelTap(hit);
        if (hit is ModelHit) hit.layer.handleTap(hit, _controller);
        if (hit is MapFeatureHit) hit.layer.handleTap(hit, _controller);
      });
    }
    // What the example downloads itself waits for the cache, so that it is
    // there offline too.
    final cacheReady = _openCache(downloadView: query['download'] == '1');
    // &style=https://tiles.openfreemap.org/styles/liberty
    if (query['style'] case final url?) {
      cacheReady.then((_) => _loadStyle(url));
    }
    if (query['document'] case final url?) {
      cacheReady.then((_) => _loadDocument(url));
    }
    final start = _indoor
        ? const MapCamera(center: _hauptbahnhof, zoom: 18)
        : query['splats'] == '1'
        ? const MapCamera(
            center: LatLng(52.4751, 13.4030),
            zoom: 19.4,
            pitch: 65,
            bearing: 20,
          )
        : _models.isNotEmpty
        // Looking west over the trucks, at the Brandenburg Gate.
        ? const MapCamera(
            center: LatLng(52.51630, 13.37905),
            zoom: 18.3,
            pitch: 60,
            bearing: -70,
          )
        : _cameraFor(_demo);
    final lat = number('lat'), lng = number('lng');
    // &model=<address>,<address>: 3D models or files of Gaussian splats,
    // side by side from the place the map starts at.
    if (query['model'] case final urls?) {
      _models = [
        for (final (i, url) in urls.split(',').indexed)
          MapModel(
            source: ModelSource.url(url),
            position: LatLng(
              lat ?? start.center.latitude,
              (lng ?? start.center.longitude) + i * 0.0003,
            ),
            altitude: number('up') ?? 0,
            scale: number('scale') ?? 1,
            draggable: true,
            data: url,
          ),
      ];
      _modelCredit = null;
    }
    _placed = lat != null && lng != null;
    _ui = query['ui'] != '0';
    // &file=gpx: a small file of the app's own, read into MapData.
    if (query['file'] case final format?) {
      _openFile(format, fit: lat == null || lng == null);
    }
    exposeCamera(
      (lat, lng, zoom, pitch, bearing) => _controller.jumpTo(
        MapCamera(
          center: LatLng(lat, lng),
          zoom: zoom,
          pitch: pitch,
          bearing: bearing,
        ),
      ),
    );
    _controller = MapController(
      camera: MapCamera(
        center: lat != null && lng != null ? LatLng(lat, lng) : start.center,
        zoom: number('zoom') ?? start.zoom,
        pitch: number('pitch') ?? start.pitch,
        bearing: number('bearing') ?? start.bearing,
      ),
    );
    if (_events || _listFeatures) {
      // What the map loads: layers that are ready, views that are drawn,
      // downloads that failed (without keys).
      _eventSubscription = _controller.events.listen((event) {
        if (_events) debugPrint('Event: $event');
        if (_listFeatures && event is MapRendered) _printFeatures();
      });
    }
    // &snapshot=1: a picture of the first view that is completely drawn.
    if (query['snapshot'] == '1') {
      unawaited(() async {
        await _controller.events.firstWhere((event) => event is MapRendered);
        final image = await _controller.snapshot();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        debugPrint(
          'Snapshot: ${image.width} x ${image.height} pixels, '
          '${png?.lengthInBytes ?? 0} bytes as PNG',
        );
        image.dispose();
      }());
    }
    if (query['image'] == '1') {
      _paintPlan(_controller.camera.center, _controller.camera.zoom);
    }
    // &pmtiles=demo, or &pmtiles=https://example.com/map.pmtiles
    if (query['pmtiles'] case final url?) {
      cacheReady.then(
        (_) => _loadArchive(
          url == 'demo' ? _demoArchive : url,
          fit: lat == null || lng == null,
        ),
      );
    }
  }

  /// Shows the PMTiles archive at [url] instead of the base map: its header
  /// tells images from vector tiles, and with [fit] where to look.
  Future<void> _loadArchive(String url, {required bool fit}) async {
    final archive = PMTilesArchive.url(url);
    try {
      final reader = await PMTilesReader.open(archive, client: _cache?.client);
      final header = reader.header;
      final metadata = reader.metadata;
      await reader.close();
      final MapLayer layer = header.tileType.isImage
          ? RasterTileLayer(
              source: RasterTileSource.pmtiles(
                archive,
                // Not in the header; some archives name it in their
                // metadata.
                tileSize: int.tryParse('${metadata['tileSize']}') ?? 256,
              ),
            )
          : VectorTileLayer(
              onTap: _onFeatureTap,
              style: _archiveStyle(VectorTileSource.pmtiles(archive), metadata),
            );
      debugPrint(
        'PMTiles: ${metadata['name'] ?? url}, ${header.tileType.name}, '
        'zoom ${header.minZoom} to ${header.maxZoom}',
      );
      if (!mounted) return;
      setState(() => _archiveLayer = layer);
      if (fit) _controller.fitBounds(header.bounds);
    } on Exception catch (error) {
      debugPrint('Could not open the archive $url: $error');
    }
  }

  /// A style for a vector archive, picked by the layers its metadata lists:
  /// the ready-made ones for the OpenMapTiles and Shortbread schemas, one
  /// for the Protomaps basemap, and areas, lines and dots of every layer
  /// for anything else.
  static MapStyle _archiveStyle(
    VectorTileSource source,
    Map<String, Object?> metadata,
  ) {
    final layers = [
      for (final layer in metadata['vector_layers'] as List? ?? const [])
        if (layer case {'id': final String id}) id,
    ];
    if (layers.contains('transportation')) {
      return MapStyles.openMapTiles(source: source);
    }
    if (layers.contains('streets')) return MapStyles.shortbread(source: source);
    if (layers.contains('earth') && layers.contains('roads')) {
      return _protomapsStyle(source);
    }
    return MapStyle(
      source: source,
      name: 'archive',
      layers: [
        for (final layer in layers) ...[
          FillStyle(
            id: '$layer areas',
            sourceLayer: layer,
            filter: const Filter.geometry(GeometryType.polygon),
            color: const ZoomColor(Color(0x332B6CB0)),
          ),
          LineStyle(
            id: '$layer lines',
            sourceLayer: layer,
            filter: const Filter.geometry(GeometryType.lineString),
            color: const ZoomColor(Color(0xFF2B6CB0)),
            width: const ZoomDouble(1.5),
          ),
          CircleStyle(
            id: '$layer points',
            sourceLayer: layer,
            filter: const Filter.geometry(GeometryType.point),
            radius: const ZoomDouble(3),
            color: const ZoomColor(Color(0xFFD7301F)),
          ),
        ],
      ],
    );
  }

  /// A small style for the schema of the Protomaps basemap.
  static MapStyle _protomapsStyle(VectorTileSource source) => MapStyle(
    source: source,
    name: 'protomaps',
    background: const Color(0xFFE2DFDA),
    layers: const [
      FillStyle(
        id: 'earth',
        sourceLayer: 'earth',
        color: ZoomColor(Color(0xFFE2DFDA)),
      ),
      FillStyle(
        id: 'green',
        sourceLayer: 'landuse',
        filter: Filter.isIn('kind', [
          'park',
          'garden',
          'grass',
          'forest',
          'wood',
          'nature_reserve',
          'cemetery',
          'golf_course',
          'playground',
          'pitch',
        ]),
        color: ZoomColor(Color(0xFFCFE6C2)),
      ),
      FillStyle(
        id: 'water',
        sourceLayer: 'water',
        color: ZoomColor(Color(0xFF9FD0E3)),
      ),
      LineStyle(
        id: 'paths',
        sourceLayer: 'roads',
        filter: Filter.eq('kind', 'path'),
        minZoom: 14,
        color: ZoomColor(Color(0xFFB5ADA2)),
        width: ZoomDouble.stops([(14, 0.5), (18, 2)]),
        dash: [2, 1],
      ),
      LineStyle(
        id: 'minor roads',
        sourceLayer: 'roads',
        filter: Filter.isIn('kind', ['minor_road', 'other']),
        minZoom: 12,
        color: ZoomColor(Color(0xFFFFFFFF)),
        width: ZoomDouble.stops([(12, 0.5), (18, 10)], base: 1.6),
      ),
      LineStyle(
        id: 'major roads',
        sourceLayer: 'roads',
        filter: Filter.isIn('kind', ['medium_road', 'major_road']),
        color: ZoomColor(Color(0xFFFFF3C4)),
        width: ZoomDouble.stops([(8, 0.5), (18, 16)], base: 1.6),
      ),
      LineStyle(
        id: 'highways',
        sourceLayer: 'roads',
        filter: Filter.eq('kind', 'highway'),
        color: ZoomColor(Color(0xFFF7C873)),
        width: ZoomDouble.stops([(5, 0.5), (18, 20)], base: 1.6),
      ),
      ExtrusionStyle(
        id: 'buildings',
        sourceLayer: 'buildings',
        minZoom: 14,
        color: ZoomColor(Color(0xFFD5CFC6)),
        heightProperty: 'height',
        baseProperty: 'min_height',
      ),
      SymbolStyle(
        id: 'street names',
        sourceLayer: 'roads',
        minZoom: 14,
        textProperties: ['name'],
        placement: SymbolPlacement.line,
        size: ZoomDouble(12),
        color: ZoomColor(Color(0xFF555555)),
      ),
      SymbolStyle(
        id: 'places',
        sourceLayer: 'places',
        textProperties: ['name'],
        fontWeight: 600,
      ),
    ],
  );

  Future<void> _openCache({bool downloadView = false}) async {
    final cache = await MapCache.open(
      policy: _offline ? MapCachePolicy.cacheOnly : MapCachePolicy.cacheFirst,
      // Google's terms do not allow keeping its tiles.
      shouldCache: (uri) => uri.host != 'tile.googleapis.com',
    );
    if (!mounted) return;
    setState(() {
      _cache = cache;
      if (_offline) _cacheStatus = 'Offline: showing saved data only';
    });
    if (downloadView) {
      // Once the map knows its size.
      WidgetsBinding.instance.addPostFrameCallback((_) => _saveView());
    }
    if (_offline) {
      // Started offline: say what the cache could answer.
      Future<void>.delayed(const Duration(seconds: 10), () {
        debugPrint('Offline: ${cache.stats}');
      });
    }
  }

  void _setOffline(bool offline) {
    setState(() {
      _offline = offline;
      _cacheStatus = offline ? 'Offline: showing saved data only' : null;
    });
    _cache?.policy = offline
        ? MapCachePolicy.cacheOnly
        : MapCachePolicy.cacheFirst;
  }

  /// Saves what the map shows, and three zoom levels further in, for use
  /// without a connection.
  Future<void> _saveView() async {
    final cache = _cache;
    final bounds = _controller.visibleBounds;
    if (cache == null || bounds == null) return;
    final zoom = _controller.camera.zoom;
    final download = cache.download(
      'saved view',
      MapRegion(bounds: bounds, minZoom: zoom - 1, maxZoom: zoom + 3),
      layers: _document?.layers ?? _layers,
      terrain: _terrain && !_photorealistic ? const MapTerrain() : null,
      // 3D Tiles as fine as the deepest zoom shows them: 16 pixels of
      // error there.
      detail:
          16 *
          WebMercator.metersPerPixel(
            _controller.camera.center.latitude,
            zoom + 3,
          ),
      highDpi: MediaQuery.devicePixelRatioOf(context) >= 1.5,
    );
    download.progress.listen((progress) {
      if (mounted && progress.done % 20 == 0) {
        setState(() => _cacheStatus = 'Saving: $progress');
      }
    });
    final result = await download.done;
    debugPrint('Saved the view for offline use: $result');
    for (final error in download.errors.take(3)) {
      debugPrint('  failed: $error');
    }
    if (mounted) setState(() => _cacheStatus = 'Saved: $result');
  }

  Future<void> _clearCache() async {
    await _cache?.clear(regions: true);
    if (mounted) setState(() => _cacheStatus = 'Cache emptied');
  }

  Future<void> _loadDocument(String url) async {
    void warn(String warning) => debugPrint('style: $warning');
    try {
      final document = url == 'demo'
          ? MapStyleJson.parseDocument(_demoDocument, onWarning: warn)
          : await MapStyleJson.loadDocument(
              url,
              httpClient: _cache?.client,
              onWarning: warn,
            );
      if (mounted) setState(() => _document = document);
    } on Exception catch (error) {
      debugPrint('Could not load the style $url: $error');
    }
  }

  /// The vector map with a dot on every point of interest.
  static final _withCircles = _dotted(MapTheme.light);
  static final _withCirclesDark = _dotted(MapTheme.dark);

  static MapStyle _dotted(MapTheme theme) =>
      MapStyles.openFreeMap(theme: theme).copyWith(
        layers: [
          for (final layer in MapStyles.openFreeMap(theme: theme).layers)
            if (layer is! SymbolStyle || layer.sourceLayer != 'poi') layer,
          const CircleStyle(
            id: 'poi-dots',
            sourceLayer: 'poi',
            minZoom: 13,
            radius: ZoomDouble.stops([(13, 2.5), (17, 6)]),
            color: ZoomColor(Color(0xFFD7301F)),
            strokeWidth: ZoomDouble(1.2),
            strokeColor: ZoomColor(Color(0xFFFFFFFF)),
          ),
        ],
      );

  // The last style with computed values, and the style it was made from:
  // a layer compares styles by identity, so the same one is kept.
  MapStyle? _computedFrom, _computedStyle;

  /// [style] with values worked out from feature properties, with
  /// `&expressions=1`: buildings colored by their height, the names of
  /// major roads with their numbers ("Straße des 17. Juni (B 2)"), and
  /// names of places sized by their rank.
  MapStyle _computed(MapStyle style) {
    if (!_expressions) return style;
    if (identical(style, _computedFrom)) return _computedStyle!;
    const names = Expression.coalesce([
      Expression.get('name:latin'),
      Expression.get('name'),
    ]);
    final computed = style.copyWith(
      layers: [
        for (final layer in style.layers)
          switch (layer) {
            ExtrusionStyle() => ExtrusionStyle(
              id: layer.id,
              sourceLayer: layer.sourceLayer,
              filter: layer.filter,
              minZoom: layer.minZoom,
              maxZoom: layer.maxZoom,
              heightProperty: layer.heightProperty,
              baseProperty: layer.baseProperty,
              defaultHeight: layer.defaultHeight,
              opacity: layer.opacity,
              // Low houses pale, towers red.
              color: ZoomColor.expression(
                Expression.interpolate(
                  Expression.coalesce([
                    const Expression.get('render_height'),
                    layer.defaultHeight,
                  ]),
                  const [
                    (0, Color(0xFFF3E9D2)),
                    (15, Color(0xFFF2B36B)),
                    (40, Color(0xFFE0603A)),
                    (80, Color(0xFF9B1D20)),
                  ],
                ),
                fallback: const Color(0xFFD9D0C9),
              ),
            ),
            SymbolStyle(id: 'road-label-major') => SymbolStyle(
              id: layer.id,
              sourceLayer: layer.sourceLayer,
              filter: layer.filter,
              minZoom: layer.minZoom,
              placement: layer.placement,
              size: layer.size,
              color: layer.color,
              haloColor: layer.haloColor,
              fontFamily: layer.fontFamily,
              // The name, and the road's number where it has one.
              text: Expression.cases([
                (
                  const Expression.has('ref'),
                  Expression.concat([
                    names,
                    ' (',
                    const Expression.get('ref'),
                    ')',
                  ]),
                ),
              ], names),
            ),
            SymbolStyle(id: 'poi') => SymbolStyle(
              id: layer.id,
              sourceLayer: layer.sourceLayer,
              filter: layer.filter,
              minZoom: layer.minZoom,
              textProperties: layer.textProperties,
              color: layer.color,
              haloColor: layer.haloColor,
              fontFamily: layer.fontFamily,
              sortProperty: layer.sortProperty,
              maxWidthEms: layer.maxWidthEms,
              // Rank 1 is the most important place: the largest name.
              size: ZoomDouble.expression(
                Expression.interpolate(const Expression.get('rank'), const [
                  (1, 15),
                  (20, 9),
                ]),
                fallback: 11,
              ),
              fontWeight: 600,
            ),
            _ => layer,
          },
      ],
    );
    _computedFrom = style;
    return _computedStyle = computed;
  }

  Future<void> _loadStyle(String url) async {
    try {
      final style = await MapStyleJson.load(
        url,
        httpClient: _cache?.client,
        // With a font, every font of the style is drawn in it.
        fonts: switch (_font) {
          final font? => {
            for (final family in const [
              'Noto Sans',
              'Open Sans',
              'Roboto',
              'Arial Unicode MS',
            ])
              family: font,
          },
          null => null,
        },
        onWarning: (warning) => debugPrint('style: $warning'),
      );
      if (mounted) setState(() => _jsonStyle = style);
    } on Exception catch (error) {
      debugPrint('Could not load the style $url: $error');
    }
  }

  @override
  void dispose() {
    _walk?.cancel();
    _vehicleTimer?.cancel();
    _arrow?.dispose();
    for (final icon in _badgeIcons) {
      icon.dispose();
    }
    _eventSubscription?.cancel();
    _travel?.dispose();
    _controller.dispose();
    _floors.dispose();
    super.dispose();
  }

  MapCamera _cameraFor(Demo demo) => switch (demo) {
    Demo.flat => const MapCamera(center: _brandenburgGate, zoom: 14.5),
    Demo.buildings => const MapCamera(
      center: _brandenburgGate,
      zoom: 15.8,
      pitch: 58,
      bearing: -20,
    ),
    Demo.tiles3d => _tileset.camera,
  };

  /// Whether [place] is where the chosen sample tileset stands.
  bool _atSamples(LatLng place) {
    final center = _tileset.camera.center;
    return (place.latitude - center.latitude).abs() < 0.03 &&
        (place.longitude - center.longitude).abs() < 0.03;
  }

  /// Switches between the kinds of map without leaving the place: the
  /// camera keeps looking at the same point, and only tilts as far as the
  /// new kind needs to be seen.
  void _show(Demo demo) {
    final camera = _controller.camera;
    setState(() {
      _demo = demo;
      // Google's model is everywhere, so it is what shows this place in
      // 3D; the samples stand in one spot only.
      if (demo == Demo.tiles3d && _hasGoogle && !_atSamples(camera.center)) {
        _tileset = Tileset.google;
      }
    });
    switch (demo) {
      case Demo.flat:
        _controller.animateTo(pitch: 0);
      case Demo.buildings:
        if (camera.pitch < 30) _controller.animateTo(pitch: 55);
      case Demo.tiles3d:
        if (_tileset != Tileset.google && !_atSamples(camera.center)) {
          // Without Google's tiles there is nothing here in 3D: over to
          // the samples.
          _goToSamples();
        } else if (camera.pitch < 30) {
          _controller.animateTo(pitch: 55);
        }
    }
  }

  void _goToSamples() {
    final camera = _cameraFor(Demo.tiles3d);
    _controller.flyTo(
      center: camera.center,
      zoom: camera.zoom,
      pitch: camera.pitch,
      bearing: camera.bearing,
    );
  }

  /// Shows another tileset in the 3D mode; the samples are flown to.
  void _pickTileset(Tileset tileset) {
    setState(() => _tileset = tileset);
    if (tileset != Tileset.google && !_atSamples(_controller.camera.center)) {
      _goToSamples();
    }
  }

  /// A tap on something of the vector map or of the app's own data: says
  /// what it is.
  void _onFeatureTap(MapFeatureHit hit) {
    debugPrint('Hit: $hit');
    setState(() {
      _cacheStatus = _describe(hit);
      if (_popups) _popup = hit;
    });
  }

  /// The mouse over a place (`&state=1`): the place is drawn lit up.
  void _onPlaceHover(MapFeatureHit? hit) {
    final id = hit?.stateId;
    if (id == _hoveredPlace) return;
    final layer = hit?.layer ?? _placesLayer;
    if (layer == null) return;
    _placesLayer = layer;
    if (_hoveredPlace case final old?) {
      _controller.setFeatureState(layer, old, {'hover': null});
    }
    _hoveredPlace = id;
    if (id != null) _controller.setFeatureState(layer, id, {'hover': true});
  }

  /// A tap on a place (`&state=1`) marks it, or takes the mark away.
  void _onPlaceTap(MapFeatureHit hit) {
    _onFeatureTap(hit);
    final id = hit.stateId;
    if (id == null) return;
    final selected = _controller.featureState(hit.layer, id)['selected'];
    _controller.setFeatureState(hit.layer, id, {
      'selected': selected == true ? null : true,
    });
  }

  /// The mouse over something of the vector map (`&hover=1`).
  void _onFeatureHover(MapFeatureHit? hit) {
    final what = hit == null ? '' : 'Over: ${_describe(hit)}';
    if (what != _cacheStatus) setState(() => _cacheStatus = what);
  }

  /// What a feature of the map or of the app's own data is, in a line.
  String _describe(MapFeatureHit hit) {
    final layer = hit.layer;
    return switch (layer) {
      PolylineLayer() =>
        'Line ${layer.polylines.indexOf(layer.polylineOf(hit)!)}',
      PolygonLayer() => 'Area ${layer.polygons.indexOf(layer.polygonOf(hit)!)}',
      _ when hit.isCluster => 'Cluster of ${hit.pointCount}',
      _ =>
        '${hit.styleLayer.id}'
            '${hit.properties['name'] == null ? '' : ' · ${hit.properties['name']}'}'
            '${hit.properties['class'] == null ? '' : ' · ${hit.properties['class']}'}',
    };
  }

  /// Prints how many features of each style layer are drawn in view
  /// (`&features=1`).
  void _printFeatures() {
    final counts = <String, int>{};
    for (final hit in _controller.renderedFeatures()) {
      final name = hit is MapFeatureHit ? hit.styleLayer.id : '${hit.layer}';
      counts[name] = (counts[name] ?? 0) + 1;
    }
    final total = counts.values.fold(0, (a, b) => a + b);
    final top =
        (counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
            .take(8)
            .map((e) => '${e.key} ${e.value}')
            .join(', ');
    debugPrint('Features: $total in view; $top');
  }

  /// A tap on a cluster of markers: says how many places it holds and
  /// what their seats add up to, then zooms in as the layer does without
  /// this callback.
  void _onClusterTap(MapFeatureHit cluster) {
    debugPrint('Cluster: $cluster');
    final seats = cluster.properties['seats'];
    final most = cluster.properties['most'];
    setState(() {
      _cacheStatus =
          '${cluster.pointCount} places'
          '${seats == null ? '' : ' · $seats seats, up to $most in one'}';
    });
    final layer = cluster.layer;
    final id = cluster.clusterId;
    if (layer is MarkerLayer && id != null) {
      _controller.animateTo(
        center: cluster.position,
        zoom: layer.data.clusterExpansionZoom(id),
      );
    }
  }

  /// A tap on a model: says where it was hit and what the model knows
  /// about the feature there.
  void _onModelTap(Tiles3DHit hit) {
    debugPrint('Hit: $hit');
    final properties = hit.properties.entries
        .take(6)
        .map((e) => '${e.key}: ${e.value}')
        .join(', ');
    setState(() {
      _cacheStatus =
          '${hit.position.latitude.toStringAsFixed(5)}, '
          '${hit.position.longitude.toStringAsFixed(5)} at '
          '${hit.altitude.toStringAsFixed(1)} m'
          '${hit.featureId == null ? '' : ' · feature ${hit.featureId}'}'
          '${properties.isEmpty ? '' : ' · $properties'}';
    });
  }

  Tiles3DLayer _tilesLayer(Tileset tileset) => switch (tileset) {
    // Google's model has no features to tell apart.
    Tileset.google when _googleThroughIon => Tiles3DLayer.ion(
      assetId: 2275207,
      accessToken: _ionToken,
      isGround: true,
      maxLoadedTiles: 400,
      onTap: _onModelTap,
      features: false,
    ),
    Tileset.google => Tiles3DLayer.google(
      apiKey: _googleKey,
      onTap: _onModelTap,
      features: false,
    ),
    _ => Tiles3DLayer(
      url: tileset.url,
      onTap: _onModelTap,
      replaceBelow: _replace,
      // The samples without a place on the globe are unit cubes: made
      // 60 m wide and put beside the tower.
      origin: tileset.local ? const LatLng(40.0420, -75.6131) : null,
      scale: tileset.local ? 60 : 1,
      heightOffset: tileset.heightOffset,
    ),
  };

  /// Whether the map is Google's model of the Earth, which needs no other
  /// ground under it.
  bool get _photorealistic =>
      _demo == Demo.tiles3d && _tileset == Tileset.google;

  /// Whether the map shows the floors of buildings.
  bool get _showsIndoor => _indoor && _indoorKey.isNotEmpty && !_photorealistic;

  /// [style] as the map under the floors of buildings: without its points
  /// of interest, which the indoor layer names on their own level.
  MapStyle _underIndoor(MapStyle style) {
    if (!_showsIndoor) return style;
    // The same object for the same style: layers compare styles by
    // identity.
    return _withoutPlaces[style] ??= style.copyWith(
      layers: [
        for (final layer in style.layers)
          if (layer.sourceLayer != 'poi') layer,
      ],
    );
  }

  static final _withoutPlaces = Expando<MapStyle>('without places');

  /// Asks for a Cesium ion asset and puts it on the map.
  Future<void> _pickIonAsset() async {
    final text = TextEditingController(text: '${_ionAsset ?? ''}');
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cesium ion asset'),
        content: TextField(
          controller: text,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Asset id',
            helperText: 'Empty to take the asset off the map',
          ),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, text.text),
            child: const Text('Show'),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _ionAsset = int.tryParse(picked.trim());
      _flyToAsset = _ionAsset != null;
    });
  }

  bool _flyToAsset = false;

  /// A circle on the ground, [radius] meters around [center].
  static List<LatLng> _circle(LatLng center, double radius) {
    final north = radius / 111320;
    final east = north / math.cos(center.latitude * math.pi / 180);
    return [
      for (var a = 0.0; a < 2 * math.pi - 0.01; a += math.pi / 24)
        LatLng(
          center.latitude + north * math.sin(a),
          center.longitude + east * math.cos(a),
        ),
    ];
  }

  void _onAssetLoaded(Tileset3DInfo info) {
    debugPrint('Asset: ${info.center}, ${info.height} m, ${info.radius} m');
    if (_cut case final radius? when radius > 0 && _cutOutline == null) {
      setState(() => _cutOutline = _circle(info.center, radius));
    }
    if (!_flyToAsset) return;
    _flyToAsset = false;
    _controller.flyTo(
      center: info.center,
      zoom: info.zoomToFit(600),
      pitch: 55,
    );
  }

  /// What the map draws, bottom layer first.
  List<MapLayer> get _layers => [
    if (_photorealistic)
      ...[]
    else if (_archiveLayer case final archive?)
      archive
    else if (_base.source case final source?) ...[
      RasterTileLayer(source: source),
      if (_demo != Demo.flat) VectorTileLayer(style: _buildingsOnly),
    ] else
      VectorTileLayer(
        onTap: _onFeatureTap,
        onHover: _hoverInfo ? _onFeatureHover : null,
        style: _underIndoor(
          _jsonStyle ??
              (_circles ? (_dark ? _withCirclesDark : _withCircles) : null) ??
              _computed(
                _base == BaseMap.cyclingVector
                    ? MapStyles.cycling(
                        buildings3d: _demo != Demo.flat && !_showsIndoor,
                        fontFamily: _font,
                      )
                    : MapStyles.openFreeMap(
                        theme: _dark ? MapTheme.dark : MapTheme.light,
                        // The floors of a building lie on the ground: no 3D
                        // building may stand over them.
                        buildings3d: _demo != Demo.flat && !_showsIndoor,
                        fontFamily: _font,
                      ),
              ),
        ),
      ),
    if (_showsIndoor)
      IndoorLayer(
        apiKey: _indoorKey,
        floors: _floors,
        fontFamily: _font,
        onTap: _onFeatureTap,
      ),
    if (_plan case final plan? when !_photorealistic) plan,
    if (_heat && !_photorealistic)
      const HeatmapLayer(
        source: _planet,
        sourceLayer: 'poi',
        radius: ZoomDouble(26),
        intensity: ZoomDouble.stops([(12, 0.12), (15, 0.05)]),
        heatOpacity: ZoomDouble(0.8),
      ),
    if (_shapes && !_photorealistic) ...[
      PolygonLayer(
        onTap: _onFeatureTap,
        polygons: const [
          MapPolygon(
            points: [
              LatLng(52.5146, 13.3560),
              LatLng(52.5146, 13.3640),
              LatLng(52.5112, 13.3640),
              LatLng(52.5112, 13.3560),
            ],
            holes: [
              [
                LatLng(52.5136, 13.3585),
                LatLng(52.5136, 13.3615),
                LatLng(52.5122, 13.3615),
                LatLng(52.5122, 13.3585),
              ],
            ],
            color: Color(0x5543A047),
            borderColor: Color(0xFF2E7D32),
          ),
        ],
      ),
      PolylineLayer(
        onTap: _onFeatureTap,
        polylines: const [
          MapPolyline(
            points: _route,
            color: Color(0xFF1565C0),
            width: 5,
            borderWidth: 1.5,
          ),
          MapPolyline(
            points: [LatLng(52.51628, 13.37771), LatLng(52.5208, 13.4094)],
            color: Color(0xFFD81B60),
            width: 3,
            dash: [2, 1.5],
            cap: LineCap.butt,
          ),
        ],
      ),
      DataLayer(
        data: _places,
        onTap: _featureStates ? _onPlaceTap : _onFeatureTap,
        onHover: _featureStates
            ? _onPlaceHover
            : (_hoverInfo ? _onFeatureHover : null),
        styles: [
          const CircleStyle(
            id: 'places',
            radius: ZoomDouble(6),
            color: ZoomColor(Color(0xFFFFFFFF)),
            strokeWidth: ZoomDouble(3),
            strokeColor: ZoomColor(Color(0xFF1565C0)),
          ),
          if (_featureStates) ...const [
            CircleStyle(
              id: 'places-selected',
              filter: Filter.state('selected'),
              radius: ZoomDouble(8),
              color: ZoomColor(Color(0xFFD81B60)),
              strokeWidth: ZoomDouble(3),
              strokeColor: ZoomColor(Color(0xFFFFFFFF)),
            ),
            CircleStyle(
              id: 'places-hover',
              filter: Filter.state('hover'),
              radius: ZoomDouble(10),
              color: ZoomColor(Color(0x00000000)),
              strokeWidth: ZoomDouble(3),
              strokeColor: ZoomColor(Color(0xFFFFB300)),
            ),
          ],
          SymbolStyle(
            id: 'place-names',
            textProperties: const ['name'],
            size: const ZoomDouble(13),
            fontWeight: 700,
            color: const ZoomColor(Color(0xFF0D47A1)),
            haloWidth: const ZoomDouble(2),
            fontFamily: _font,
            ignorePlacement: _ignorePlacement,
          ),
        ],
      ),
    ],
    if (_lines && !_photorealistic) ...[
      DataLayer(
        data: _oneWay,
        images: _arrows,
        onTap: _onFeatureTap,
        styles: const [
          LineStyle(
            id: 'one-way',
            color: ZoomColor(Color(0xFF6A1B9A)),
            width: ZoomDouble(9),
            cap: LineCap.round,
          ),
          LineStyle(
            id: 'one-way-arrows',
            color: ZoomColor(Color(0xFFFFFFFF)),
            width: ZoomDouble(9),
            pattern: 'arrow',
          ),
        ],
      ),
      PolylineLayer(
        onTap: _onFeatureTap,
        polylines: [
          // Green at the start, red at the end.
          const MapPolyline(
            points: _boulevard,
            width: 7,
            borderWidth: 1.5,
            gradient: [
              (0, Color(0xFF2E7D32)),
              (0.5, Color(0xFFFDD835)),
              (1, Color(0xFFC62828)),
            ],
          ),
          // The speed at every point.
          MapPolyline(
            points: _ride,
            width: 6,
            borderWidth: 1,
            pointColors: _rideSpeeds,
          ),
          // Two routes on one street, each on its side.
          const MapPolyline(
            points: _sharedStreet,
            color: Color(0xFF1E88E5),
            width: 4,
            offset: -3,
          ),
          const MapPolyline(
            points: _sharedStreet,
            color: Color(0xFFFB8C00),
            width: 4,
            offset: 3,
          ),
          // Flights the shortest way; the second crosses the antimeridian.
          const MapPolyline(
            points: [LatLng(52.3667, 13.5033), LatLng(40.6413, -73.7781)],
            geodesic: true,
            color: Color(0xFF6A1B9A),
            width: 2.5,
            dash: [2, 1.5],
          ),
          const MapPolyline(
            points: [LatLng(35.5494, 139.7798), LatLng(37.6213, -122.3790)],
            geodesic: true,
            color: Color(0xFF6A1B9A),
            width: 2.5,
            dash: [2, 1.5],
          ),
          // What is travelled disappears.
          MapPolyline(
            points: _tour,
            color: const Color(0xFF00897B),
            width: 6,
            borderWidth: 1.5,
            trim: (0, _travelled),
          ),
        ],
      ),
    ],
    if (_file case final data? when !_photorealistic)
      DataLayer(data: data, styles: _fileStyles, onTap: _onFeatureTap),
    if (_markers.isNotEmpty && !_photorealistic)
      MarkerLayer(
        markers: _markers,
        cluster: _cluster ? _clustering : null,
        fontFamily: _font,
        ignorePlacement: _ignorePlacement,
        onMarkerTap: (marker) {
          debugPrint('Marker: ${marker.data}');
          final seats = marker.properties['seats'];
          setState(
            () => _cacheStatus =
                'Marker ${marker.data}'
                '${seats == null ? '' : ' · $seats seats'}',
          );
        },
        onMarkerDragEnd: (marker, position) {
          debugPrint('Dropped: ${marker.data} at $position');
          setState(() {
            _markers = [
              for (final m in _markers)
                identical(m, marker)
                    ? MapPin(
                        position: position,
                        icon: m.icon,
                        label: m.label,
                        data: m.data,
                        properties: m.properties,
                        draggable: true,
                      )
                    : m,
            ];
          });
        },
        onClusterTap: _onClusterTap,
      ),
    if (_dots.isNotEmpty && !_photorealistic)
      MarkerLayer(
        markers: _dots,
        onMarkerTap: (dot) =>
            setState(() => _cacheStatus = 'Marker ${dot.data}'),
      ),
    if (_badges.isNotEmpty && !_photorealistic)
      MarkerLayer(
        markers: _badges,
        onMarkerTap: (badge) => setState(() => _cacheStatus = '${badge.data}'),
      ),
    if (_vehicles.isNotEmpty && !_photorealistic)
      MarkerLayer(
        markers: _vehicles,
        fontFamily: _font,
        onMarkerTap: (vehicle) =>
            setState(() => _cacheStatus = 'Vehicle ${vehicle.id}'),
      ),
    if (_models.isNotEmpty)
      ModelLayer(
        models: _models,
        attribution: _modelCredit,
        onTap: (hit) {
          debugPrint('Model: $hit');
          setState(
            () => _cacheStatus =
                'Model: ${hit.model.data}, hit '
                '${hit.altitude.toStringAsFixed(1)} m high, '
                '${hit.distance.round()} m away',
          );
        },
        onModelDragEnd: (model, position) {
          debugPrint('Dropped: ${model.data} at $position');
          setState(() {
            _models = [
              for (final m in _models)
                m == model ? m.copyWith(position: position) : m,
            ];
          });
        },
      ),
    if (_hillshade && !_photorealistic) const HillshadeLayer(),
    if (_here case final here?) UserLocationLayer(location: here),
    if (_contours && !_photorealistic) ContourLayer(labelFontFamily: _font),
    if (_trails case final kind? when !_photorealistic)
      RasterTileLayer(source: RasterSources.waymarkedTrails(kind)),
    if (_demo == Demo.tiles3d) ...[
      if (_tilesetUrl case final url?)
        Tiles3DLayer(
          url: url,
          onTap: _onModelTap,
          replaceBelow: _replace,
          moveCameraOnLoad: !_placed,
        )
      else
        _tilesLayer(_tileset),
      // A later layer replaces the earlier ones where it stands.
      if (_overlay case final overlay?) _tilesLayer(overlay),
      if (_ionAsset case final asset?)
        Tiles3DLayer.ion(
          assetId: asset,
          accessToken: _ionToken,
          replaceBelow: _replace,
          footprint: _cutOutline,
          cutBelow: _cut != null,
          onLoaded: _onAssetLoaded,
          onTap: _onModelTap,
        ),
      if (_captures.isNotEmpty)
        Tiles3DTimelineLayer(captures: _captures, index: _capture),
      // The names of the vector map, standing on the model.
      if (_photorealistic && _labels)
        VectorTileLayer(
          labelsOnly: true,
          style: MapStyles.openFreeMap(fontFamily: _font),
        ),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: GpuMap(
        controller: _controller,
        cache: _cache,
        projection: _flat ? MapProjection.mercator : MapProjection.globe,
        terrain:
            _document?.terrain ??
            (_terrain && !_photorealistic ? const MapTerrain() : null),
        sky: _document?.sky ?? _sky,
        backgroundColor: _document?.background,
        maxZoom: 24,
        interactions: _flatGestures
            ? const MapInteractions(rotate: false, tilt: false)
            : MapInteractions.all,
        padding: _padding,
        cameraBounds: _bounds == null
            ? null
            : const LatLngBounds(
                southwest: LatLng(52.34, 13.09),
                northeast: LatLng(52.68, 13.76),
              ),
        cameraBoundsMode: _bounds ?? CameraBoundsMode.view,
        // The whole view in the area needs no lowest zoom: the area keeps
        // the camera from zooming out of it.
        minZoom: _bounds == CameraBoundsMode.center ? 9 : 0,
        onCameraIdle: _events
            ? (camera) => debugPrint(
                'Idle: ${camera.center.latitude.toStringAsFixed(6)}, '
                '${camera.center.longitude.toStringAsFixed(6)} '
                'zoom ${camera.zoom.toStringAsFixed(2)} '
                'pitch ${camera.pitch.toStringAsFixed(1)} '
                'bearing ${camera.bearing.toStringAsFixed(1)}',
              )
            : null,
        layers: _document?.layers ?? _layers,
        children: !_ui
            ? [?_coveredArea, ?_traveller]
            : [
                ?_coveredArea,
                ?_traveller,
                const _ScaleBar(),
                MapMarker(
                  position: _redPin,
                  alignment: Alignment.bottomCenter,
                  draggable: _drag,
                  onDragEnd: (position) {
                    debugPrint('Dropped the red marker at $position');
                    setState(() => _redPin = position);
                  },
                  child: const Icon(
                    Icons.location_on,
                    color: Color(0xFFD32F2F),
                    size: 40,
                  ),
                ),
                if (_captures.length > 1)
                  _TimeSlider(
                    count: _captures.length,
                    index: _capture,
                    onChanged: (index) => setState(() => _capture = index),
                  ),
                if (_popup case final hit?)
                  MapPopup(
                    position: hit.position,
                    child: _PopupCard(
                      text: _describe(hit),
                      onClose: () => setState(() => _popup = null),
                    ),
                  ),
                SafeArea(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Material(
                        elevation: 2,
                        borderRadius: BorderRadius.circular(24),
                        child: SegmentedButton<Demo>(
                          showSelectedIcon: false,
                          segments: [
                            for (final demo in Demo.values)
                              ButtonSegment(
                                value: demo,
                                icon: Icon(demo.icon),
                                label: Text(demo.label),
                              ),
                          ],
                          selected: {_demo},
                          onSelectionChanged: (selection) =>
                              _show(selection.first),
                        ),
                      ),
                    ),
                  ),
                ),
                if (_showsIndoor)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: MapFloorSwitcher(
                          controller: _floors,
                          builder: (context, levels, level, select) =>
                              levels.isEmpty
                              ? const SizedBox.shrink()
                              : _FloorButtons(
                                  levels: levels,
                                  level: level,
                                  onSelected: select,
                                ),
                        ),
                      ),
                    ),
                  ),
                if (_cacheStatus case final status?)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 28),
                        child: Material(
                          elevation: 2,
                          borderRadius: BorderRadius.circular(16),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 320),
                              child: Text(
                                status,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                SafeArea(
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          _LayersButton(
                            base: _base,
                            trails: _trails,
                            onBase: (base) => setState(() => _base = base),
                            onTrails: (kind) => setState(() => _trails = kind),
                            offline: _offline,
                            onOffline: _cache == null ? null : _setOffline,
                            onSave: _cache == null ? null : _saveView,
                            onClear: _cache == null ? null : _clearCache,
                          ),
                          if (_demo == Demo.tiles3d)
                            _TilesetButton(
                              tileset: _tileset,
                              overlay: _overlay,
                              onTileset: _pickTileset,
                              onOverlay: (value) =>
                                  setState(() => _overlay = value),
                              hasGoogle: _hasGoogle,
                              onIonAsset: _ionToken.isEmpty
                                  ? null
                                  : _pickIonAsset,
                            ),
                          _MapButton(
                            icon: _terrain
                                ? Icons.terrain
                                : Icons.landscape_outlined,
                            tooltip: 'Terrain',
                            onPressed: () =>
                                setState(() => _terrain = !_terrain),
                          ),
                          _MapButton(
                            icon: _hillshade
                                ? Icons.wb_sunny
                                : Icons.wb_sunny_outlined,
                            tooltip: 'Hillshade',
                            onPressed: () =>
                                setState(() => _hillshade = !_hillshade),
                          ),
                          _MapButton(
                            icon: _contours
                                ? Icons.waves
                                : Icons.waves_outlined,
                            tooltip: 'Contour lines',
                            onPressed: () =>
                                setState(() => _contours = !_contours),
                          ),
                          _MapButton(
                            icon: _dark ? Icons.light_mode : Icons.dark_mode,
                            tooltip: 'Light or dark map',
                            onPressed: () => setState(() => _dark = !_dark),
                          ),
                          // The package's controls give the logic; the
                          // example draws them in its own buttons.
                          MapCompass(
                            builder: (context, bearing, resetNorth) =>
                                _MapButton(
                                  icon: Icons.navigation,
                                  tooltip: 'North up',
                                  turns: -bearing / 360,
                                  onPressed: resetNorth,
                                ),
                          ),
                          if (_here != null)
                            MapLocateButton(
                              builder: (context, mode, onPressed) => _MapButton(
                                icon: switch (mode) {
                                  MapFollowMode.none =>
                                    Icons.location_searching,
                                  MapFollowMode.position => Icons.my_location,
                                  MapFollowMode.heading =>
                                    Icons.assistant_navigation,
                                },
                                tooltip: 'Follow my location',
                                onPressed: onPressed,
                              ),
                            ),
                          MapZoomButtons(
                            builder: (context, zoom) => Column(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _MapButton(
                                  icon: Icons.add,
                                  tooltip: 'Zoom in',
                                  onPressed: zoom.canZoomIn
                                      ? zoom.zoomIn
                                      : null,
                                ),
                                _MapButton(
                                  icon: Icons.remove,
                                  tooltip: 'Zoom out',
                                  onPressed: zoom.canZoomOut
                                      ? zoom.zoomOut
                                      : null,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
      ),
    );
  }
}

/// The icon of a marker of `&badges=1`: a rounded badge with a symbol and
/// a number, on a short tail.
class _Badge extends StatelessWidget {
  const _Badge({
    required this.symbol,
    required this.color,
    required this.count,
  });

  final IconData symbol;
  final Color color;
  final int count;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        padding: const EdgeInsets.fromLTRB(6, 3, 8, 3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(symbol, size: 16, color: Colors.white),
            const SizedBox(width: 4),
            Text(
              '$count',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
      CustomPaint(size: const Size(12, 7), painter: _BadgeTail(color)),
    ],
  );
}

class _BadgeTail extends CustomPainter {
  _BadgeTail(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close(),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_BadgeTail oldDelegate) => oldDelegate.color != color;
}

/// The look of a popup of the example (`&popup=1`): a card with a pointer
/// at its lower edge.
class _PopupCard extends StatelessWidget {
  const _PopupCard({required this.text, required this.onClose});

  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          constraints: const BoxConstraints(maxWidth: 260),
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [
              BoxShadow(color: Color(0x33000000), blurRadius: 8),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(text)),
              IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: onClose,
              ),
            ],
          ),
        ),
        CustomPaint(size: const Size(16, 8), painter: _PointerPainter()),
      ],
    );
  }
}

class _PointerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width / 2, size.height)
        ..close(),
      Paint()..color = const Color(0xFFFFFFFF),
    );
  }

  @override
  bool shouldRepaint(_PointerPainter oldDelegate) => false;
}

/// The part of the map that `&padding=` covers, shown as a panel.
class _CoveredArea extends StatelessWidget {
  const _CoveredArea(this.padding);

  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    const panel = ColoredBox(color: Color(0x99FFFFFF));
    return Stack(
      children: [
        if (padding.left > 0)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: padding.left,
            child: panel,
          ),
        if (padding.right > 0)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: padding.right,
            child: panel,
          ),
        if (padding.top > 0)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: padding.top,
            child: panel,
          ),
        if (padding.bottom > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: padding.bottom,
            child: panel,
          ),
      ],
    );
  }
}

/// The look of the floor switcher: one button per level, the top floor
/// first, the level shown filled in.
class _FloorButtons extends StatelessWidget {
  const _FloorButtons({
    required this.levels,
    required this.level,
    required this.onSelected,
  });

  final List<String> levels;
  final String level;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      elevation: 2,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        // Tall buildings scroll.
        constraints: const BoxConstraints(maxHeight: 360),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final each in levels)
                SizedBox(
                  width: 44,
                  height: 40,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      shape: const RoundedRectangleBorder(),
                      backgroundColor: each == level ? colors.primary : null,
                      foregroundColor: each == level
                          ? colors.onPrimary
                          : colors.onSurface,
                    ),
                    onPressed: () => onSelected(each),
                    child: Text(each),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.turns = 0,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// How far the icon is turned, in whole turns clockwise.
  final double turns;

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton.small(
      heroTag: tooltip,
      tooltip: tooltip,
      onPressed: onPressed,
      child: Transform.rotate(
        angle: turns * 2 * math.pi,
        child: Opacity(opacity: onPressed == null ? 0.4 : 1, child: Icon(icon)),
      ),
    );
  }
}

/// The scale of the map in the bottom left corner, drawn from the
/// package's [MapScaleBar].
class _ScaleBar extends StatelessWidget {
  const _ScaleBar();

  @override
  Widget build(BuildContext context) {
    const line = BorderSide(color: Color(0xCC000000), width: 1.5);
    return MapScaleBar(
      units: MapScaleUnits.both,
      builder: (context, scales) => Positioned(
        left: 12,
        bottom: 12,
        child: IgnorePointer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              for (final scale in scales)
                Container(
                  width: scale.width,
                  padding: const EdgeInsets.only(left: 3),
                  decoration: const BoxDecoration(
                    color: Color(0x99FFFFFF),
                    border: Border(left: line, right: line, bottom: line),
                  ),
                  child: Text(
                    scale.label,
                    style: const TextStyle(fontSize: 10, color: Colors.black),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Picks one of several captures of a place.
class _TimeSlider extends StatelessWidget {
  const _TimeSlider({
    required this.count,
    required this.index,
    required this.onChanged,
  });

  final int count, index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 56),
        child: Material(
          elevation: 2,
          borderRadius: BorderRadius.circular(24),
          child: SizedBox(
            width: 420,
            height: 48,
            child: Slider(
              max: count - 1,
              divisions: count - 1,
              value: index.toDouble(),
              label: '${index + 1} of $count',
              onChanged: (value) => onChanged(value.round()),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Opens a menu to pick the base map and a trail overlay.
class _LayersButton extends StatelessWidget {
  const _LayersButton({
    required this.base,
    required this.trails,
    required this.onBase,
    required this.onTrails,
    required this.offline,
    required this.onOffline,
    required this.onSave,
    required this.onClear,
  });

  final BaseMap base;
  final TrailKind? trails;
  final ValueChanged<BaseMap> onBase;
  final ValueChanged<TrailKind?> onTrails;

  /// Whether the map uses saved data only; the actions are null until the
  /// cache is open.
  final bool offline;
  final ValueChanged<bool>? onOffline;
  final VoidCallback? onSave;
  final VoidCallback? onClear;

  static const _overlays = [null, TrailKind.hiking, TrailKind.cycling];

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        for (final map in BaseMap.values)
          RadioMenuButton<BaseMap>(
            value: map,
            groupValue: base,
            onChanged: (value) => onBase(value!),
            child: Text(map.label),
          ),
        const Divider(height: 8),
        for (final kind in _overlays)
          RadioMenuButton<TrailKind?>(
            value: kind,
            groupValue: trails,
            onChanged: onTrails,
            child: Text(
              kind == null ? 'No trail overlay' : '${kind.name} routes',
            ),
          ),
        const Divider(height: 8),
        MenuItemButton(
          onPressed: onSave,
          child: const Text('Save this view for offline use'),
        ),
        CheckboxMenuButton(
          value: offline,
          onChanged: onOffline == null ? null : (on) => onOffline!(on!),
          child: const Text('Offline: saved data only'),
        ),
        MenuItemButton(
          onPressed: onClear,
          child: const Text('Empty the cache'),
        ),
      ],
      builder: (context, controller, _) => _MapButton(
        icon: Icons.layers_outlined,
        tooltip: 'Map layers',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

/// Opens a menu to pick the sample tileset and one to put on top of it.
class _TilesetButton extends StatelessWidget {
  const _TilesetButton({
    required this.tileset,
    required this.overlay,
    required this.onTileset,
    required this.onOverlay,
    required this.onIonAsset,
    required this.hasGoogle,
  });

  final Tileset tileset;
  final Tileset? overlay;
  final ValueChanged<Tileset> onTileset;
  final ValueChanged<Tileset?> onOverlay;

  /// Whether there is a key for Google's model.
  final bool hasGoogle;

  /// Opens the choice of a Cesium ion asset; null without an ion token.
  final VoidCallback? onIonAsset;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        for (final value in Tileset.values)
          if (value != Tileset.google || hasGoogle)
            RadioMenuButton<Tileset>(
              value: value,
              groupValue: tileset,
              onChanged: (value) => onTileset(value!),
              child: Text(value.label),
            ),
        const Divider(height: 8),
        CheckboxMenuButton(
          value: overlay != null,
          onChanged: (on) => onOverlay(on! ? Tileset.octree : null),
          child: const Text('Cubes on top, replacing what is under them'),
        ),
        if (onIonAsset != null)
          MenuItemButton(
            onPressed: onIonAsset,
            child: const Text('Cesium ion asset on top…'),
          ),
      ],
      builder: (context, controller, _) => _MapButton(
        icon: Icons.view_in_ar_outlined,
        tooltip: '3D Tiles samples',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
