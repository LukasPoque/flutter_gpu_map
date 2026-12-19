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
}
