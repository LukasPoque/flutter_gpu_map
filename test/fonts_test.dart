import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_test/flutter_test.dart';

/// A style document with one label layer in the fonts [stack].
Map<String, Object?> _document(List<String> stack) => {
  'version': 8,
  'sources': {
    'map': {
      'type': 'vector',
      'tiles': ['https://example.com/{z}/{x}/{y}.pbf'],
    },
  },
  'layers': [
    {
      'id': 'places',
      'type': 'symbol',
      'source': 'map',
      'source-layer': 'place',
      'layout': {'text-field': '{name}', 'text-font': stack},
    },
  ],
};

SymbolStyle _labels(MapStyle style) =>
    style.layers.whereType<SymbolStyle>().single;

void main() {
  group('styleFontFamily', () {
    test('leaves the face out of a font name', () {
      expect(styleFontFamily('Noto Sans Regular'), 'Noto Sans');
      expect(styleFontFamily('Noto Sans Bold'), 'Noto Sans');
      expect(styleFontFamily('Noto Sans Bold Italic'), 'Noto Sans');
      expect(styleFontFamily('Open Sans Semibold'), 'Open Sans');
      expect(styleFontFamily('Metropolis Extra Bold'), 'Metropolis');
      expect(styleFontFamily('Roboto Medium'), 'Roboto');
      expect(styleFontFamily('Arial Unicode MS Regular'), 'Arial Unicode MS');
      expect(styleFontFamily('  Lato   Light  '), 'Lato');
      expect(styleFontFamily('Inter Semi-Bold'), 'Inter');
    });

    test('keeps what belongs to the family', () {
      expect(
        styleFontFamily('Noto Sans Condensed Bold'),
        'Noto Sans Condensed',
      );
      expect(styleFontFamily('Inter'), 'Inter');
      // A name that is only a face is a family of that name.
      expect(styleFontFamily('Bold'), 'Bold');
      expect(styleFontFamily('Ultra'), 'Ultra');
      expect(styleFontFamily('Font Extra'), 'Font Extra');
    });
  });

  group('MapStyleJson fonts', () {
    const stack = ['Noto Sans Bold', 'Arial Unicode MS Regular'];

    test('without a map of fonts labels use the font of the platform', () {
      final labels = _labels(MapStyleJson.parse(_document(stack)));
      expect(labels.fontFamily, isNull);
      expect(labels.fontFamilyFallback, isNull);
      expect(labels.fontWeight, 700);
    });

    test('with an empty map the families of the style are used', () {
      final labels = _labels(
        MapStyleJson.parse(_document(stack), fonts: const {}),
      );
      expect(labels.fontFamily, 'Noto Sans');
      expect(labels.fontFamilyFallback, ['Arial Unicode MS']);
      expect(labels.fontWeight, 700);
    });

    test('a family or a full name is mapped to a font of the app', () {
      final byFamily = _labels(
        MapStyleJson.parse(
          _document(stack),
          fonts: const {'noto sans': 'Inter'},
        ),
      );
      expect(byFamily.fontFamily, 'Inter');
      expect(byFamily.fontFamilyFallback, ['Arial Unicode MS']);

      final byName = _labels(
        MapStyleJson.parse(
          _document(stack),
          fonts: const {
            'Noto Sans Bold': 'InterBold',
            'Noto Sans': 'Inter',
            'Arial Unicode MS': 'Inter',
          },
        ),
      );
      // The full name wins over the family.
      expect(byName.fontFamily, 'InterBold');
      expect(byName.fontFamilyFallback, ['Inter']);
    });

    test('fonts mapped to the same family are named once', () {
      final labels = _labels(
        MapStyleJson.parse(
          _document(stack),
          fonts: const {'Noto Sans': 'Inter', 'Arial Unicode MS': 'Inter'},
        ),
      );
      expect(labels.fontFamily, 'Inter');
      expect(labels.fontFamilyFallback, isNull);
    });

    test('a layer without fonts has none', () {
      final labels = _labels(
        MapStyleJson.parse(_document(const []), fonts: const {}),
      );
      expect(labels.fontFamily, isNull);
    });

    test('a spaced weight is read', () {
      final labels = _labels(
        MapStyleJson.parse(_document(const ['Metropolis Extra Bold'])),
      );
      expect(labels.fontWeight, 800);
    });
  });

  group('ready-made styles', () {
    test('take a font family and stay the same object', () {
      final plain = MapStyles.openFreeMap();
      final inter = MapStyles.openFreeMap(fontFamily: 'Inter');
      expect(plain.fontFamily, isNull);
      expect(inter.fontFamily, 'Inter');
      expect(
        identical(inter, MapStyles.openFreeMap(fontFamily: 'Inter')),
        isTrue,
      );
      expect(identical(plain, inter), isFalse);
      expect(MapStyles.osm(fontFamily: 'Inter').fontFamily, 'Inter');
      expect(MapStyles.cycling(fontFamily: 'Inter').fontFamily, 'Inter');
    });

    test('copyWith keeps and replaces the font', () {
      final style = MapStyles.openFreeMap(
        fontFamily: 'Inter',
      ).copyWith(fontFamilyFallback: const ['Noto Sans']);
      expect(style.fontFamily, 'Inter');
      expect(style.fontFamilyFallback, ['Noto Sans']);
      expect(style.copyWith(fontFamily: 'Lato').fontFamily, 'Lato');
    });
  });

  testWidgets('labels are drawn in the font of the style', (tester) async {
    // A real font from the Flutter SDK; the test font draws every letter as
    // a square, so text in a real font is much narrower.
    final flutter = Platform.environment['FLUTTER_ROOT'];
    final file = File(
      '$flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    );
    if (flutter == null || !file.existsSync()) {
      markTestSkipped('no Roboto in the Flutter SDK cache');
      return;
    }
    await tester.runAsync(() async {
      final bytes = await file.readAsBytes();
      await (FontLoader(
        'TestRoboto',
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();

      Future<double> widthWith({String? style, String? layer}) async {
        final atlas = await buildLabelAtlas(
          [
            LabelCandidate(
              text: 'Illinois',
              x: 0,
              z: 0,
              styleIndex: 0,
              rank: 1,
            ),
          ],
          MapStyle(
            source: const VectorTileSource.xyz('https://example.com/{z}'),
            fontFamily: style,
            layers: [
              SymbolStyle(
                id: 'places',
                sourceLayer: 'place',
                textProperties: const ['name'],
                size: const ZoomDouble(20),
                fontFamily: layer,
              ),
            ],
          ),
          14,
          pixelRatio: 1,
        );
        return atlas!.sprites.single.width;
      }

      final plain = await widthWith();
      final ofStyle = await widthWith(style: 'TestRoboto');
      final ofLayer = await widthWith(layer: 'TestRoboto');
      expect(ofStyle, lessThan(plain * 0.7));
      expect(ofLayer, closeTo(ofStyle, 0.01));
      // The font of the layer comes before that of the style.
      expect(
        await widthWith(style: 'NoSuchFont', layer: 'TestRoboto'),
        closeTo(ofStyle, 0.01),
      );
    });
  });
}
