import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_builder.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/style/sprite_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

/// A 64 by 32 sheet: the left half red, the right half blue.
Future<ui.Image> sheetImage() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawRect(
      const ui.Rect.fromLTWH(0, 0, 32, 32),
      ui.Paint()..color = const ui.Color(0xFFFF0000),
    )
    ..drawRect(
      const ui.Rect.fromLTWH(32, 0, 32, 32),
      ui.Paint()..color = const ui.Color(0xFF0000FF),
    );
  return recorder.endRecording().toImage(64, 32);
}

const index = <String, Object?>{
  'red': {'x': 0, 'y': 0, 'width': 32, 'height': 32, 'pixelRatio': 2},
  'blue': {'x': 32, 'y': 0, 'width': 32, 'height': 32, 'pixelRatio': 1},
  'broken': {'x': 0, 'y': 0},
  'empty': {'x': 0, 'y': 0, 'width': 0, 'height': 4},
};

void main() {
  const tile = TileId(14, 8802, 5373);
  final bytes = fixture('openmaptiles_14_8802_5373.pbf');
  const source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}.pbf');
  final images = parseSpriteIndex(index);

  group('sprite sheets', () {
    test('the index is read, bad entries are skipped', () {
      expect(images.keys, ['red', 'blue']);
      expect(images['red']!.displayWidth, 16);
      expect(images['blue']!.displayWidth, 32);
      expect(images['blue']!.x, 32);
    });

    test('addresses keep their query string', () {
      expect(
        '${spriteUri('https://example.com/sprites/ofm', '@2x.png')}',
        'https://example.com/sprites/ofm@2x.png',
      );
      expect(
        '${spriteUri('https://example.com/sprite?key=abc', '.json')}',
        'https://example.com/sprite.json?key=abc',
      );
    });

    test('image names are filled from the feature', () {
      final feature = {'class': 'bus', 'ref_length': 2.0, 'rank': 1.5};
      String? fill(String template) =>
          fillTemplate(template, (k) => feature[k]);
      expect(fill('arrow'), 'arrow');
      expect(fill('{class}_11'), 'bus_11');
      expect(fill('road_{ref_length}'), 'road_2');
      expect(fill('r{rank}'), 'r1.5');
      expect(fill('{class}_{missing}'), isNull);
    });

    testWidgets('a sheet is downloaded, double resolution first', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final image = await sheetImage();
        final png = (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
        final requested = <String>[];
        final client = MockClient((request) async {
          requested.add(request.url.path);
          if (request.url.path.contains('@2x')) return http.Response('', 404);
          return request.url.path.endsWith('.json')
              ? http.Response(jsonEncode(index), 200)
              : http.Response.bytes(png, 200);
        });
        final sheet = await SpriteSheet.load(
          'https://example.com/sprites/test',
          httpClient: client,
          highDpi: true,
        );
        expect(requested, [
          '/sprites/test@2x.json',
          '/sprites/test.json',
          '/sprites/test.png',
        ]);
        expect(sheet.width, 64);
        expect(sheet.height, 32);
        expect(sheet.images.keys, ['red', 'blue']);

        await expectLater(
          SpriteSheet.load(
            'https://example.com/none',
            httpClient: MockClient((_) async => http.Response('', 404)),
          ),
          throwsA(isA<http.ClientException>()),
        );
      });
    });
  });

  group('patterned fills', () {
    MapStyle style(String? pattern) => MapStyle(
      source: source,
      layers: [
        FillStyle(
          id: 'landcover',
          sourceLayer: 'landcover',
          pattern: pattern,
          opacity: const ZoomDouble(0.5),
        ),
      ],
    );
    TileMeshData build(MapStyle style, {bool withSprites = true}) =>
        buildTileMesh(
          TileBuildJob(
            bytes: bytes,
            tile: tile,
            styleZoom: 14,
            style: style,
            sprites: withSprites ? images : null,
            spriteWidth: 64,
            spriteHeight: 32,
          ),
        );

    test('vertices carry the repeat size and the sheet rectangle', () {
      final flat = build(style('blue')).flat;
      expect(flat.isEmpty, isFalse);
      final repeat = 32 * WebMercator.unitsPerPixel(14);
      for (var v = 0; v < flat.vertexCount; v++) {
        // Marked as a pattern where strokes carry their side.
        expect(flat.extrusions[v * 3 + 1], 2);
        expect(flat.extrusions[v * 3], closeTo(repeat, 1e-3));
        expect(flat.extrusions[v * 3 + 2], closeTo(repeat, 1e-3));
        // Not a stroke.
        expect(flat.widths[v * 2], 0);
        expect(flat.widths[v * 2 + 1], 0);
        // Half a pixel inside the right half of the sheet.
        expect(flat.lineInfo[v * 4], closeTo(32.5 / 64, 1e-6));
        expect(flat.lineInfo[v * 4 + 1], closeTo(0.5 / 32, 1e-6));
        expect(flat.lineInfo[v * 4 + 2], closeTo(31 / 64, 1e-6));
        expect(flat.lineInfo[v * 4 + 3], closeTo(31 / 32, 1e-6));
        expect(flat.colors[v * 4 + 3], closeTo(0.5, 1e-6));
      }
    });

    test('a double resolution image repeats at half its pixel size', () {
      final flat = build(style('red')).flat;
      expect(
        flat.extrusions[0],
        closeTo(16 * WebMercator.unitsPerPixel(14), 1e-3),
      );
    });

    test('nothing is drawn while the image is missing', () {
      expect(build(style('nope')).flat.isEmpty, isTrue);
      expect(build(style('blue'), withSprites: false).flat.isEmpty, isTrue);
      // The same layer without a pattern is a plain fill.
      final plain = build(style(null)).flat;
      expect(plain.isEmpty, isFalse);
      expect(plain.extrusions[1], 0);
    });
  });

  group('icons', () {
    List<LabelCandidate> labels(SymbolStyle symbol) => buildTileMesh(
      TileBuildJob(
        bytes: bytes,
        tile: tile,
        styleZoom: 14,
        style: MapStyle(source: source, layers: [symbol]),
        sprites: images,
        spriteWidth: 64,
        spriteHeight: 32,
      ),
    ).labels;

    test('points of interest get the icon of their class', () {
      final candidates = labels(
        const SymbolStyle(
          id: 'poi',
          sourceLayer: 'poi',
          textProperties: ['name'],
          iconImage: '{class}',
        ),
      );
      expect(candidates, isNotEmpty);
      expect(candidates.every((c) => c.icon != null), isTrue);
      expect(candidates.map((c) => c.icon).toSet().length, greaterThan(1));
      expect(candidates.any((c) => c.text.isNotEmpty), isTrue);
    });

    test('an icon layer needs no text', () {
      final candidates = labels(
        const SymbolStyle(
          id: 'poi',
          sourceLayer: 'poi',
          textProperties: [],
          iconImage: 'red',
        ),
      );
      expect(candidates, isNotEmpty);
      expect(
        candidates.every((c) => c.text.isEmpty && c.icon == 'red'),
        isTrue,
      );
    });

    test('shields stand upright along the road, arrows follow it', () {
      const shield = SymbolStyle(
        id: 'shield',
        sourceLayer: 'transportation_name',
        textProperties: ['ref'],
        iconImage: 'red',
        iconTextFit: true,
        placement: SymbolPlacement.line,
        upright: true,
      );
      final shields = labels(shield);
      expect(shields, isNotEmpty);
      expect(shields.every((c) => c.angle == null), isTrue);
      final half = WebMercator.tileSizeUnits(14) / 2;
      expect(
        shields.every((c) => c.x.abs() <= half && c.z.abs() <= half),
        isTrue,
      );

      final arrows = labels(
        const SymbolStyle(
          id: 'oneway',
          sourceLayer: 'transportation',
          textProperties: [],
          iconImage: 'blue',
          placement: SymbolPlacement.line,
        ),
      );
      expect(arrows, isNotEmpty);
      expect(arrows.every((c) => c.angle != null && c.text.isEmpty), isTrue);
    });

    testWidgets('the atlas holds icons, shields and plain text', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final sheet = SpriteSheet(await sheetImage(), images);
        const poi = SymbolStyle(
          id: 'poi',
          sourceLayer: 'poi',
          textProperties: ['name'],
          iconImage: '{class}',
          haloWidth: ZoomDouble(0),
        );
        const shield = SymbolStyle(
          id: 'shield',
          sourceLayer: 'roads',
          textProperties: ['ref'],
          iconImage: 'red',
          iconTextFit: true,
          haloWidth: ZoomDouble(0),
        );
        // An image made for its text: the text lies on its middle.
        const badge = SymbolStyle(
          id: 'badge',
          sourceLayer: 'roads',
          textProperties: ['ref'],
          iconImage: 'blue',
          textOverIcon: true,
          size: ZoomDouble(10),
          haloWidth: ZoomDouble(0),
        );
        final style = MapStyle(source: source, layers: [poi, shield, badge]);
        LabelCandidate candidate(String text, String? icon, int layer) =>
            LabelCandidate(
              text: text,
              icon: icon,
              x: 0,
              z: 0,
              styleIndex: layer,
              rank: layer.toDouble(),
            );
        final atlas = await buildLabelAtlas(
          [
            candidate('Bakery', 'blue', 0),
            candidate('', 'blue', 0),
            candidate('No icon here', 'missing', 0),
            candidate('', 'missing', 0),
            candidate('A 100', 'red', 1),
            candidate('B 2', 'blue', 2),
          ],
          style,
          14,
          pixelRatio: 1,
          sprites: sheet,
        );
        expect(atlas, isNotNull);
        // The label with neither text nor a known icon is left out.
        expect(atlas!.sprites, hasLength(5));
        // The badge keeps the size of its 32 pixel image and is anchored at
        // its middle.
        final onIcon = atlas.sprites.firstWhere((s) => s.text == 'B 2');
        expect(onIcon.width, 34);
        expect(onIcon.height, 34);
        expect(onIcon.anchorX, 17);
        expect(onIcon.anchorY, 17);
        final withText = atlas.sprites.firstWhere((s) => s.text == 'Bakery');
        final iconOnly = atlas.sprites.firstWhere((s) => s.text.isEmpty);
        final textOnly = atlas.sprites.firstWhere(
          (s) => s.text == 'No icon here',
        );
        final road = atlas.sprites.firstWhere((s) => s.text == 'A 100');

        // The blue icon is 32 logical pixels; alone it is the whole label.
        expect(iconOnly.width, 34);
        expect(iconOnly.height, 34);
        expect(iconOnly.anchorX, 17);
        // With a name the icon sits on the place and the text hangs below.
        expect(withText.height, greaterThan(32 + 10));
        expect(withText.anchorY, 16);
        expect(withText.anchorX, withText.width / 2);
        // Text alone is anchored at its middle.
        expect(textOnly.anchorY, textOnly.height / 2);
        // A shield wraps its number and is anchored at its middle.
        expect(road.width, greaterThan(16));
        expect(road.anchorY, road.height / 2);

        // The middle of the icon-only cell is blue, from the sheet.
        final x = ((iconOnly.u0 + iconOnly.u1) / 2 * atlas.width).round();
        final y = ((iconOnly.v0 + iconOnly.v1) / 2 * atlas.height).round();
        final p = (y * atlas.width + x) * 4;
        expect(atlas.pixels[p], lessThan(10));
        expect(atlas.pixels[p + 2], greaterThan(245));
        expect(atlas.pixels[p + 3], 255);
        // The middle of the shield is the red icon under the text, or text.
        final sx = (road.u0 * atlas.width).round() + 3;
        final sy = ((road.v0 + road.v1) / 2 * atlas.height).round();
        final q = (sy * atlas.width + sx) * 4;
        expect(atlas.pixels[q], greaterThan(245));
        expect(atlas.pixels[q + 2], lessThan(10));
      });
    });
  });

  test('an address of a sheet is never shown with its key', () async {
    const address = 'https://me:pw@example.com/sprite?key=SECRET';
    for (final client in [
      MockClient((_) async => http.Response('', 404)),
      MockClient(
        (request) async =>
            throw http.ClientException('no way to ${request.url}', request.url),
      ),
    ]) {
      Object? error;
      try {
        await SpriteSheet.load(address, httpClient: client);
      } catch (e) {
        error = e;
      }
      expect(error, isA<http.ClientException>());
      expect('$error', contains('example.com/sprite'));
      expect('$error', isNot(contains('SECRET')));
      expect('$error', isNot(contains('pw')));
    }
  });
}
