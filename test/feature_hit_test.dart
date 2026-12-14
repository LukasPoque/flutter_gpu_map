import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/feature_query.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_test/flutter_test.dart';

Int32List ints(List<int> values) => Int32List.fromList(values);

const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');
const _black = ZoomColor(Color(0xFF000000));

MapStyle styleOf(List<StyleLayer> layers) =>
    MapStyle(source: _source, layers: layers);

/// A tile with a layer of each kind of geometry, 4096 units wide.
MvtTile tile() {
  Uint8List layer(String name, List<TileFeature> features) =>
      encodeVectorTile(features, layer: name)!;
  final bytes = BytesBuilder()
    ..add(
      layer('areas', [
        // A square with a square hole.
        TileFeature(
          GeometryType.polygon,
          [
            ints([1000, 1000, 2000, 1000, 2000, 2000, 1000, 2000]),
            ints([1400, 1400, 1400, 1600, 1600, 1600, 1600, 1400]),
          ],
          properties: {'kind': 'park', 'height': 20, 'base': 5},
        ),
        TileFeature(
          GeometryType.polygon,
          [
            ints([1800, 1800, 2600, 1800, 2600, 2600, 1800, 2600]),
          ],
          properties: {'kind': 'lake', 'height': 40},
        ),
      ]),
    )
    ..add(
      layer('roads', [
        TileFeature(
          GeometryType.lineString,
          [
            ints([0, 3000, 4096, 3000]),
          ],
          properties: {'name': 'Main Street'},
        ),
      ]),
    )
    ..add(
      layer('places', [
        TileFeature(
          GeometryType.point,
          [
            ints([500, 500]),
          ],
          properties: {'name': 'Fountain'},
        ),
        TileFeature(
          GeometryType.point,
          [
            ints([3500, 500]),
          ],
          properties: {'name': 'Kiosk'},
        ),
      ]),
    );
  return MvtTile.decode(bytes.toBytes());
}

void main() {
  // A logical pixel is 8 units of the tile here: a tile of 512 pixels.
  const pixel = 1 / 512;
  FoundFeature? find(
    List<StyleLayer> layers,
    double x,
    double y, {
    double zoom = 14,
    double reach = 0,
    SightAt? sightAt,
  }) => findFeatureAt(
    tile(),
    styleOf(layers),
    x: x / 4096,
    y: y / 4096,
    zoom: zoom,
    pixel: pixel,
    reach: reach,
    sightAt: sightAt,
  );

  group('findFeatureAt', () {
    const areas = FillStyle(id: 'areas', sourceLayer: 'areas', color: _black);
    const roads = LineStyle(
      id: 'roads',
      sourceLayer: 'roads',
      color: _black,
      width: ZoomDouble(4),
    );
    const places = CircleStyle(
      id: 'places',
      sourceLayer: 'places',
      radius: ZoomDouble(5),
    );

    test('areas: inside, in a hole, outside', () {
      expect(find([areas], 1200, 1200)!.feature['kind'], 'park');
      expect(find([areas], 1500, 1500), isNull, reason: 'in the hole');
      expect(find([areas], 500, 3500), isNull);
      // Where two overlap, the one drawn later is on top.
      expect(find([areas], 1900, 1900)!.feature['kind'], 'lake');
      expect(find([areas], 1200, 1200)!.layer, same(areas));
    });

    test('lines: within half their width, and a finger more', () {
      // 4 pixels wide: 16 units to each side.
      expect(find([roads], 2000, 3000)!.feature['name'], 'Main Street');
      expect(find([roads], 2000, 3015), isNotNull);
      expect(find([roads], 2000, 3020), isNull);
      // With a finger of 5 pixels (40 units) around the point.
      expect(find([roads], 2000, 3050, reach: 5 * pixel), isNotNull);
      expect(find([roads], 2000, 3060, reach: 5 * pixel), isNull);
      // The outline of an area is a line too.
      const outlines = LineStyle(
        id: 'outlines',
        sourceLayer: 'areas',
        color: _black,
        width: ZoomDouble(2),
      );
      expect(find([outlines], 1000, 1500)!.feature['kind'], 'park');
      // Its closing edge, from the last corner back to the first.
      expect(find([outlines], 1004, 1700), isNotNull);
      expect(find([outlines], 1200, 1200), isNull);
    });

    test('circles: within their radius and outline', () {
      // 5 pixels: 40 units.
      expect(find([places], 530, 500)!.feature['name'], 'Fountain');
      expect(find([places], 545, 500), isNull);
      const outlined = CircleStyle(
        id: 'places',
        sourceLayer: 'places',
        radius: ZoomDouble(5),
        strokeWidth: ZoomDouble(2),
      );
      expect(find([outlined], 545, 500), isNotNull);
      expect(find([outlined], 3500, 520)!.feature['name'], 'Kiosk');
    });

    test('the layer on top wins, whatever is under it', () {
      const wide = LineStyle(
        id: 'wide',
        sourceLayer: 'roads',
        color: _black,
        width: ZoomDouble(400),
      );
      // The road covers the lake here.
      expect(find([areas, wide], 2200, 2500)!.layer.id, 'wide');
      expect(find([wide, areas], 2200, 2500)!.layer.id, 'areas');
      expect(find([wide, areas], 3500, 2500)!.layer.id, 'wide');
    });

    test('filters, zoom ranges and invisible layers', () {
      expect(
        find(
          [
            FillStyle(
              id: 'lakes',
              sourceLayer: 'areas',
              color: _black,
              filter: Filter.eq('kind', 'lake'),
            ),
          ],
          1200,
          1200,
        ),
        isNull,
      );
      const late = FillStyle(
        id: 'late',
        sourceLayer: 'areas',
        color: _black,
        minZoom: 16,
      );
      expect(find([late], 1200, 1200, zoom: 14.5), isNull);
      expect(find([late], 1200, 1200, zoom: 16.2), isNotNull);
      const clear = FillStyle(
        id: 'clear',
        sourceLayer: 'areas',
        color: _black,
        opacity: ZoomDouble(0),
      );
      expect(find([clear], 1200, 1200), isNull);
      // A width that grows with the zoom is taken at the camera's zoom.
      const growing = LineStyle(
        id: 'growing',
        sourceLayer: 'roads',
        color: _black,
        width: ZoomDouble.stops([(14, 2), (15, 20)]),
      );
      expect(find([growing], 2000, 3040, zoom: 14), isNull);
      expect(find([growing], 2000, 3040, zoom: 14.9), isNotNull);
      expect(
        find(
          [const FillStyle(id: 'none', sourceLayer: 'x', color: _black)],
          1,
          1,
        ),
        isNull,
      );
    });

    group('buildings', () {
      const buildings = ExtrusionStyle(
        id: 'buildings',
        sourceLayer: 'areas',
        color: _black,
        heightProperty: 'height',
        baseProperty: 'base',
      );

      test('by their footprint when seen from straight above', () {
        final found = find([areas, buildings], 1200, 1200)!;
        expect(found.layer.id, 'buildings');
        expect(found.feature['kind'], 'park');
        expect(found.height, 20);
        expect(find([buildings], 500, 3500), isNull);
        // A building comes before what is drawn on the ground over it.
        expect(find([buildings, areas], 1200, 1200)!.layer.id, 'buildings');
      });

      test('by the line of sight when seen from the side', () {
        // A camera in the south that looks north and down at 45 degrees:
        // for every meter of height the line of sight is 10 units further
        // south (larger y), and nearer to the camera.
        SightAt sight(double x, double groundY) =>
            (meters) => (
              x: x / 4096,
              y: (groundY + meters * 10) / 4096,
              t: 1000 - meters,
            );

        // Aimed at the ground north of the park (y 900): the ray passes
        // over ground only until it meets the north wall? No: from the
        // south it meets the building first where it is 20 m high.
        // At 20 m it is over y 1100, inside the footprint: the roof.
        final roof = find([buildings], 1200, 900, sightAt: sight(1200, 900))!;
        expect(roof.feature['kind'], 'park');
        expect(roof.height, 20);
        expect(roof.along, 980);

        // Aimed at ground inside the footprint near its south edge: at
        // roof height the ray is still south of the building (y 2150); it
        // comes in through the south wall at y 2000, 5 m above the ground.
        final wall = find([buildings], 1200, 1950, sightAt: sight(1200, 1950))!;
        expect(wall.feature['kind'], 'park');
        expect(wall.height, closeTo(5, 1e-9));
        expect(wall.along, closeTo(995, 1e-9));

        // Aimed at ground south of the building: over it nowhere.
        expect(
          find([buildings], 1200, 2100, sightAt: sight(1200, 2100)),
          isNull,
        );

        // Through the hole (the courtyard): the ray comes down into the
        // yard without touching the building, if the yard is wide enough.
        // At 20 m it is over y 1700 (building), so it does touch here.
        expect(
          find([buildings], 1500, 1500, sightAt: sight(1500, 1500)),
          isNotNull,
        );

        // Two buildings in the line of sight: the nearer one. The lake
        // house is 40 m high and stands south-east of the park house.
        final both = find([buildings], 1900, 1850, sightAt: sight(1900, 1850))!;
        expect(both.feature['kind'], 'lake');
      });

      test('a building that is lower than its base is none', () {
        const upside = ExtrusionStyle(
          id: 'b',
          sourceLayer: 'areas',
          color: _black,
          heightProperty: 'base',
          baseProperty: 'height',
        );
        expect(find([upside], 1200, 1200), isNull);
      });
    });
  });

  group('findLabelFeature', () {
    const names = SymbolStyle(
      id: 'names',
      sourceLayer: 'places',
      textProperties: ['name'],
    );

    test('the point a label stands on', () {
      final t = tile();
      expect(
        findLabelFeature(
          t,
          names,
          text: 'Kiosk',
          x: 3500 / 4096,
          y: 500 / 4096,
        )!.properties,
        {'name': 'Kiosk'},
      );
      // Another text, or another place: not this label.
      expect(
        findLabelFeature(t, names, text: 'Kiosk', x: 500 / 4096, y: 500 / 4096),
        isNull,
      );
      expect(
        findLabelFeature(t, names, text: 'Bar', x: 3500 / 4096, y: 500 / 4096),
        isNull,
      );
    });

    test('the label of a line or an area is found by its text', () {
      const streets = SymbolStyle(
        id: 'streets',
        sourceLayer: 'roads',
        textProperties: ['name'],
        uppercase: true,
        placement: SymbolPlacement.line,
      );
      final t = tile();
      expect(
        findLabelFeature(t, streets, text: 'MAIN STREET', x: 0.3, y: 0.7)!.type,
        GeometryType.lineString,
      );
      expect(
        findLabelFeature(t, streets, text: 'Main Street', x: 0.3, y: 0.7),
        isNull,
      );
    });

    test('an icon without a text is found by its place', () {
      const icons = SymbolStyle(
        id: 'icons',
        sourceLayer: 'places',
        textProperties: [],
        iconImage: 'dot',
      );
      expect(
        findLabelFeature(
          tile(),
          icons,
          text: '',
          x: 500 / 4096,
          y: 500 / 4096,
        )!.properties['name'],
        'Fountain',
      );
    });
  });

  test('a real tile: its buildings, water and roads can be found', () {
    final real = MvtTile.decode(
      File('test/fixtures/openmaptiles_14_8802_5373.pbf').readAsBytesSync(),
    );
    final style = MapStyles.openFreeMap();
    // In the middle of the first building of the tile that has a height.
    final building = real.layers['building']!.features.firstWhere(
      (f) =>
          f.type == GeometryType.polygon &&
          (f['render_height'] as num? ?? 0) > 3 &&
          f.decodeGeometry().length == 1 &&
          f.decodeGeometry().first.length == 8,
    );
    final ring = building.decodeGeometry().first;
    var cx = 0.0, cy = 0.0;
    for (var i = 0; i < ring.length; i += 2) {
      cx += ring[i];
      cy += ring[i + 1];
    }
    cx /= ring.length / 2;
    cy /= ring.length / 2;
    final found = findFeatureAt(
      real,
      style,
      x: cx / 4096,
      y: cy / 4096,
      zoom: 15,
      pixel: 1 / 512,
    )!;
    expect(found.layer, isA<ExtrusionStyle>());
    expect(found.layer.sourceLayer, 'building');
    // Every point of the tile is on something the style draws, or on
    // bare land.
    var hits = 0;
    final kinds = <String>{};
    for (var x = 0.05; x < 1; x += 0.1) {
      for (var y = 0.05; y < 1; y += 0.1) {
        final at = findFeatureAt(
          real,
          style,
          x: x,
          y: y,
          zoom: 14.5,
          pixel: 1 / 512,
          reach: 4 / 512,
        );
        if (at == null) continue;
        hits++;
        kinds.add(at.layer.sourceLayer);
      }
    }
    expect(hits, greaterThan(50));
    expect(kinds, containsAll(['transportation', 'landuse']));
  });

  group('layers and taps', () {
    const route = [LatLng(52.51, 13.37), LatLng(52.52, 13.38)];

    MapFeatureHit hit(
      VectorTileLayer layer, {
      Map<String, Object?> properties = const {},
      MapFeature? feature,
    }) => MapFeatureHit(
      layer: layer,
      position: const LatLng(52.5, 13.4),
      altitude: 0,
      distance: 100,
      styleLayer: const SymbolStyle(id: 'x', textProperties: []),
      geometryType: GeometryType.point,
      properties: properties,
      feature: feature,
    );

    test('a layer takes taps when someone listens', () {
      expect(const VectorTileLayer().handlesTaps, isFalse);
      expect(VectorTileLayer(onTap: (_) {}).handlesTaps, isTrue);
      expect(const PolylineLayer(polylines: []).handlesTaps, isFalse);
      expect(const MarkerLayer(markers: []).handlesTaps, isFalse);
      // Clusters zoom in when tapped, also without a listener.
      expect(
        const MarkerLayer(markers: [], cluster: MapClustering()).handlesTaps,
        isTrue,
      );
      expect(
        MarkerLayer(markers: const [], onMarkerTap: (_) {}).handlesTaps,
        isTrue,
      );
    });

    test('a tap on a line or an area names it', () {
      final taps = <MapFeatureHit>[];
      final layer = PolylineLayer(
        polylines: const [
          MapPolyline(points: route),
          MapPolyline(points: route, color: Color(0xFFFF0000)),
        ],
        onTap: taps.add,
      );
      final controller = MapController();
      addTearDown(controller.dispose);
      final tapped = hit(layer, feature: layer.data.features[1]);
      layer.handleTap(tapped, controller);
      expect(taps.single, same(tapped));
      expect(layer.polylineOf(tapped), same(layer.polylines[1]));
      expect(layer.polylineOf(hit(layer)), isNull);

      final areas = PolygonLayer(
        polygons: const [
          MapPolygon(points: [LatLng(0, 0), LatLng(0, 1), LatLng(1, 1)]),
        ],
      );
      expect(
        areas.polygonOf(hit(areas, feature: areas.data.features[0])),
        same(areas.polygons[0]),
      );
      expect(areas.mapData, same(areas.data));
    });

    testWidgets('a tap on a marker, and on a cluster', (tester) async {
      final markers = <MapPin>[];
      final clusters = <MapFeatureHit>[];
      final all = <MapFeatureHit>[];
      const pins = [
        MapPin(position: LatLng(52.52, 13.40), data: 'bakery'),
        MapPin(position: LatLng(52.5201, 13.4001), data: 'cafe'),
      ];
      final layer = MarkerLayer(
        markers: pins,
        cluster: const MapClustering(),
        onMarkerTap: markers.add,
        onClusterTap: clusters.add,
        onTap: all.add,
      );
      final controller = MapController();
      addTearDown(controller.dispose);

      layer.handleTap(hit(layer, feature: layer.data.features[1]), controller);
      expect(markers.single.data, 'cafe');
      expect(clusters, isEmpty);

      final cluster = hit(
        layer,
        properties: const {
          'cluster': true,
          'cluster_id': 0,
          'point_count': 2,
          'point_count_abbreviated': '2',
        },
      );
      expect(cluster.isCluster, isTrue);
      expect(cluster.clusterId, 0);
      expect(cluster.pointCount, 2);
      layer.handleTap(cluster, controller);
      expect(clusters.single, same(cluster));
      expect(markers, hasLength(1));
      expect(all, hasLength(2));

      // Without a listener for clusters the map zooms in on the cluster,
      // to where it falls apart.
      final zooming = MarkerLayer(
        markers: pins,
        cluster: const MapClustering(),
      );
      final expansion = zooming.data.clusterExpansionZoom(0);
      expect(expansion, greaterThan(10));
      zooming.handleTap(
        hit(zooming, properties: cluster.properties),
        controller,
      );
      for (var i = 0; i < 100; i++) {
        controller.tick(0.1);
      }
      expect(controller.camera.zoom, closeTo(expansion, 1e-9));
      expect(controller.camera.center.latitude, closeTo(52.5, 1e-9));
      expect(controller.camera.center.longitude, closeTo(13.4, 1e-9));
    });

    test('a hit that is no cluster', () {
      final plain = hit(
        const VectorTileLayer(),
        properties: const {'name': 'A'},
      );
      expect(plain.isCluster, isFalse);
      expect(plain.clusterId, isNull);
      expect(plain.pointCount, 1);
      expect('$plain', contains('name: A'));
      expect(plain.overlay, isFalse);
    });
  });
}
