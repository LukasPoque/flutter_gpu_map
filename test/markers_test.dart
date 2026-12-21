import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/data/clustering.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/render/mesh_worker.dart';
import 'package:flutter_test/flutter_test.dart';

TileId tileOf(LatLng place, int zoom) {
  final p = WebMercator.project(place);
  final n = 1 << zoom;
  return TileId(zoom, (p.x * n).floor(), (p.y * n).floor());
}

void main() {
  group('ClusterIndex', () {
    // The width of a logical pixel at a zoom, on the flat map of the world.
    double pixel(int zoom) => 1 / (512 * (1 << zoom));

    ClusterIndex index(
      List<(double, double)> points, {
      MapClustering? options,
    }) => ClusterIndex(
      Float64List.fromList([for (final p in points) p.$1]),
      Float64List.fromList([for (final p in points) p.$2]),
      options ?? const MapClustering(radius: 40, maxZoom: 10),
    );

    test('points that are close at a zoom are one cluster there', () {
      // 30 pixels apart at zoom 5: together up to zoom 5, apart from 6 on
      // (60 pixels there).
      final d = 30 * pixel(5);
      final clusters = index([(0.5, 0.5), (0.5 + d, 0.5), (0.9, 0.9)]);
      final at5 = clusters.at(5);
      expect(at5, hasLength(2));
      final cluster = at5.firstWhere((n) => n.isCluster);
      expect(cluster.count, 2);
      expect(cluster.x, closeTo(0.5 + d / 2, 1e-12));
      expect(cluster.y, closeTo(0.5, 1e-12));
      expect(at5.where((n) => !n.isCluster).single.point, 2);
      expect(clusters.at(6), hasLength(3));
      expect(clusters.at(6).every((n) => !n.isCluster), isTrue);
      // Beyond the deepest zoom with clusters: the points themselves.
      expect(clusters.at(11).map((n) => n.point), [0, 1, 2]);
      expect(clusters.at(20), hasLength(3));
      // The third point is far away at every zoom.
      expect(clusters.at(0).map((n) => n.count).toSet(), {2, 1});
    });

    test('a cluster knows its points and where it falls apart', () {
      final d = 30 * pixel(5);
      final clusters = index([(0.5, 0.5), (0.5 + d, 0.5), (0.5, 0.5 + d / 4)]);
      final top = clusters.at(0).single;
      expect(top.isCluster, isTrue);
      expect(clusters.leaves(top.id)..sort(), [0, 1, 2]);
      // All three stay one cluster down to zoom 5 and come apart at 6.
      expect(clusters.expansionZoom(top.id), 6);
      expect(clusters.at(6).where((n) => n.isCluster).single.count, 2);
      expect(clusters.expansionZoom(-1), 11);
      expect(clusters.leaves(999), isEmpty);
    });

    test('the center of a cluster is weighted by its points', () {
      final d = 10 * pixel(8);
      final clusters = index([
        (0.2, 0.2),
        (0.2 + d, 0.2),
        (0.2 + 2 * d, 0.2),
        (0.2 + 200 * d, 0.2),
      ]);
      // Three at zoom 8; the fourth joins further out.
      final three = clusters.at(8).firstWhere((n) => n.isCluster);
      expect(three.count, 3);
      expect(three.x, closeTo(0.2 + d, 1e-12));
      final all = clusters.at(2).single;
      expect(all.count, 4);
      expect(all.x, closeTo((3 * (0.2 + d) + 0.2 + 200 * d) / 4, 1e-12));
    });

    test('fewer points than a cluster needs stay apart', () {
      final d = 10 * pixel(8);
      final clusters = index([
        (0.2, 0.2),
        (0.2 + d, 0.2),
      ], options: const MapClustering(radius: 40, maxZoom: 10, minPoints: 3));
      expect(clusters.at(0), hasLength(2));
      expect(clusters.at(0).every((n) => !n.isCluster), isTrue);
    });

    test('no point is lost or counted twice, whatever the zoom', () {
      final random = math.Random(7);
      final points = [
        for (var i = 0; i < 3000; i++)
          (0.4 + random.nextDouble() * 0.2, 0.4 + random.nextDouble() * 0.2),
      ];
      final clusters = index(
        points,
        options: const MapClustering(radius: 50, maxZoom: 14),
      );
      var previous = 0;
      for (var zoom = 0; zoom <= 15; zoom++) {
        final nodes = clusters.at(zoom);
        expect(nodes.fold<int>(0, (sum, n) => sum + n.count), 3000);
        // Zooming in never merges.
        expect(nodes.length, greaterThanOrEqualTo(previous));
        previous = nodes.length;
        // No two nodes of a zoom are much closer than the radius allows:
        // every cluster took what was within the radius of its first point.
        for (final node in nodes) {
          if (node.isCluster) {
            expect(clusters.leaves(node.id), hasLength(node.count));
          }
        }
      }
      expect(clusters.at(15), hasLength(3000));
      // All of them on a hundred pixels at zoom 0: a handful of clusters.
      expect(clusters.at(0).length, lessThan(12));
    });

    test('clusters total the numbers of their points', () {
      // Three points together down to zoom 5, a fourth that joins them at
      // zoom 1.
      final d = 30 * pixel(5);
      final clusters = ClusterIndex(
        Float64List.fromList([0.5, 0.5 + d, 0.5, 0.53]),
        Float64List.fromList([0.5, 0.5, 0.5 + d / 4, 0.5]),
        const MapClustering(
          radius: 40,
          maxZoom: 10,
          totals: {
            'seats': ClusterTotal.sum('seats'),
            'fewest': ClusterTotal.min('seats'),
            'most': ClusterTotal.max('seats'),
            'rated': ClusterTotal.count('rating'),
            'rating': ClusterTotal.mean('rating'),
            'nothing': ClusterTotal.sum('missing'),
          },
        ),
        properties: [
          {'seats': 12, 'rating': 4.5},
          // A text, a flag and what is not a finite number count for
          // nothing.
          {'seats': 30, 'rating': 'good', 'missing': '12'},
          {'seats': 8.5, 'rating': double.nan, 'missing': true},
          {'seats': 1000, 'rating': 1, 'missing': double.infinity},
        ],
      );
      final three = clusters.at(5).firstWhere((n) => n.isCluster);
      expect(three.count, 3);
      // A total no point has a number for is left out.
      expect(clusters.totalsOf(three), {
        'seats': 50.5,
        'fewest': 8.5,
        'most': 30,
        'rated': 1,
        'rating': 4.5,
      });
      // Points have no totals, only clusters.
      final alone = clusters.at(5).firstWhere((n) => !n.isCluster);
      expect(clusters.totalsOf(alone), isEmpty);
      // All four together.
      final all = clusters.at(0).single;
      expect(clusters.totalsOf(all), {
        'seats': 1050.5,
        'fewest': 8.5,
        'most': 1000,
        'rated': 2,
        'rating': 2.75,
      });
      // Without totals, nothing is kept.
      final plain = index([(0.5, 0.5), (0.5 + d, 0.5)]);
      expect(plain.at(0).single.stats, isNull);
      expect(plain.totalsOf(plain.at(0).single), isEmpty);
    });

    test('totals of clusters of clusters are those of the points', () {
      final d = 10 * pixel(8);
      // Two clusters at zoom 8, of three and of two points, which become
      // one at zoom 2.
      final clusters = ClusterIndex(
        Float64List.fromList([
          0.2,
          0.2 + d,
          0.2 + 2 * d,
          0.2 + 200 * d,
          0.2 + 201 * d,
        ]),
        Float64List.fromList([0.2, 0.2, 0.2, 0.2, 0.2]),
        const MapClustering(
          radius: 40,
          maxZoom: 10,
          totals: {
            'sum': ClusterTotal.sum('v'),
            'mean': ClusterTotal.mean('v'),
            'count': ClusterTotal.count('v'),
            'min': ClusterTotal.min('v'),
            'max': ClusterTotal.max('v'),
          },
        ),
        properties: [
          {'v': 0},
          {'v': 0},
          {'v': 0},
          {'v': 10},
          {'v': 10},
        ],
      );
      final at8 = clusters.at(8);
      expect(at8.map((n) => n.count).toList()..sort(), [2, 3]);
      final top = clusters.at(2).single;
      expect(top.children!.every((n) => n.isCluster), isTrue);
      final totals = clusters.totalsOf(top);
      // The mean of the points, not the mean of the two means (5).
      expect(totals['mean'], 4);
      expect(totals['sum'], 20);
      // Sums of whole numbers stay whole.
      expect(totals['sum'], isA<int>());
      expect(totals['count'], 5);
      expect(totals['min'], 0);
      expect(totals['max'], 10);
    });

    test('settings with totals compare by value', () {
      const seats = MapClustering(totals: {'n': ClusterTotal.sum('seats')});
      final again = MapClustering(totals: {'n': ClusterTotal.sum('seats')});
      expect(again, seats);
      expect(again.hashCode, seats.hashCode);
      expect(seats, isNot(const MapClustering()));
      expect(
        seats,
        isNot(const MapClustering(totals: {'n': ClusterTotal.max('seats')})),
      );
      expect(
        seats,
        isNot(const MapClustering(totals: {'m': ClusterTotal.sum('seats')})),
      );
      expect(
        seats,
        isNot(const MapClustering(totals: {'n': ClusterTotal.sum('rooms')})),
      );
      expect(const ClusterTotal.mean('rating').kind, ClusterTotalKind.mean);
      expect(const ClusterTotal.mean('rating').property, 'rating');
      expect(ClusterTotal.count('rating'), const ClusterTotal.count('rating'));
      expect(
        ClusterTotal.count('rating').hashCode,
        const ClusterTotal.count('rating').hashCode,
      );
      expect('${const ClusterTotal.min('seats')}', contains('min'));
      // The data fits the settings to its zoom and keeps the totals.
      final data = MapData(
        const [],
        maxZoom: 10,
        cluster: const MapClustering(
          maxZoom: 16,
          totals: {'n': ClusterTotal.sum('seats')},
        ),
      );
      expect(data.cluster!.maxZoom, 9);
      expect(data.cluster!.totals, {'n': const ClusterTotal.sum('seats')});
    });

    test('counts as short texts', () {
      expect(abbreviateCount(7), '7');
      expect(abbreviateCount(999), '999');
      expect(abbreviateCount(1000), '1k');
      expect(abbreviateCount(1250), '1.2k');
      expect(abbreviateCount(9990), '9.9k');
      expect(abbreviateCount(35400), '35k');
      expect(abbreviateCount(2100000), '2.1M');
    });
  });

  group('MapData with clusters', () {
    const center = LatLng(52.52, 13.405);
    final data = MapData([
      for (var i = 0; i < 40; i++)
        MapFeature.point(
          LatLng(52.52 + (i % 8) * 0.0002, 13.405 + (i ~/ 8) * 0.0002),
          properties: {'name': 'Shop $i'},
          id: i,
        ),
      MapFeature.line(const [LatLng(52.5, 13.4), LatLng(52.54, 13.41)]),
    ], cluster: const MapClustering(radius: 60, maxZoom: 13));

    test('far out the tiles hold a cluster, close in the points', () async {
      final far = MvtTile.decode(
        (await data.tile(tileOf(center, 10)))!,
      ).layers['']!;
      final clusters = far.features.where((f) => f['cluster'] == true).toList();
      expect(clusters.single['point_count'], 40);
      expect(clusters.single['point_count_abbreviated'], '40');
      expect(far.features.where((f) => f['name'] != null), isEmpty);
      // The line is not a point: it is there as it is.
      expect(
        far.features.where((f) => f.type == GeometryType.lineString),
        hasLength(1),
      );

      final id = clusters.single['cluster_id']! as int;
      expect(data.clusterFeaturesOf(id), hasLength(40));
      expect(data.clusterExpansionZoom(id), greaterThan(10));
      expect(data.clusterExpansionZoom(id), lessThanOrEqualTo(14));

      final near = MvtTile.decode(
        (await data.tile(tileOf(center, 16)))!,
      ).layers['']!;
      final points = near.features.where((f) => f.type == GeometryType.point);
      expect(points.every((f) => f['cluster'] == null), isTrue);
      expect(points.first['name'], startsWith('Shop'));
      expect(data.featureOf(points.first.properties)!.type, GeometryType.point);
    });

    test('tiles give clusters their totals, for styles and taps', () async {
      final shops = MapData(
        [
          for (var i = 0; i < 40; i++)
            MapFeature.point(
              LatLng(52.52 + (i % 8) * 0.0002, 13.405 + (i ~/ 8) * 0.0002),
              properties: {'seats': i, if (i.isEven) 'price': i / 2 + 1},
            ),
          // A point of two places: each counts.
          const MapFeature.points(
            [LatLng(52.5201, 13.4051), LatLng(52.5202, 13.4052)],
            properties: {'seats': 100},
          ),
        ],
        cluster: const MapClustering(
          radius: 60,
          maxZoom: 13,
          totals: {
            'seats': ClusterTotal.sum('seats'),
            'cheapest': ClusterTotal.min('price'),
            'priced': ClusterTotal.count('price'),
            'nothing': ClusterTotal.max('none'),
            // The properties of the cluster itself are not given away.
            'point_count': ClusterTotal.sum('seats'),
          },
        ),
      );
      final id = tileOf(center, 10);
      final bytes = (await shops.tile(id))!;
      final cluster = MvtTile.decode(bytes).layers['']!.features.single;
      expect(cluster['cluster'], isTrue);
      expect(cluster['point_count'], 42);
      // 0 + 1 + ... + 39, and the two places of 100.
      expect(cluster['seats'], 780 + 200);
      expect(cluster['cheapest'], 1);
      expect(cluster['priced'], 20);
      expect(cluster.properties.containsKey('nothing'), isFalse);

      // A style filters and labels clusters by their totals.
      final style = MapStyle(
        name: 'shops',
        source: shops.source,
        background: const ui.Color(0x00000000),
        layers: const [
          SymbolStyle(
            id: 'few',
            filter: Filter.lt('seats', 500),
            textProperties: ['seats'],
          ),
          SymbolStyle(
            id: 'many',
            filter: Filter.gte('seats', 500),
            textProperties: ['seats'],
          ),
        ],
      );
      final mesh = buildTileMesh(
        TileBuildJob(bytes: bytes, tile: id, styleZoom: 10, style: style),
      );
      expect(mesh.labels.single.text, '980');
      expect(style.layers[mesh.labels.single.styleIndex].id, 'many');

      // Close in, the points keep their own properties and get no totals.
      final near = MvtTile.decode(
        (await shops.tile(tileOf(center, 16)))!,
      ).layers['']!;
      final point = near.features.firstWhere((f) => f['seats'] == 0);
      expect(point['cheapest'], isNull);
      expect(point['price'], 1);
    });

    test('clusters end before the deepest zoom of the data', () {
      final shallow = MapData(
        const [],
        maxZoom: 10,
        cluster: const MapClustering(maxZoom: 16),
      );
      expect(shallow.cluster!.maxZoom, 9);
      expect(MapData(const []).cluster, isNull);
      expect(MapData(const []).clusterFeaturesOf(3), isEmpty);
    });
  });

  group('MarkerLayer', () {
    testWidgets('markers become features, icons and style layers', (
      tester,
    ) async {
      final layer = MarkerLayer(
        markers: const [
          MapPin(position: LatLng(52.52, 13.40), label: 'Bakery', data: 'a'),
          MapPin(
            position: LatLng(52.53, 13.41),
            icon: MarkerIcon.dot(color: ui.Color(0xFF00AA00)),
          ),
          MapPin(position: LatLng(52.51, 13.42)),
        ],
        cluster: const MapClustering(),
      );
      final style = layer.effectiveStyle;
      // Two looks of markers and the three sizes of clusters.
      final images = style.images!.images;
      expect(images.keys, [
        'marker-0',
        'marker-1',
        'cluster-1',
        'cluster-2',
        'cluster-3',
      ]);
      expect(images['marker-0']!.displayHeight, 36);
      expect(images['marker-1']!.displayWidth, 16);
      expect(images['cluster-3']!.displayWidth, 54);

      final symbols = style.layers.cast<SymbolStyle>();
      expect(symbols.every((s) => s.allowOverlap), isTrue);
      expect(
        symbols.firstWhere((s) => s.id == 'markers-bottom').iconAnchor,
        SymbolAnchor.bottom,
      );
      expect(style.background.a, 0);

      final features = layer.data.features;
      expect(features, hasLength(3));
      expect(features[0].properties['icon'], 'marker-0');
      expect(features[0].properties['label'], 'Bakery');
      expect(features[0].properties['anchor'], 'bottom');
      expect(features[1].properties['icon'], 'marker-1');
      expect(features[1].properties['anchor'], 'center');
      expect(features[1].properties.containsKey('label'), isFalse);
      // The same look, the same picture.
      expect(features[2].properties['icon'], 'marker-0');
      expect(layer.markerOf(features[0])!.data, 'a');
      expect(layer.data.cluster, const MapClustering());
    });

    testWidgets('properties of markers make the totals of their clusters', (
      tester,
    ) async {
      final layer = MarkerLayer(
        markers: const [
          MapPin(
            position: LatLng(52.52, 13.40),
            // The names the layer uses stay its own.
            properties: {'seats': 12, 'label': 'not shown', 'icon': 'x'},
          ),
          MapPin(
            position: LatLng(52.5201, 13.4001),
            label: 'Cafe',
            properties: {'seats': 30},
          ),
        ],
        cluster: const MapClustering(
          totals: {
            'seats': ClusterTotal.sum('seats'),
            'most': ClusterTotal.max('seats'),
          },
        ),
      );
      final features = layer.data.features;
      expect(features[0].properties['seats'], 12);
      expect(features[0].properties['icon'], 'marker-0');
      expect(features[0].properties.containsKey('label'), isFalse);
      expect(features[1].properties['label'], 'Cafe');

      // What a tap on the cluster gives: the properties of its feature.
      final id = tileOf(const LatLng(52.52, 13.40), 10);
      final bytes = await tester.runAsync(() => layer.data.tile(id));
      final cluster = MvtTile.decode(bytes!).layers['']!.features.single;
      expect(cluster['point_count'], 2);
      expect(cluster['seats'], 42);
      expect(cluster['most'], 30);

      // Markers compare their properties too.
      expect(
        const MapPin(position: LatLng(1, 2), properties: {'seats': 1}),
        isNot(const MapPin(position: LatLng(1, 2))),
      );
      expect(
        MapPin(position: const LatLng(1, 2), properties: {'seats': 1}),
        const MapPin(position: LatLng(1, 2), properties: {'seats': 1}),
      );
    });

    testWidgets('a layer built again from equal markers is the same', (
      tester,
    ) async {
      MarkerLayer build({ui.Color color = const ui.Color(0xFF112233)}) =>
          MarkerLayer(
            markers: [
              const MapPin(position: LatLng(1, 2), label: 'A'),
              MapPin(
                position: const LatLng(3, 4),
                icon: MarkerIcon.pin(color: color),
              ),
            ],
          );
      final first = build().effectiveStyle;
      expect(identical(build().effectiveStyle, first), isTrue);
      expect(
        identical(
          build(color: const ui.Color(0xFF445566)).effectiveStyle,
          first,
        ),
        isFalse,
      );
      expect(
        identical(
          MarkerLayer(
            markers: build().markers,
            cluster: const MapClustering(),
          ).effectiveStyle,
          first,
        ),
        isFalse,
      );
    });

    testWidgets('tiles of markers are built in the background', (tester) async {
      // As the map does it: on another isolate, to which neither pictures
      // nor the data as a whole can or should be sent.
      await tester.runAsync(() async {
        final layer = MarkerLayer(
          markers: const [MapPin(position: LatLng(52.52, 13.40), label: 'A')],
          cluster: const MapClustering(),
        );
        final id = tileOf(const LatLng(52.52, 13.40), 15);
        final style = layer.effectiveStyle;
        final mesh = await buildTileMeshInBackground(
          TileBuildJob(
            bytes: (await layer.data.tile(id))!,
            tile: id,
            styleZoom: 15,
            style: style,
            sprites: style.images!.images,
            spriteWidth: style.images!.width,
            spriteHeight: style.images!.height,
          ),
        );
        expect(mesh.labels.single.text, 'A');
        expect(mesh.labels.single.icon, 'marker-0');
      });
    });

    testWidgets('a thousand equal markers share one picture', (tester) async {
      await tester.runAsync(() async {
        final random = math.Random(3);
        final layer = MarkerLayer(
          markers: [
            for (var i = 0; i < 1000; i++)
              MapPin(
                position: LatLng(
                  52.52 + random.nextDouble() * 0.005,
                  13.40 + random.nextDouble() * 0.005,
                ),
                label: i < 2 ? 'Named' : null,
              ),
          ],
        );
        final id = tileOf(const LatLng(52.5225, 13.4025), 12);
        final style = layer.effectiveStyle;
        final sheet = style.images!;
        final mesh = buildTileMesh(
          TileBuildJob(
            bytes: (await layer.data.tile(id))!,
            tile: id,
            styleZoom: 12,
            style: style,
            sprites: sheet.images,
            spriteWidth: sheet.width,
            spriteHeight: sheet.height,
          ),
        );
        final candidates = mesh.labels;
        expect(candidates, hasLength(1000));
        final atlas = (await buildLabelAtlas(
          candidates,
          style,
          12,
          pixelRatio: 2,
          sprites: sheet,
          maxLabels: 8192,
        ))!;
        expect(atlas.sprites, hasLength(candidates.length));
        expect(atlas.sprites.every((s) => s.overlap), isTrue);
        // Two pictures: the pin, and the pin with its name.
        final cells = {for (final s in atlas.sprites) (s.u0, s.v0)};
        expect(cells, hasLength(2));
        expect(atlas.width, lessThan(256));
        // A pin stands on its tip: the anchor is at the bottom of the icon.
        final plain = atlas.sprites.firstWhere((s) => s.text.isEmpty);
        expect(plain.anchorY, closeTo(plain.height - 1, 1.01));
        expect(plain.anchorX, closeTo(plain.width / 2, 0.01));
        final named = atlas.sprites.firstWhere((s) => s.text == 'Named');
        expect(named.height, greaterThan(plain.height));
        expect(named.anchorY, closeTo(36, 0.01));
        // Most important first: north before south.
        for (var i = 1; i < atlas.sprites.length; i++) {
          expect(
            atlas.sprites[i].rank,
            greaterThanOrEqualTo(atlas.sprites[i - 1].rank),
          );
        }
      });
    });
  });

  testWidgets('a sheet of pictures made in the app', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 8, 6),
        ui.Paint()..color = const ui.Color(0xFFFF0000),
      );
      final red = await recorder.endRecording().toImage(8, 6);
      final sheet = SpriteSheet.fromImages({'red': red, 'again': red});
      expect(sheet.images['red']!.width, 8);
      expect(sheet.images['red']!.height, 6);
      expect(sheet.images['again']!.x, greaterThan(sheet.images['red']!.x + 8));
      expect(sheet.width, greaterThanOrEqualTo(8 + 8 + 3));
      expect(sheet.height, 8);

      final painted = SpriteSheet.paint({
        'dot': SpritePainter(const ui.Size(10, 10), (canvas, size) {
          canvas.drawCircle(
            size.center(ui.Offset.zero),
            5,
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      }, pixelRatio: 2);
      final dot = painted.images['dot']!;
      expect(dot.width, 20);
      expect(dot.displayWidth, 10);
      final bytes = (await painted.image.toByteData())!;
      // The middle of the dot is green, its corner clear.
      int alphaAt(int x, int y) =>
          bytes.getUint8((y * painted.width + x) * 4 + 3);
      expect(alphaAt(dot.x + 10, dot.y + 10), 255);
      expect(
        bytes.getUint8(((dot.y + 10) * painted.width + dot.x + 10) * 4 + 1),
        255,
      );
      expect(alphaAt(dot.x, dot.y), 0);
    });
  });

  testWidgets('many layers with clusters keep their tiles', (tester) async {
    List<MarkerLayer> build() => [
      for (var i = 0; i < 9; i++)
        MarkerLayer(
          markers: [MapPin(position: LatLng(i + 0.0, 0))],
          cluster: const MapClustering(),
        ),
    ];
    var layers = build();
    final first = [for (final layer in layers) layer.effectiveStyle];
    for (var i = 0; i < 3; i++) {
      layers = build();
      for (var k = 0; k < layers.length; k++) {
        expect(layers[k].effectiveStyle, same(first[k]), reason: 'layer $k');
      }
    }
  });
}
