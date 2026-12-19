import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/layers/map_floor_controller.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile_writer.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Int32List ints(List<int> values) => Int32List.fromList(values);

/// A square of [side] extent units with its lower left corner at [x], [y].
Int32List square(int x, int y, [int side = 400]) =>
    ints([x, y, x + side, y, x + side, y + side, x, y + side]);

/// A feature with [properties], decoded the way the map reads it.
MvtFeature feature(Map<String, Object?> properties) {
  final bytes = encodeVectorTile([
    TileFeature(GeometryType.point, [
      ints([10, 10]),
    ], properties: properties),
  ])!;
  return MvtTile.decode(bytes).layers['']!.features.single;
}

/// A vector tile with one layer per entry of [layers].
Uint8List tileOf(Map<String, List<TileFeature>> layers) {
  final out = BytesBuilder();
  for (final MapEntry(key: name, value: features) in layers.entries) {
    out.add(encodeVectorTile(features, layer: name)!);
  }
  return out.toBytes();
}

const _tile = TileId(17, 70406, 42967);

/// A small station in the indoor= schema: a room and a name on each of
/// two levels, a corridor on both, and a shop on the ground floor.
final _station = tileOf({
  'area': [
    TileFeature(
      GeometryType.polygon,
      [square(100, 100)],
      properties: {'class': 'room', 'level': '0', 'is_poi': false},
    ),
    TileFeature(
      GeometryType.polygon,
      [square(2000, 2000)],
      properties: {'class': 'room', 'level': '1', 'is_poi': false},
    ),
    TileFeature(
      GeometryType.polygon,
      [square(1000, 3000, 200)],
      properties: {'class': 'area', 'level': '0', 'is_poi': false},
    ),
    TileFeature(
      GeometryType.polygon,
      [square(1000, 3000, 200)],
      properties: {'class': 'area', 'level': '1', 'is_poi': false},
    ),
  ],
  'area_name': [
    TileFeature(
      GeometryType.point,
      [
        ints([300, 300]),
      ],
      properties: {'name': 'Ticket office', 'level': '0'},
    ),
    TileFeature(
      GeometryType.point,
      [
        ints([2200, 2200]),
      ],
      properties: {'name': 'Lounge', 'level': '1'},
    ),
    TileFeature(
      GeometryType.point,
      [
        ints([2300, 600]),
      ],
      properties: {'name': '', 'ref': 'B 12', 'level': '1'},
    ),
  ],
  'poi': [
    TileFeature(
      GeometryType.point,
      [
        ints([1500, 1500]),
      ],
      properties: {
        'name': 'Bakery',
        'class': 'shop',
        'subclass': 'bakery',
        'level': '0',
        'rank': 1,
      },
    ),
    TileFeature(
      GeometryType.point,
      [
        ints([1600, 1500]),
      ],
      properties: {'class': 'elevator', 'subclass': 'elevator', 'level': '0'},
    ),
  ],
  'transportation': [
    TileFeature(
      GeometryType.lineString,
      [
        ints([500, 3500, 900, 3500]),
      ],
      properties: {'class': 'steps', 'level': '0'},
    ),
  ],
});

TileMeshData _build(
  Uint8List bytes,
  MapStyle style, {
  int styleZoom = 18,
  String? levelKey,
}) => buildTileMesh(
  TileBuildJob(
    bytes: bytes,
    tile: _tile,
    styleZoom: styleZoom,
    style: style,
    levelKey: levelKey,
  ),
);

List<String> _names(TileMeshData mesh) =>
    [for (final label in mesh.labels) label.text]..sort();

void main() {
  group('levels of a feature', () {
    test('one level, as text or as a number', () {
      expect(MapFloorController.levelsOf('1'), ['1']);
      expect(MapFloorController.levelsOf('-1'), ['-1']);
      expect(MapFloorController.levelsOf('1.5'), ['1.5']);
      expect(MapFloorController.levelsOf(2), ['2']);
      expect(MapFloorController.levelsOf(2.0), ['2']);
      expect(MapFloorController.levelsOf(0.5), ['0.5']);
    });

    test('a list of levels', () {
      expect(MapFloorController.levelsOf('0;1'), ['0', '1']);
      expect(MapFloorController.levelsOf('1.5;2.5'), ['1.5', '2.5']);
      expect(MapFloorController.levelsOf(' 0 ; 1 '), ['0', '1']);
      expect(MapFloorController.levelsOf('1;1;2'), ['1', '2']);
    });

    test('ranges of whole levels', () {
      expect(MapFloorController.levelsOf('1-3'), ['1', '2', '3']);
      expect(MapFloorController.levelsOf('-3--1'), ['-3', '-2', '-1']);
      expect(MapFloorController.levelsOf('1-3;5'), ['1', '2', '3', '5']);
      expect(MapFloorController.levelsOf('-1-3;5'), [
        '-1',
        '0',
        '1',
        '2',
        '3',
        '5',
      ]);
      expect(MapFloorController.levelsOf('3-1'), ['1', '2', '3']);
    });

    test('nothing that is not a level', () {
      expect(MapFloorController.levelsOf(null), isEmpty);
      expect(MapFloorController.levelsOf(''), isEmpty);
      expect(MapFloorController.levelsOf('HELLO'), isEmpty);
      expect(MapFloorController.levelsOf('1,2'), isEmpty);
      expect(MapFloorController.levelsOf(true), isEmpty);
      expect(MapFloorController.levelsOf(double.nan), isEmpty);
      // A range of thousands of levels is a mistake in the data.
      expect(MapFloorController.levelsOf('0-5000'), isEmpty);
      // The good parts of a list stay.
      expect(MapFloorController.levelsOf('0;G;2'), ['0', '2']);
    });
  });

  group('Filter.onLevel', () {
    test('matches a feature on that level', () {
      expect(const Filter.onLevel('0').matches(feature({'level': '0'})), true);
      expect(const Filter.onLevel('1').matches(feature({'level': '0'})), false);
    });

    test('matches a feature on several levels on each of them', () {
      final both = feature({'level': '0;1'});
      expect(const Filter.onLevel('0').matches(both), true);
      expect(const Filter.onLevel('1').matches(both), true);
      expect(const Filter.onLevel('2').matches(both), false);
      final range = feature({'level': '-1-2'});
      for (final level in ['-1', '0', '1', '2']) {
        expect(Filter.onLevel(level).matches(range), true, reason: level);
      }
      expect(const Filter.onLevel('3').matches(range), false);
    });

    test('compares levels as numbers', () {
      expect(const Filter.onLevel('1').matches(feature({'level': 1})), true);
      expect(const Filter.onLevel('1').matches(feature({'level': 1.0})), true);
      expect(
        const Filter.onLevel('1.0').matches(feature({'level': '1'})),
        true,
      );
      expect(
        const Filter.onLevel('0.5').matches(feature({'level': 0.5})),
        true,
      );
      expect(
        const Filter.onLevel('1').matches(feature({'level': '10'})),
        false,
      );
    });

    test('a feature without a level is on none', () {
      expect(const Filter.onLevel('0').matches(feature({'name': 'x'})), false);
      expect(
        const Filter.onLevel('0').matches(feature({'level': 'roof'})),
        false,
      );
    });

    test('reads another property when told to', () {
      final repeated = feature({'level': '0', 'repeat_on': '1-3'});
      expect(
        const Filter.onLevel('2', key: 'repeat_on').matches(repeated),
        true,
      );
      expect(const Filter.onLevel('2').matches(repeated), false);
    });

    test('compares by value', () {
      expect(Filter.onLevel('1'), const Filter.onLevel('1'));
      expect(Filter.onLevel('1').hashCode, const Filter.onLevel('1').hashCode);
      expect(Filter.onLevel('1'), isNot(const Filter.onLevel('2')));
      expect(
        Filter.onLevel('1'),
        isNot(const Filter.onLevel('1', key: 'floor')),
      );
      expect(Filter.onLevel('1'), isNot(const Filter.eq('level', '1')));
    });

    test('a style layer draws the features of its level only', () {
      MapStyle style(String level) => MapStyle(
        source: const VectorTileSource.xyz('https://example.com/{z}/{x}/{y}'),
        layers: [
          FillStyle(
            id: 'rooms',
            sourceLayer: 'area',
            filter: Filter.onLevel(level),
            color: const ZoomColor(Color(0xFFFF0000)),
          ),
        ],
      );
      // Two rooms of four corners each on level 0 and on level 1, with a
      // corridor on each.
      final ground = _build(_station, style('0'));
      final first = _build(_station, style('1'));
      expect(ground.flat.indices.length, 12);
      expect(first.flat.indices.length, 12);
      expect(_build(_station, style('2')).flat.isEmpty, true);
    });
  });

  group('levels in a tile', () {
    test('the build lists them when asked', () {
      final bytes = tileOf({
        'area': [
          TileFeature(
            GeometryType.polygon,
            [square(0, 0)],
            properties: {'level': '0;1'},
          ),
          TileFeature(
            GeometryType.polygon,
            [square(0, 0)],
            properties: {'level': '-1'},
          ),
          TileFeature(GeometryType.polygon, [square(0, 0)]),
        ],
        'poi': [
          TileFeature(
            GeometryType.point,
            [
              ints([5, 5]),
            ],
            properties: {'level': 2},
          ),
        ],
      });
      const style = MapStyle(
        source: VectorTileSource.xyz('https://example.com/{z}/{x}/{y}'),
        layers: [],
      );
      expect(_build(bytes, style, levelKey: 'level').levels, {
        '-1',
        '0',
        '1',
        '2',
      });
      expect(_build(bytes, style).levels, isNull);
      expect(_build(bytes, style, levelKey: 'floor').levels, isEmpty);
    });
  });

  group("data of the app's own on levels", () {
    // A hall on the ground floor and the first, a room above it.
    const hall = [
      LatLng(52.5250, 13.3690),
      LatLng(52.5250, 13.3698),
      LatLng(52.5254, 13.3698),
      LatLng(52.5254, 13.3690),
    ];
    const room = [
      LatLng(52.5251, 13.3691),
      LatLng(52.5251, 13.3693),
      LatLng(52.5253, 13.3693),
      LatLng(52.5253, 13.3691),
    ];
    final building = MapData([
      MapFeature.polygon(hall, properties: {'level': '0;1', 'name': 'Hall'}),
      MapFeature.polygon(room, properties: {'level': 1, 'name': 'Office'}),
    ]);
    final id = TileId(
      16,
      (WebMercator.project(hall.first).x * (1 << 16)).floor(),
      (WebMercator.project(hall.first).y * (1 << 16)).floor(),
    );

    Future<TileMeshData> build(String level) async => buildTileMesh(
      TileBuildJob(
        bytes: (await building.tile(id))!,
        tile: id,
        styleZoom: 18,
        style: DataLayer(
          data: building,
          floors: MapFloorController(),
          styles: [
            FillStyle(id: 'rooms', filter: Filter.onLevel(level)),
            SymbolStyle(
              id: 'names',
              filter: Filter.onLevel(level),
              textProperties: const ['name'],
            ),
          ],
        ).effectiveStyle,
        levelKey: 'level',
      ),
    );

    test('draws the features of the level shown', () async {
      final ground = await build('0');
      final first = await build('1');
      expect(_names(ground), ['Hall']);
      expect(_names(first), ['Hall', 'Office']);
      expect(
        first.flat.indices.length,
        greaterThan(ground.flat.indices.length),
      );
      expect((await build('2')).flat.isEmpty, true);
    });

    test('tells the levels it has', () async {
      expect((await build('0')).levels, {'0', '1'});
    });
  });

  group('MapFloorController', () {
    test('tells its listeners about a new level, not about the same', () {
      final floors = MapFloorController();
      var told = 0;
      floors.addListener(() => told++);
      expect(floors.level, '0');
      floors.select('1');
      expect(floors.level, '1');
      expect(told, 1);
      floors.select('1');
      floors.level = '1.0';
      expect(told, 1);
      floors.level = '-1';
      expect(floors.level, '-1');
      expect(told, 2);
    });

    test('merges the levels of its layers, the top floor first', () {
      final floors = MapFloorController();
      final indoor = Object(), own = Object();
      reportFloorLevels(floors, indoor, {'0', '1'});
      reportFloorLevels(floors, own, {'-1', '0', '2.5'});
      expect(floors.levels, ['2.5', '1', '0', '-1']);
      forgetFloorLevels(floors, own);
      expect(floors.levels, ['1', '0']);
    });

    test('tells its listeners when the levels in view change', () {
      final floors = MapFloorController();
      final layer = Object();
      var told = 0;
      floors.addListener(() => told++);
      reportFloorLevels(floors, layer, {'0', '1'});
      expect(told, 1);
      reportFloorLevels(floors, layer, {'1', '0'});
      expect(told, 1);
      reportFloorLevels(floors, layer, {'0'});
      expect(told, 2);
      expect(() => floors.levels.add('3'), throwsUnsupportedError);
    });

    test('shows the ground floor when its level is not in view', () {
      final floors = MapFloorController(level: '3');
      reportFloorLevels(floors, Object(), {'0', '1', '2'});
      expect(floors.level, '0');
    });

    test('without a ground floor, the level nearest to it', () {
      final floors = MapFloorController(level: '5');
      final layer = Object();
      reportFloorLevels(floors, layer, {'1', '2'});
      expect(floors.level, '1');
      reportFloorLevels(floors, layer, {'-2', '-1'});
      expect(floors.level, '-1');
    });

    test('keeps its level while nothing is in view', () {
      final floors = MapFloorController(level: '2');
      final layer = Object();
      reportFloorLevels(floors, layer, {'0', '1', '2'});
      reportFloorLevels(floors, layer, {});
      expect(floors.level, '2');
      expect(floors.levels, isEmpty);
      // A level shown in the view is kept as well.
      reportFloorLevels(floors, layer, {'1', '2'});
      expect(floors.level, '2');
    });
  });

  group('IndoorLayer', () {
    test('asks indoor= for its TileJSON with the key', () async {
      final asked = <Uri>[];
      final client = MockClient((request) async {
        asked.add(request.url);
        return http.Response(
          jsonEncode({
            'tilejson': '2.0.0',
            'tiles': [
              'https://tiles.indoorequal.org/tiles/{z}/{x}/{y}.pbf?key=KEY',
            ],
            'minzoom': 0,
            'maxzoom': 17,
          }),
          200,
        );
      });
      const layer = IndoorLayer(apiKey: 'KEY');
      final source = await TileFetcher(
        client: client,
      ).resolve(layer.effectiveStyle.source);
      expect(asked.single.toString(), 'https://tiles.indoorequal.org/?key=KEY');
      expect(source.maxZoom, 17);
      expect(
        source.urlFor(const TileId(17, 1, 2)).toString(),
        'https://tiles.indoorequal.org/tiles/17/1/2.pbf?key=KEY',
      );
    });

    test('credits indoor=, OpenMapTiles and OpenStreetMap', () {
      expect(
        const IndoorLayer(apiKey: 'KEY').effectiveStyle.source.attribution,
        '© indoor= © OpenMapTiles © OpenStreetMap contributors',
      );
    });

    test('a server of its own needs no key', () {
      expect(
        const IndoorLayer(
          url: 'https://indoor.example.com/',
        ).effectiveStyle.source.tileJsonUrl,
        'https://indoor.example.com/',
      );
      expect(
        const IndoorLayer(
          url: 'https://indoor.example.com/?lang=de',
          apiKey: 'a b',
        ).effectiveStyle.source.tileJsonUrl,
        'https://indoor.example.com/?lang=de&key=a+b',
      );
    });

    test('draws the rooms and the names of one level', () {
      final ground = _build(
        _station,
        const IndoorLayer(apiKey: 'KEY').effectiveStyle,
      );
      final first = _build(
        _station,
        const IndoorLayer(apiKey: 'KEY', level: '1').effectiveStyle,
      );
      final none = _build(
        _station,
        const IndoorLayer(apiKey: 'KEY', level: '7').effectiveStyle,
      );
      expect(_names(ground), ['Bakery', 'Ticket office']);
      expect(_names(first), ['B 12', 'Lounge']);
      expect(ground.flat.isEmpty, false);
      expect(first.flat.isEmpty, false);
      expect(none.flat.isEmpty, true);
      expect(none.labels, isEmpty);
    });

    test('follows the level of its controller', () {
      final floors = MapFloorController();
      final layer = IndoorLayer(apiKey: 'KEY', floors: floors, level: '1');
      final ground = layer.effectiveStyle;
      // The same style object while the level stays: the map keeps its
      // tiles.
      expect(identical(layer.effectiveStyle, ground), true);
      expect(_names(_build(_station, ground)), ['Bakery', 'Ticket office']);
      floors.select('1');
      final first = layer.effectiveStyle;
      expect(identical(first, ground), false);
      expect(_names(_build(_station, first)), ['B 12', 'Lounge']);
      floors.select('0');
      expect(identical(layer.effectiveStyle, ground), true);
    });

    test('draws nothing before zoom 17, where indoor= has no rooms', () {
      final style = const IndoorLayer(apiKey: 'KEY').effectiveStyle;
      expect(style.layers.any((layer) => layer.isVisibleAt(16)), false);
      expect(style.layers.every((layer) => layer.isVisibleAt(17)), true);
      expect(style.background.a, 0);
    });
  });

  group('MapFloorSwitcher', () {
    Widget switcher(MapFloorController floors) => Directionality(
      textDirection: TextDirection.ltr,
      child: MapFloorSwitcher(
        controller: floors,
        builder: (context, levels, level, select) => Column(
          children: [
            for (final each in levels)
              GestureDetector(
                onTap: () => select(each),
                child: Text(each == level ? '[$each]' : each),
              ),
          ],
        ),
      ),
    );

    testWidgets('shows the levels in view and the one shown', (tester) async {
      final floors = MapFloorController();
      reportFloorLevels(floors, Object(), {'0', '1', '-1'});
      await tester.pumpWidget(switcher(floors));
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data)
          .toList();
      expect(texts, ['1', '[0]', '-1']);
    });

    testWidgets('a tap selects a level', (tester) async {
      final floors = MapFloorController();
      reportFloorLevels(floors, Object(), {'0', '1'});
      await tester.pumpWidget(switcher(floors));
      await tester.tap(find.text('1'));
      await tester.pump();
      expect(floors.level, '1');
      expect(find.text('[1]'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
    });

    testWidgets('follows the levels in view', (tester) async {
      final floors = MapFloorController();
      final layer = Object();
      await tester.pumpWidget(switcher(floors));
      expect(find.byType(Text), findsNothing);
      reportFloorLevels(floors, layer, {'0', '2'});
      await tester.pump();
      expect(find.text('2'), findsOneWidget);
      floors.select('2');
      await tester.pump();
      expect(find.text('[2]'), findsOneWidget);
    });

    testWidgets('follows a new controller', (tester) async {
      final first = MapFloorController();
      final second = MapFloorController(level: '3');
      reportFloorLevels(second, Object(), {'3', '4'});
      await tester.pumpWidget(switcher(first));
      await tester.pumpWidget(switcher(second));
      expect(find.text('[3]'), findsOneWidget);
      // The first one is no longer listened to.
      reportFloorLevels(first, Object(), {'0'});
      await tester.pump();
      expect(find.text('[0]'), findsNothing);
    });
  });
}
