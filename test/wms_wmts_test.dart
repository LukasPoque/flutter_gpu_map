import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The query parameters of [uri], with their names in upper case: OGC
/// services read names in any case.
Map<String, List<String>> _query(Uri uri) {
  final all = <String, List<String>>{};
  for (final MapEntry(:key, :value) in uri.queryParametersAll.entries) {
    all.putIfAbsent(key.toUpperCase(), () => []).addAll(value);
  }
  return all;
}

/// The value of parameter [name], which must be there once.
String _single(Uri uri, String name) {
  final values = _query(uri)[name] ?? const [];
  expect(values, hasLength(1), reason: '$name in $uri');
  return values.single;
}

/// The bounding box of the BBOX parameter.
List<double> _bbox(Uri uri) =>
    _single(uri, 'BBOX').split(',').map(double.parse).toList();

/// [latLng] in EPSG:3857 meters, from the formula of the projection rather
/// than from the package's tile math.
(double, double) _meters(LatLng latLng) {
  const radius = 6378137.0;
  final x = radius * latLng.longitude * math.pi / 180;
  final y =
      radius *
      math.log(math.tan(math.pi / 4 + latLng.latitude * math.pi / 360));
  return (x, y);
}

void main() {
  final fetcher = TileFetcher(
    client: MockClient((_) async => fail('no request expected')),
  );

  group('WMS', () {
    test('asks for one GetMap image per tile, in EPSG:3857', () async {
      const source = RasterTileSource.wms(
        'https://maps.example.com/wms',
        layers: ['roads', 'rivers'],
      );
      final resolved = await fetcher.resolve(source);
      final url = resolved.urlFor(const TileId(1, 0, 0));
      expect(url.scheme, 'https');
      expect(url.host, 'maps.example.com');
      expect(url.path, '/wms');
      expect(_single(url, 'SERVICE'), 'WMS');
      expect(_single(url, 'VERSION'), '1.3.0');
      expect(_single(url, 'REQUEST'), 'GetMap');
      expect(_single(url, 'LAYERS'), 'roads,rivers');
      expect(_single(url, 'STYLES'), '');
      expect(_single(url, 'FORMAT'), 'image/png');
      expect(_single(url, 'TRANSPARENT'), 'TRUE');
      expect(_single(url, 'CRS'), 'EPSG:3857');
      expect(_query(url), isNot(contains('SRS')));
      expect(_single(url, 'WIDTH'), '256');
      expect(_single(url, 'HEIGHT'), '256');
      // The north-west quarter of the world: x from the west edge to 0,
      // y from 0 to the north edge.
      expect(
        _single(url, 'BBOX'),
        '-20037508.342789244,0,0,20037508.342789244',
      );
      expect(resolved.minZoom, 0);
      expect(resolved.maxZoom, 19);
      expect(source.tileSize, 256);
    });

    test('the bounding box is the one of the tile', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wms('https://example.com/wms', layers: ['a']),
      );
      // Zoom 2, the third column from the west and the second row from the
      // north.
      expect(
        _single(resolved.urlFor(const TileId(2, 2, 1)), 'BBOX'),
        '0,0,10018754.171394622,10018754.171394622',
      );
      // The tile of zoom 10 that Berlin lies in holds Berlin.
      final (x, y) = _meters(const LatLng(52.52, 13.405));
      final box = _bbox(resolved.urlFor(const TileId(10, 550, 335)));
      expect(box[0], lessThan(x));
      expect(box[2], greaterThan(x));
      expect(box[1], lessThan(y));
      expect(box[3], greaterThan(y));
      // A tile of zoom 10 is 1/1024 of the world wide and high.
      const side = 2 * math.pi * 6378137 / 1024;
      expect(box[2] - box[0], closeTo(side, 1e-6));
      expect(box[3] - box[1], closeTo(side, 1e-6));
      // Neighbors share their edges exactly, with no gap between images.
      final east = _bbox(resolved.urlFor(const TileId(10, 551, 335)));
      final south = _bbox(resolved.urlFor(const TileId(10, 550, 336)));
      expect(east[0], box[2]);
      expect(south[3], box[1]);
    });

    test('version 1.1.1 names the projection with SRS', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wms(
          'https://example.com/wms',
          layers: ['a'],
          version: '1.1.1',
        ),
      );
      final url = resolved.urlFor(const TileId(1, 1, 1));
      expect(_single(url, 'VERSION'), '1.1.1');
      expect(_single(url, 'SRS'), 'EPSG:3857');
      expect(_query(url), isNot(contains('CRS')));
      // EPSG:3857 has its axes east, north in both versions.
      expect(
        _single(url, 'BBOX'),
        '0,-20037508.342789244,20037508.342789244,0',
      );
    });

    test('styles, format, transparency, size and more parameters', () async {
      const source = RasterTileSource.wms(
        'https://example.com/wms',
        layers: ['streets', 'labels'],
        styles: ['default', 'night'],
        format: 'image/jpeg',
        transparent: false,
        tileSize: 512,
        maxZoom: 21,
        parameters: {'TIME': '2024-05-01', 'dpi': '96', 'Crs': 'EPSG:900913'},
      );
      final resolved = await fetcher.resolve(source);
      final url = resolved.urlFor(const TileId(3, 4, 2));
      expect(_single(url, 'STYLES'), 'default,night');
      expect(_single(url, 'FORMAT'), 'image/jpeg');
      expect(_single(url, 'TRANSPARENT'), 'FALSE');
      expect(_single(url, 'WIDTH'), '512');
      expect(_single(url, 'HEIGHT'), '512');
      expect(_single(url, 'TIME'), '2024-05-01');
      expect(_single(url, 'DPI'), '96');
      // A parameter of the same name, in any case, replaces the one the
      // source sets itself.
      expect(_single(url, 'CRS'), 'EPSG:900913');
      expect(resolved.maxZoom, 21);
      expect(source.tileSize, 512);
    });

    test('the query of the address is kept, without what the source '
        'sets itself', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wms(
          'https://example.com/cgi-bin/mapserv?map=/srv/osm.map'
          '&service=WMS&REQUEST=GetCapabilities&key=SECRET&',
          layers: ['a'],
        ),
      );
      final url = resolved.urlFor(const TileId(0, 0, 0));
      expect(_single(url, 'MAP'), '/srv/osm.map');
      expect(_single(url, 'KEY'), 'SECRET');
      expect(_single(url, 'SERVICE'), 'WMS');
      expect(_single(url, 'REQUEST'), 'GetMap');
      expect('$url', isNot(contains('&&')));
      expect('$url', isNot(contains('?&')));

      final bare = await fetcher.resolve(
        const RasterTileSource.wms('https://example.com/wms?', layers: ['a']),
      );
      final plain = '${bare.urlFor(const TileId(0, 0, 0))}';
      expect(plain, startsWith('https://example.com/wms?SERVICE=WMS&'));
    });

    test('a parameter of the address whose name is not UTF-8 is kept as '
        'it is', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wms(
          'https://example.com/wms?%FF=1&map=a&service=WFS',
          layers: ['a'],
        ),
      );
      final url = '${resolved.urlFor(const TileId(0, 0, 0))}';
      expect(
        url,
        startsWith('https://example.com/wms?%FF=1&map=a&SERVICE=WMS&'),
      );
      expect(url, isNot(contains('WFS')));
    });

    test('names are encoded, and stay readable', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wms(
          'https://example.com/wms',
          layers: ['topp:states', 'a&b c'],
        ),
      );
      final url = resolved.urlFor(const TileId(0, 0, 0));
      expect(_single(url, 'LAYERS'), 'topp:states,a&b c');
      expect('$url', contains('LAYERS=topp:states,a%26b+c&'));
      expect('$url', contains('FORMAT=image/png&'));
    });

    test('sources compare by value and can be const', () {
      const a = RasterTileSource.wms('https://example.com/wms', layers: ['a']);
      const b = RasterTileSource.wms('https://example.com/wms', layers: ['a']);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(
          const RasterTileSource.wms('https://example.com/wms', layers: ['b']),
        ),
      );
      expect(
        a,
        isNot(
          const RasterTileSource.wms(
            'https://example.com/wms',
            layers: ['a'],
            version: '1.1.1',
          ),
        ),
      );
      expect(
        a,
        isNot(
          const RasterTileSource.wms(
            'https://example.com/wms',
            layers: ['a'],
            tileSize: 512,
          ),
        ),
      );
      expect(
        const RasterTileLayer(source: a),
        const RasterTileLayer(source: b),
      );
      // A broken escape in the address does not get in the way.
      RasterTileSource broken() =>
          RasterTileSource.wms('https://example.com/wms?%zz=1', layers: ['a']);
      expect(broken(), broken());
      expect(broken().urlTemplate, contains('?%zz=1&SERVICE=WMS&'));
    });

    test('copyWith keeps the requests', () async {
      const source = RasterTileSource.wms(
        'https://example.com/wms',
        layers: ['a'],
        attribution: '© Example',
      );
      final copy = source.copyWith(headers: {'User-Agent': 'app'});
      expect(copy.headers, {'User-Agent': 'app'});
      expect(copy.attribution, '© Example');
      expect(copy.tileSize, 256);
      const tile = TileId(12, 2200, 1343);
      expect(
        (await fetcher.resolve(copy)).urlFor(tile),
        (await fetcher.resolve(source)).urlFor(tile),
      );
    });
  });

  group('WMTS', () {
    const tile = TileId(14, 8802, 5373);

    test('a RESTful template names the tile by matrix, row and '
        'column', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://tiles.example.com/wmts/{Layer}/{Style}/{TileMatrixSet}/'
          '{TileMatrix}/{TileRow}/{TileCol}.jpg',
          layer: 'satellite',
          tileMatrixSet: 'g',
          maxZoom: 17,
        ),
      );
      expect(
        '${resolved.urlFor(tile)}',
        'https://tiles.example.com/wmts/satellite/default/g/14/5373/8802.jpg',
      );
      expect(resolved.maxZoom, 17);
    });

    test('a template with only some placeholders, in any case', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/1.0.0/roads/default/current/3857/'
          '{tilematrix}/{TILECOL}/{TileRow}.png?key=SECRET',
          layer: 'roads',
        ),
      );
      expect(
        '${resolved.urlFor(tile)}',
        'https://example.com/1.0.0/roads/default/current/3857/'
            '14/8802/5373.png?key=SECRET',
      );
    });

    test('a GetTile request (KVP) for an address without '
        'placeholders', () async {
      const source = RasterTileSource.wmts(
        'https://example.com/service/wmts',
        layer: 'ortho',
        style: 'normal',
        format: 'image/jpeg',
      );
      final url = (await fetcher.resolve(source)).urlFor(tile);
      expect(url.host, 'example.com');
      expect(url.path, '/service/wmts');
      expect(_single(url, 'SERVICE'), 'WMTS');
      expect(_single(url, 'REQUEST'), 'GetTile');
      expect(_single(url, 'VERSION'), '1.0.0');
      expect(_single(url, 'LAYER'), 'ortho');
      expect(_single(url, 'STYLE'), 'normal');
      expect(_single(url, 'FORMAT'), 'image/jpeg');
      expect(_single(url, 'TILEMATRIXSET'), 'GoogleMapsCompatible');
      expect(_single(url, 'TILEMATRIX'), '14');
      expect(_single(url, 'TILEROW'), '5373');
      expect(_single(url, 'TILECOL'), '8802');
    });

    test('defaults: the style "default" and PNG images', () async {
      final url = (await fetcher.resolve(
        const RasterTileSource.wmts('https://example.com/wmts', layer: 'a'),
      )).urlFor(const TileId(0, 0, 0));
      expect(_single(url, 'STYLE'), 'default');
      expect(_single(url, 'FORMAT'), 'image/png');
      expect(_single(url, 'TILEMATRIX'), '0');
    });

    test('tile matrix names with a prefix', () async {
      final rest = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/wmts/{TileMatrixSet}/{TileMatrix}/'
          '{TileRow}/{TileCol}.png',
          layer: 'a',
          tileMatrixSet: 'EPSG:3857',
          tileMatrix: 'EPSG:3857:{z}',
        ),
      );
      expect(
        '${rest.urlFor(tile)}',
        'https://example.com/wmts/EPSG:3857/EPSG:3857:14/5373/8802.png',
      );
      final kvp = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/wmts?',
          layer: 'a',
          tileMatrixSet: 'EPSG:3857',
          tileMatrix: 'EPSG:3857:{z}',
        ),
      );
      final url = kvp.urlFor(tile);
      expect(_single(url, 'TILEMATRIXSET'), 'EPSG:3857');
      expect(_single(url, 'TILEMATRIX'), 'EPSG:3857:14');
    });

    test('more parameters and the query of the address', () async {
      final kvp = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/wmts?request=GetCapabilities&token=SECRET',
          layer: 'a',
          parameters: {'Time': '2020'},
        ),
      );
      final url = kvp.urlFor(tile);
      expect(_single(url, 'REQUEST'), 'GetTile');
      expect(_single(url, 'TOKEN'), 'SECRET');
      expect(_single(url, 'TIME'), '2020');

      final rest = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/{TileMatrix}/{TileRow}/{TileCol}.png?key=SECRET',
          layer: 'a',
          parameters: {'time': '2020'},
        ),
      );
      expect(
        '${rest.urlFor(tile)}',
        'https://example.com/14/5373/8802.png?key=SECRET&time=2020',
      );
    });

    test('a RESTful template takes dimensions from the parameters', () async {
      final rest = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/wmts/{Layer}/{Style}/{Time}/{TileMatrixSet}/'
          '{TileMatrix}/{TileRow}/{TileCol}.png?key=SECRET',
          layer: 'clouds',
          tileMatrixSet: 'g',
          parameters: {
            'TIME': '2026-12-19T06:00:00Z',
            'elevation': '500',
            'Style': 'not here',
          },
        ),
      );
      expect(
        '${rest.urlFor(tile)}',
        'https://example.com/wmts/clouds/default/2026-12-19T06:00:00Z/g/14/'
            '5373/8802.png?key=SECRET&elevation=500&Style=not+here',
      );
      // Values are written for a path: a slash or a space does not change
      // its shape.
      final ranged = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://example.com/wmts/{time}/{TileMatrix}/{TileRow}/'
          '{TileCol}.png',
          layer: 'a',
          parameters: {'Time': '2026-01-01/2026-02-01 {z}'},
        ),
      );
      final url = ranged.urlFor(tile);
      expect(url.pathSegments[1], '2026-01-01/2026-02-01 {z}');
      expect(url.pathSegments, hasLength(5));
      expect(url.hasQuery, isFalse);
    });

    test('sources compare by value and can be const', () {
      const a = RasterTileSource.wmts('https://example.com/wmts', layer: 'a');
      const b = RasterTileSource.wmts('https://example.com/wmts', layer: 'a');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(
          const RasterTileSource.wmts(
            'https://example.com/wmts',
            layer: 'a',
            tileMatrix: 'EPSG:3857:{z}',
          ),
        ),
      );
      expect(
        a,
        isNot(
          const RasterTileSource.wms('https://example.com/wmts', layers: ['a']),
        ),
      );
    });
  });

  group('{bbox-epsg-3857} in any tile address', () {
    test('a template of its own', () async {
      final resolved = await fetcher.resolve(
        const RasterTileSource.xyz(
          'https://example.com/wms?bbox={bbox-epsg-3857}&width=256',
        ),
      );
      expect(
        '${resolved.urlFor(const TileId(1, 1, 0))}',
        'https://example.com/wms?bbox=0,0,20037508.342789244,'
            '20037508.342789244&width=256',
      );
    });

    test('a raster source of a style document', () async {
      final warnings = <String>[];
      final document = MapStyleJson.parseDocument({
        'version': 8,
        'sources': {
          'wms': {
            'type': 'raster',
            'tiles': [
              'https://example.com/wms?bbox={bbox-epsg-3857}'
                  '&format=image/png&service=WMS&version=1.1.1'
                  '&request=GetMap&srs=EPSG:3857&transparent=true'
                  '&width=256&height=256&layers=water',
            ],
            'tileSize': 256,
          },
        },
        'layers': [
          {'id': 'water', 'type': 'raster', 'source': 'wms'},
        ],
      }, onWarning: warnings.add);
      expect(warnings, isEmpty);
      final layer = document.layers.single as RasterTileLayer;
      final url = (await fetcher.resolve(
        layer.source,
      )).urlFor(const TileId(1, 0, 1));
      expect(
        _single(url, 'BBOX'),
        '-20037508.342789244,-20037508.342789244,0,0',
      );
    });
  });

  group('errors', () {
    test('an error names the address without its query', () async {
      final failing = TileFetcher(
        client: MockClient((_) async => http.Response('', 500)),
      );
      final source = await failing.resolve(
        const RasterTileSource.wms(
          'https://example.com/wms?key=SECRET',
          layers: ['a'],
        ),
      );
      final error = await failing
          .fetch(source, const TileId(1, 0, 0))
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<TileFetchException>());
      expect('$error', contains('HTTP 500'));
      expect('$error', contains('https://example.com/wms'));
      expect('$error', isNot(contains('SECRET')));
      expect('$error', isNot(contains('BBOX')));
    });

    test('a failed connection says so without the key', () async {
      final offline = TileFetcher(
        client: MockClient(
          (request) async =>
              throw http.ClientException('no connection', request.url),
        ),
      );
      final source = await offline.resolve(
        const RasterTileSource.wmts(
          'https://user:password@example.com/{TileMatrix}/{TileRow}/'
          '{TileCol}.png?apikey=SECRET',
          layer: 'a',
        ),
      );
      final error = await offline
          .fetch(source, const TileId(1, 0, 0))
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<TileFetchException>());
      expect('$error', contains('no connection'));
      expect('$error', contains('https://example.com/1/0/0.png'));
      expect('$error', isNot(contains('SECRET')));
      expect('$error', isNot(contains('password')));
    });

    test('an error report instead of an image is an error', () async {
      final reporting = TileFetcher(
        client: MockClient(
          (_) async => http.Response(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<ServiceExceptionReport version="1.3.0" '
            'xmlns="http://www.opengis.net/ogc">\n'
            '  <ServiceException code="LayerNotDefined">'
            'Could not find layer secret-layer</ServiceException>\n'
            '</ServiceExceptionReport>',
            200,
            headers: {'content-type': 'application/vnd.ogc.se_xml'},
          ),
        ),
      );
      final source = await reporting.resolve(
        const RasterTileSource.wms(
          'https://example.com/wms?key=SECRET',
          layers: ['secret-layer'],
        ),
      );
      final error = await reporting
          .fetch(source, const TileId(1, 0, 0))
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<TileFetchException>());
      expect('$error', contains('LayerNotDefined'));
      expect('$error', isNot(contains('SECRET')));
    });

    test('an error report after a byte order mark', () async {
      final reporting = TileFetcher(
        client: MockClient(
          (_) async => http.Response.bytes([
            0xEF, 0xBB, 0xBF, //
            ...utf8.encode(
              '<ServiceExceptionReport><ServiceException '
              'code="InvalidFormat"/></ServiceExceptionReport>',
            ),
          ], 200),
        ),
      );
      final source = await reporting.resolve(
        const RasterTileSource.wms('https://example.com/wms', layers: ['a']),
      );
      await expectLater(
        reporting.fetch(source, const TileId(1, 0, 0)),
        throwsA(
          isA<TileFetchException>().having(
            (e) => '$e',
            'text',
            contains('InvalidFormat'),
          ),
        ),
      );
    });

    test('a page of text instead of an image is an error', () async {
      final reporting = TileFetcher(
        client: MockClient(
          (_) async => http.Response(
            '\n  <!DOCTYPE html><html><body>Too many requests</body></html>',
            200,
          ),
        ),
      );
      final source = await reporting.resolve(
        const RasterTileSource.xyz('https://example.com/{z}/{x}/{y}.png'),
      );
      await expectLater(
        reporting.fetch(source, const TileId(1, 0, 0)),
        throwsA(isA<TileFetchException>()),
      );
    });

    test('a tile outside the tile matrix is no tile, not an error', () async {
      final limited = TileFetcher(
        client: MockClient(
          (_) async => http.Response(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<ows:ExceptionReport xmlns:ows="http://www.opengis.net/ows/1.1" '
            'version="1.1.0">\n'
            '  <ows:Exception exceptionCode="TileOutOfRange" '
            'locator="TILEROW">\n'
            '    <ows:ExceptionText>Row 9 is out of range</ows:ExceptionText>\n'
            '  </ows:Exception>\n'
            '</ows:ExceptionReport>',
            400,
          ),
        ),
      );
      final source = await limited.resolve(
        const RasterTileSource.wmts('https://example.com/wmts', layer: 'a'),
      );
      expect(await limited.fetch(source, const TileId(3, 1, 7)), isNull);
    });

    test('other error reports with a status name their code', () async {
      final reporting = TileFetcher(
        client: MockClient(
          (_) async => http.Response(
            '<ows:ExceptionReport xmlns:ows="http://www.opengis.net/ows/1.1">'
            '<ows:Exception exceptionCode="InvalidParameterValue" '
            'locator="LAYER"/></ows:ExceptionReport>',
            400,
          ),
        ),
      );
      final source = await reporting.resolve(
        const RasterTileSource.wmts('https://example.com/wmts', layer: 'a'),
      );
      final error = await reporting
          .fetch(source, const TileId(3, 1, 7))
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect('$error', contains('HTTP 400'));
      expect('$error', contains('InvalidParameterValue'));
    });
  });
}
