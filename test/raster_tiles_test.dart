import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/camera/map_viewport.dart';
import 'package:flutter_gpu_map/src/render/raster_tile_renderer.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const berlin = LatLng(52.52, 13.405);
  const size = Size(800, 600);

  group('tile URLs', () {
    final fetcher = TileFetcher(
      client: MockClient((_) async => fail('no request expected')),
    );

    test('subdomains are spread over tiles and stay stable per tile', () async {
      final source = await fetcher.resolve(RasterSources.openTopoMap);
      final hosts = <String>{};
      for (var x = 0; x < 6; x++) {
        final url = source.urlFor(TileId(10, x, 3));
        expect(url, source.urlFor(TileId(10, x, 3)));
        expect(url.path, '/10/$x/3.png');
        hosts.add(url.host);
      }
      expect(hosts, {
        'a.tile.opentopomap.org',
        'b.tile.opentopomap.org',
        'c.tile.opentopomap.org',
      });
    });

    test('{r} asks for double resolution only on dense screens', () async {
      final source = await fetcher.resolve(
        RasterSources.thunderforest(apiKey: 'k&y'),
      );
      const tile = TileId(5, 17, 10);
      expect(
        '${source.urlFor(tile)}',
        endsWith('.tile.thunderforest.com/cycle/5/17/10.png?apikey=k%26y'),
      );
      expect(
        '${source.urlFor(tile, highDpi: true)}',
        endsWith('.tile.thunderforest.com/cycle/5/17/10@2x.png?apikey=k%26y'),
      );
    });

    test('{-y} counts rows from the south', () async {
      final source = await fetcher.resolve(
        const RasterTileSource.xyz('https://example.com/{z}/{x}/{-y}.png'),
      );
      expect(
        '${source.urlFor(const TileId(3, 1, 0))}',
        'https://example.com/3/1/7.png',
      );
      expect(
        '${source.urlFor(const TileId(3, 1, 7))}',
        'https://example.com/3/1/0.png',
      );
    });

    test('a source without subdomains keeps a literal {s}', () async {
      final source = await fetcher.resolve(
        const RasterTileSource.xyz('https://example.com/{s}/{z}/{x}/{y}.png'),
      );
      expect(
        Uri.decodeFull('${source.urlFor(const TileId(1, 0, 0))}'),
        'https://example.com/{s}/1/0/0.png',
      );
    });
  });

  group('requests', () {
    test('send a User-Agent unless the source brings its own', () async {
      final seen = <String?>[];
      final fetcher = TileFetcher(
        client: MockClient((request) async {
          seen.add(request.headers['User-Agent']);
          return http.Response('', 404);
        }),
      );
      final plain = await fetcher.resolve(RasterSources.osm);
      await fetcher.fetch(plain, const TileId(0, 0, 0));
      final named = await fetcher.resolve(
        RasterSources.osm.copyWith(headers: {'user-agent': 'com.example.app'}),
      );
      expect(named.headers['user-agent'], 'com.example.app');
      expect(named.headers.containsKey('User-Agent'), isFalse);
      expect(seen, [TileFetcher.defaultUserAgent]);
    });

    test('a raster TileJSON keeps the source zoom range as fallback', () async {
      final fetcher = TileFetcher(
        client: MockClient(
          (_) async => http.Response(
            '{"tiles": ["https://example.com/{z}/{x}/{y}.png"]}',
            200,
          ),
        ),
      );
      final source = await fetcher.resolve(
        const RasterTileSource.tileJson('https://example.com/tiles.json'),
      );
      expect(source.minZoom, 0);
      expect(source.maxZoom, 19);
    });
  });

  group('sources', () {
    test('compare by value and by kind', () {
      expect(
        RasterSources.waymarkedTrails(TrailKind.hiking),
        RasterSources.waymarkedTrails(TrailKind.hiking),
      );
      expect(
        RasterSources.waymarkedTrails(TrailKind.hiking),
        isNot(RasterSources.waymarkedTrails(TrailKind.cycling)),
      );
      const url = 'https://example.com/{z}/{x}/{y}';
      expect(
        const RasterTileSource.xyz(url, maxZoom: 14),
        isNot(const VectorTileSource.xyz(url)),
      );
      expect(
        const RasterTileSource.xyz(url, tileSize: 512),
        isNot(const RasterTileSource.xyz(url)),
      );
    });

    test('copyWith adds headers and keeps the rest', () {
      final source = RasterSources.openTopoMap.copyWith(
        headers: {'User-Agent': 'app'},
      );
      expect(source.headers, {'User-Agent': 'app'});
      expect(source.urlTemplate, RasterSources.openTopoMap.urlTemplate);
      expect(source.subdomains, ['a', 'b', 'c']);
      expect(source.maxZoom, 17);
      expect(source.tileSize, 256);
      expect(source.attribution, contains('OpenTopoMap'));
      expect(source, isNot(RasterSources.openTopoMap));
    });
  });

  group('raster tile cover', () {
    test('256 pixel tiles come from one zoom level deeper', () {
      expect(rasterZoomOffset(512), 0.5);
      expect(rasterZoomOffset(256), 1.5);

      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14.2),
        size,
      );
      final tiles = viewport.coverTiles(
        minZoom: 0,
        maxZoom: 19,
        maxTiles: 192,
        zoomOffset: rasterZoomOffset(256),
      );
      expect(tiles.every((t) => t.id.z == 15), isTrue);
      expect(tiles.first.id, TileId.fromLatLng(berlin, 15));
      expect(tiles.toSet().length, tiles.length);
    });

    test('the level switches halfway between two zooms', () {
      List<CoveredTile> at(double zoom) =>
          MapViewport(MapCamera(center: berlin, zoom: zoom), size).coverTiles(
            minZoom: 0,
            maxZoom: 19,
            maxTiles: 192,
            zoomOffset: rasterZoomOffset(256),
          );
      expect(at(14.49).first.id.z, 15);
      expect(at(14.5).first.id.z, 16);
      // At most a few dozen tiles, even at the smallest scale.
      expect(at(14.5).length, lessThan(60));
    });

    test('the cover stops at the deepest zoom of the source', () {
      final tiles = MapViewport(
        const MapCamera(center: berlin, zoom: 19),
        size,
      ).coverTiles(minZoom: 0, maxZoom: 17, zoomOffset: rasterZoomOffset(256));
      expect(tiles.every((t) => t.id.z == 17), isTrue);
    });

    test('the default offset leaves the vector cover unchanged', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 14.9),
        size,
      );
      expect(
        viewport.coverTiles(minZoom: 0, maxZoom: 14),
        viewport.coverTiles(minZoom: 0, maxZoom: 14, zoomOffset: 0),
      );
      expect(viewport.coverTiles(minZoom: 0, maxZoom: 20).first.id.z, 14);
    });
  });

  group('stand-in images', () {
    test('a tile shows all of its own image', () {
      const id = TileId(12, 2200, 1343);
      expect(rasterUvRect(id, id), (u: 0.0, v: 0.0, w: 1.0, h: 1.0));
    });

    test('a child shows its quarter of the parent image', () {
      const parent = TileId(3, 4, 2);
      final [nw, ne, sw, se] = parent.children;
      expect(rasterUvRect(parent, nw), (u: 0.0, v: 0.0, w: 0.5, h: 0.5));
      expect(rasterUvRect(parent, ne), (u: 0.5, v: 0.0, w: 0.5, h: 0.5));
      expect(rasterUvRect(parent, sw), (u: 0.0, v: 0.5, w: 0.5, h: 0.5));
      expect(rasterUvRect(parent, se), (u: 0.5, v: 0.5, w: 0.5, h: 0.5));
    });

    test('deeper descendants show a smaller part', () {
      const ancestor = TileId(10, 550, 335);
      const target = TileId(13, 550 * 8 + 5, 335 * 8 + 6);
      final rect = rasterUvRect(ancestor, target);
      expect(rect.u, 5 / 8);
      expect(rect.v, 6 / 8);
      expect(rect.w, 1 / 8);
      expect(rect.h, 1 / 8);
    });
  });

  testWidgets('a map of raster layers builds without Flutter GPU', (
    tester,
  ) async {
    final offline = MockClient((_) async => http.Response('', 404));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: GpuMap(
          initialCamera: const MapCamera(center: berlin, zoom: 12),
          layers: [
            RasterTileLayer(
              source: RasterSources.openTopoMap,
              httpClient: offline,
            ),
            RasterTileLayer(
              source: RasterSources.waymarkedTrails(TrailKind.hiking),
              opacity: 0.8,
              httpClient: offline,
            ),
          ],
        ),
      ),
    );
    expect(find.byType(GpuMap), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
