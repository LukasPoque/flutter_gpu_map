import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _fill(String id, String source, {String color = '#fff'}) =>
    {
      'id': id,
      'type': 'fill',
      'source': source,
      'source-layer': 'water',
      'paint': {'fill-color': color},
    };

const _sources = <String, Object?>{
  'streets': {
    'type': 'vector',
    'tiles': ['https://example.com/streets/{z}/{x}/{y}.pbf'],
    'maxzoom': 14,
  },
  'transit': {'type': 'vector', 'url': 'https://example.com/transit.json'},
  'satellite': {
    'type': 'raster',
    'tiles': ['https://example.com/sat/{z}/{x}/{y}.jpg'],
    'maxzoom': 18,
    'attribution': '© Imagery',
  },
  'old': {
    'type': 'raster',
    'tiles': ['tiles/{z}/{x}/{y}.png'],
    'tileSize': 256,
    'scheme': 'tms',
  },
  'described': {'type': 'raster', 'url': 'https://example.com/raster.json'},
  'heights': {
    'type': 'raster-dem',
    'tiles': ['https://example.com/dem/{z}/{x}/{y}.png'],
    'encoding': 'terrarium',
    'maxzoom': 11,
  },
  'mapbox-heights': {
    'type': 'raster-dem',
    'url': 'https://example.com/dem.json',
  },
};

MapStyleDocument _read(
  List<Map<String, Object?>> layers, {
  Map<String, Object?> more = const {},
  List<String>? warnings,
}) => MapStyleJson.parseDocument(
  {
    'version': 8,
    'name': 'Test',
    'sources': _sources,
    'layers': layers,
    ...more,
  },
  baseUri: Uri.parse('https://styles.example.com/test/style.json'),
  onWarning: warnings?.add,
);

void main() {
  test('layers of every kind become map layers in drawing order', () {
    final warnings = <String>[];
    final document = _read([
      {
        'id': 'background',
        'type': 'background',
        'paint': {'background-color': '#102030'},
      },
      {
        'id': 'imagery',
        'type': 'raster',
        'source': 'satellite',
        'paint': {'raster-opacity': 0.8},
      },
      {'id': 'relief', 'type': 'hillshade', 'source': 'heights'},
      _fill('water', 'streets'),
      _fill('more-water', 'streets'),
      _fill('lines', 'transit'),
    ], warnings: warnings);

    expect(warnings, isEmpty);
    expect(document.name, 'Test');
    expect(document.background.toARGB32(), 0xFF102030);
    expect(document.layers, hasLength(4));

    final raster = document.layers[0] as RasterTileLayer;
    expect(
      raster.source.urlTemplate,
      'https://example.com/sat/{z}/{x}/{y}.jpg',
    );
    expect(raster.source.maxZoom, 18);
    expect(raster.source.attribution, '© Imagery');
    // The format's tile size, unless the source says another.
    expect(raster.source.tileSize, 512);
    expect(raster.opacity, 0.8);

    final hillshade = document.layers[1] as HillshadeLayer;
    expect(hillshade.source.encoding, ElevationEncoding.terrarium);
    expect(hillshade.source.maxZoom, 11);
    expect(
      hillshade.source.urlTemplate,
      'https://example.com/dem/{z}/{x}/{y}.png',
    );

    final streets = (document.layers[2] as VectorTileLayer).style!;
    expect(streets.layers.map((l) => l.id), ['water', 'more-water']);
    expect(
      streets.source.urlTemplate,
      'https://example.com/streets/{z}/{x}/{y}.pbf',
    );
    expect(streets.background.toARGB32(), 0xFF102030);

    final transit = (document.layers[3] as VectorTileLayer).style!;
    expect(transit.layers.single.id, 'lines');
    expect(transit.source.tileJsonUrl, 'https://example.com/transit.json');
  });

  test('raster sources: old tile rows, relative addresses, TileJSON', () {
    final document = _read([
      {'id': 'a', 'type': 'raster', 'source': 'old'},
      {'id': 'b', 'type': 'raster', 'source': 'described'},
    ]);
    final old = (document.layers[0] as RasterTileLayer).source;
    expect(
      old.urlTemplate,
      'https://styles.example.com/test/tiles/{z}/{x}/{-y}.png',
    );
    expect(old.tileSize, 256);
    final described = (document.layers[1] as RasterTileLayer).source;
    expect(described.tileJsonUrl, 'https://example.com/raster.json');
    expect((document.layers[1] as RasterTileLayer).opacity, 1);
  });

  test('hillshade takes its colors, strength and light from the style', () {
    final document = _read([
      {
        'id': 'relief',
        'type': 'hillshade',
        'source': 'mapbox-heights',
        'paint': {
          'hillshade-shadow-color': '#204060',
          'hillshade-highlight-color': '#ffeedd',
          'hillshade-exaggeration': 1,
          'hillshade-illumination-direction': 290,
        },
      },
    ]);
    final hillshade = document.layers.single as HillshadeLayer;
    expect(hillshade.source.encoding, ElevationEncoding.mapbox);
    expect(hillshade.source.tileJsonUrl, 'https://example.com/dem.json');
    expect(hillshade.shadowColor.toARGB32() & 0xFFFFFF, 0x204060);
    expect(hillshade.highlightColor.toARGB32() & 0xFFFFFF, 0xFFEEDD);
    expect(hillshade.shadowColor.a, 1);
    expect(hillshade.highlightColor.a, closeTo(0.7, 1e-6));
    expect(hillshade.lightDirection, 290);

    // Without paint: the strength of the format, which is our default look.
    final plain =
        _read([
              {'id': 'relief', 'type': 'hillshade', 'source': 'heights'},
            ]).layers.single
            as HillshadeLayer;
    expect(plain.shadowColor.a, closeTo(0.55, 1e-6));
    expect(plain.highlightColor.a, closeTo(0.35, 1e-6));
    expect(plain.lightDirection, 335);
  });

  test('a source drawn in two goes becomes two layers, with a warning', () {
    final warnings = <String>[];
    final document = _read([
      _fill('below', 'streets'),
      {'id': 'imagery', 'type': 'raster', 'source': 'satellite'},
      _fill('above', 'streets'),
    ], warnings: warnings);
    expect(document.layers.map((l) => l.runtimeType), [
      VectorTileLayer,
      RasterTileLayer,
      VectorTileLayer,
    ]);
    expect(
      (document.layers[0] as VectorTileLayer).style!.layers.single.id,
      'below',
    );
    expect(
      (document.layers[2] as VectorTileLayer).style!.layers.single.id,
      'above',
    );
    expect(warnings.single, contains('several goes'));
  });

  test('terrain, sky and camera of the style', () {
    final document = _read(
      [_fill('water', 'streets')],
      more: {
        'terrain': {'source': 'heights', 'exaggeration': 1.5},
        'sky': {'sky-color': '#113355', 'horizon-color': '#ddeeff'},
        'center': [11.4, 47.27],
        'zoom': 9.5,
        'bearing': 30,
        'pitch': 50,
      },
    );
    expect(document.terrain!.exaggeration, 1.5);
    expect(document.terrain!.source.encoding, ElevationEncoding.terrarium);
    expect(document.sky!.zenithColor!.toARGB32(), 0xFF113355);
    expect(document.sky!.horizonColor!.toARGB32(), 0xFFDDEEFF);
    expect(document.camera!.center, const LatLng(47.27, 11.4));
    expect(document.camera!.zoom, 9.5);
    expect(document.camera!.bearing, 30);
    expect(document.camera!.pitch, 50);
  });

  test('a style that says nothing about them has none', () {
    final document = _read([_fill('water', 'streets')]);
    expect(document.terrain, isNull);
    expect(document.sky, isNull);
    expect(document.camera, isNull);
    expect(document.background, const Color(0xFFF2EFE9));
  });

  test('a style of image tiles only needs no vector source', () {
    final document = _read([
      {'id': 'imagery', 'type': 'raster', 'source': 'satellite'},
    ]);
    expect(document.layers.single, isA<RasterTileLayer>());
  });

  test('what cannot be drawn is left out and reported', () {
    final warnings = <String>[];
    final document = _read(
      [
        {
          'id': 'hidden',
          'type': 'raster',
          'source': 'satellite',
          'layout': {'visibility': 'none'},
        },
        {'id': 'sky-layer', 'type': 'sky'},
        {'id': 'no-source', 'type': 'raster', 'source': 'nowhere'},
        {'id': 'wrong-kind', 'type': 'raster', 'source': 'streets'},
        {'id': 'wrong-dem', 'type': 'hillshade', 'source': 'satellite'},
        _fill('on-raster', 'satellite'),
        _fill('water', 'streets'),
      ],
      more: {
        'terrain': {'source': 'satellite'},
      },
      warnings: warnings,
    );
    expect(document.layers.single, isA<VectorTileLayer>());
    expect(document.terrain, isNull);
    expect(warnings, hasLength(6));
    expect(warnings.join('\n'), isNot(contains('hidden')));
    expect(warnings.join('\n'), contains('"sky"'));
    expect(warnings.join('\n'), contains('The terrain is not drawn'));
  });

  test('heights in an unknown encoding are not drawn', () {
    final warnings = <String>[];
    final document = MapStyleJson.parseDocument({
      'version': 8,
      'sources': {
        'dem': {
          'type': 'raster-dem',
          'tiles': ['https://example.com/{z}/{x}/{y}.png'],
          'encoding': 'custom',
        },
      },
      'layers': [
        {'id': 'relief', 'type': 'hillshade', 'source': 'dem'},
      ],
    }, onWarning: warnings.add);
    expect(document.layers, isEmpty);
    expect(warnings.single, contains('custom'));
  });
}
