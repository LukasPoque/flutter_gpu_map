import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';

void main() {
  test('a TileJSON source is resolved from its document', () async {
    final fetcher = TileFetcher(
      client: MockClient((request) async {
        expect('${request.url}', 'https://tiles.example.com/planet');
        expect(request.headers['x-key'], 'secret');
        return http.Response(
          jsonEncode({
            'tiles': ['https://tiles.example.com/v1/{z}/{x}/{y}.pbf'],
            'minzoom': 0,
            'maxzoom': 14,
            'attribution':
                '<a href="https://www.openstreetmap.org/copyright">'
                '&copy; OpenStreetMap contributors</a>',
          }),
          200,
        );
      }),
    );
    final source = await fetcher.resolve(
      const VectorTileSource.tileJson(
        'https://tiles.example.com/planet',
        headers: {'x-key': 'secret'},
      ),
    );
    expect(source.maxZoom, 14);
    expect(source.attribution, '© OpenStreetMap contributors');
    expect(
      '${source.urlFor(const TileId(14, 8802, 5373))}',
      'https://tiles.example.com/v1/14/8802/5373.pbf',
    );
  });

  test('a URL template needs no request', () async {
    final fetcher = TileFetcher(
      client: MockClient((_) async => fail('no request expected')),
    );
    final source = await fetcher.resolve(
      const VectorTileSource.xyz(
        'https://example.com/{z}/{x}/{y}.mvt',
        maxZoom: 12,
        attribution: 'Example',
      ),
    );
    expect(source.maxZoom, 12);
    expect(source.attribution, 'Example');
    expect(
      '${source.urlFor(const TileId(3, 4, 2))}',
      'https://example.com/3/4/2.mvt',
    );
  });

  test('tiles: data, missing tiles, gzip and errors', () async {
    final plain = Uint8List.fromList([0x1a, 0x02, 0x08, 0x01]);
    final fetcher = TileFetcher(
      client: MockClient((request) async {
        return switch (request.url.pathSegments.last) {
          '0.mvt' => http.Response.bytes(plain, 200),
          '1.mvt' => http.Response('', 404),
          '2.mvt' => http.Response('', 204),
          '3.mvt' => http.Response.bytes(gzip.encode(plain), 200),
          _ => http.Response('nope', 500),
        };
      }),
    );
    final source = await fetcher.resolve(
      const VectorTileSource.xyz('https://example.com/{z}/{x}/{y}.mvt'),
    );
    expect(await fetcher.fetch(source, const TileId(1, 0, 0)), plain);
    expect(await fetcher.fetch(source, const TileId(1, 0, 1)), isNull);
    expect(await fetcher.fetch(source, const TileId(2, 0, 2)), isNull);
    expect(await fetcher.fetch(source, const TileId(2, 0, 3)), plain);
    await expectLater(
      fetcher.fetch(source, const TileId(3, 0, 4)),
      throwsA(isA<TileFetchException>()),
    );
  });

  test('errors do not show the key of the address', () async {
    final fetcher = TileFetcher(
      client: MockClient((_) async => http.Response('', 403)),
    );
    final source = await fetcher.resolve(
      RasterSources.thunderforest(apiKey: 'SECRET'),
    );
    final error = await fetcher
        .fetch(source, const TileId(3, 4, 2))
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(error, isA<TileFetchException>());
    expect('$error', contains('HTTP 403'));
    expect('$error', contains('tile.thunderforest.com/cycle/3/4/2.png'));
    expect('$error', isNot(contains('SECRET')));

    // The same when there is no connection.
    final offline = TileFetcher(
      client: MockClient(
        (request) async =>
            throw http.ClientException('no connection', request.url),
      ),
    );
    final failed = await offline
        .fetch(source, const TileId(3, 4, 2))
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect('$failed', contains('no connection'));
    expect('$failed', isNot(contains('SECRET')));
  });

  group('tiles that a function reads', () {
    // What a reader of an MBTiles file gives back: vector tiles gzipped.
    final plain = Uint8List.fromList([0x1a, 0x02, 0x08, 0x01]);
    Future<Uint8List?> read(TileId tile) async => switch (tile) {
      TileId(z: 1) => Uint8List.fromList(gzip.encode(plain)),
      TileId(z: 2) => plain,
      _ => null,
    };

    test('vector tiles are unpacked when they are gzipped', () async {
      final fetcher = TileFetcher(
        client: MockClient((_) async => fail('no request expected')),
      );
      final source = await fetcher.resolve(
        VectorTileSource.memory(read, maxZoom: 2, attribution: '<b>Own</b>'),
      );
      expect(source.maxZoom, 2);
      expect(source.attribution, 'Own');
      expect(await fetcher.fetch(source, const TileId(1, 0, 0)), plain);
      expect(await fetcher.fetch(source, const TileId(2, 0, 0)), plain);
      expect(await fetcher.fetch(source, const TileId(3, 0, 0)), isNull);
    });

    test('image tiles too, and copies keep the function', () async {
      final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
      Future<Uint8List?> images(TileId tile) async => png;
      final source = RasterTileSource.memory(
        images,
        minZoom: 1,
        maxZoom: 9,
        tileSize: 512,
        attribution: 'Own',
      );
      expect(source.provider, images);
      expect(source.tileSize, 512);
      expect(
        source,
        RasterTileSource.memory(
          images,
          minZoom: 1,
          maxZoom: 9,
          tileSize: 512,
          attribution: 'Own',
        ),
      );
      expect(source, isNot(RasterTileSource.memory(images, maxZoom: 9)));
      final copy = source.copyWith(maxZoom: 8);
      expect(copy.provider, images);
      expect(copy.maxZoom, 8);
      expect(copy.tileSize, 512);

      final fetcher = TileFetcher(
        client: MockClient((_) async => fail('no request expected')),
      );
      final resolved = await fetcher.resolve(copy);
      expect((resolved.minZoom, resolved.maxZoom), (1, 8));
      expect(await fetcher.fetch(resolved, const TileId(3, 1, 1)), png);
    });
  });

  test('a failed request does not show the key', () {
    final error = TileFetchException(
      Uri.parse('https://tiles.example.com/planet?key=SECRET&lang=de'),
      'HTTP 403',
    );
    expect(error.toString(), isNot(contains('SECRET')));
    expect(error.toString(), contains('https://tiles.example.com/planet'));
  });

  test('ready-made styles are memoized', () {
    expect(identical(MapStyles.openFreeMap(), MapStyles.openFreeMap()), isTrue);
    expect(
      identical(
        MapStyles.openFreeMap(theme: MapTheme.dark),
        MapStyles.openFreeMap(),
      ),
      isFalse,
    );
    expect(
      identical(
        MapStyles.osm(theme: MapTheme.light.copyWith()),
        MapStyles.osm(),
      ),
      isTrue,
      reason: 'equal themes give the same style',
    );
    final flat = MapStyles.openFreeMap(buildings3d: false);
    expect(flat.layers.whereType<ExtrusionStyle>(), isEmpty);
    expect(
      MapStyles.openFreeMap().layers.whereType<ExtrusionStyle>(),
      isNotEmpty,
    );
  });

  test('a TileJSON that counts rows from the south', () async {
    Future<Uri> asked(String scheme, String template) async {
      final urls = <Uri>[];
      final fetcher = TileFetcher(
        client: MockClient((request) async {
          urls.add(request.url);
          return request.url.path.endsWith('planet.json')
              ? http.Response(
                  jsonEncode({
                    'scheme': ?(scheme.isEmpty ? null : scheme),
                    'tiles': [template],
                  }),
                  200,
                )
              : http.Response('', 404);
        }),
      );
      final source = await fetcher.resolve(
        const VectorTileSource.tileJson('https://example.com/planet.json'),
      );
      await fetcher.fetch(source, const TileId(2, 1, 0));
      return urls.last;
    }

    const template = 'https://example.com/{z}/{x}/{y}.pbf';
    expect((await asked('tms', template)).path, '/2/1/3.pbf');
    expect((await asked('xyz', template)).path, '/2/1/0.pbf');
    expect((await asked('', template)).path, '/2/1/0.pbf');
    // Relative, and with the row turned around by the template already.
    expect((await asked('tms', 't/{z}/{x}/{y}.pbf')).path, '/t/2/1/3.pbf');
    expect((await asked('tms', 't/{z}/{x}/{-y}.pbf')).path, '/t/2/1/3.pbf');
  });
}
