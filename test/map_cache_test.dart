import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart' show MemoryImage;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/cache/cache_control.dart';
import 'package:flutter_gpu_map/src/tiles3d/cesium_ion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

MapCacheEntry entry(int size, {DateTime? at, int fill = 7}) => MapCacheEntry(
  bytes: Uint8List(size)..fillRange(0, size, fill),
  storedAt: at ?? DateTime(2026),
  headers: const {'content-type': 'image/png'},
);

/// A server that counts what it is asked.
class Server {
  final requests = <http.Request>[];
  bool down = false;
  int status = 200;
  Map<String, String> headers = {'content-type': 'text/plain', 'etag': '"v1"'};
  String Function(Uri uri) body = (uri) => 'data of ${uri.path}';

  late final client = MockClient((request) async {
    requests.add(request);
    if (down) throw http.ClientException('no connection', request.url);
    final etag = headers['etag'];
    if (etag != null &&
        request.headers['If-None-Match'] == etag &&
        status == 200) {
      return http.Response('', 304, headers: headers);
    }
    return http.Response(
      status == 200 ? body(request.url) : '',
      status,
      headers: headers,
    );
  });
}

/// What a WMTS server answers for a tile outside the area of its layer.
const _outOfRange =
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<ows:ExceptionReport xmlns:ows="http://www.opengis.net/ows/1.1" '
    'version="1.1.0">\n'
    '  <ows:Exception exceptionCode="TileOutOfRange" locator="TILEROW"/>\n'
    '</ows:ExceptionReport>';

/// The behavior every store must have.
void storeTests(String name, MapCacheStore Function({int maxBytes}) create) {
  group(name, () {
    test('keeps what it is given', () async {
      final store = create(maxBytes: 1 << 20);
      expect(await store.read('a'), isNull);
      await store.write('a', entry(10, at: DateTime(2026, 3, 4, 5, 6)));
      final back = (await store.read('a'))!;
      expect(back.bytes, hasLength(10));
      expect(back.bytes.first, 7);
      expect(back.storedAt, DateTime(2026, 3, 4, 5, 6));
      expect(back.statusCode, 200);
      expect(back.headers['content-type'], 'image/png');
      await store.write('a', entry(4, fill: 9));
      expect((await store.read('a'))!.bytes, [9, 9, 9, 9]);
      await store.remove('a');
      expect(await store.read('a'), isNull);
      await store.close();
    });

    test('drops what was used longest ago when it is full', () async {
      final store = create(maxBytes: 3500);
      for (final key in ['a', 'b', 'c']) {
        await store.write(key, entry(1000));
      }
      // "a" is used again, so "b" is the oldest.
      expect(await store.read('a'), isNotNull);
      await store.write('d', entry(1000));
      await store.write('e', entry(1000));
      expect(await store.read('b'), isNull);
      expect(await store.read('a'), isNotNull);
      expect(await store.read('e'), isNotNull);
      await store.close();
    });

    test('keeps the entries of a region however full it is', () async {
      final store = create(maxBytes: 2500);
      await store.write('kept', entry(1000), region: 'berlin');
      for (var i = 0; i < 8; i++) {
        await store.write('passing$i', entry(1000));
      }
      expect(await store.read('kept'), isNotNull);
      expect(await store.read('passing0'), isNull);
      // Emptying the cache does not touch it either.
      await store.clear();
      expect(await store.read('kept'), isNotNull);
      expect(await store.read('passing7'), isNull);
      await store.clear(regions: true);
      expect(await store.read('kept'), isNull);
      expect(await store.size(), 0);
      await store.close();
    });

    test('lists regions and removes them one by one', () async {
      final store = create(maxBytes: 1 << 20);
      await store.write('a', entry(100), region: 'berlin');
      await store.write('b', entry(200), region: 'berlin');
      await store.write('b', entry(200), region: 'potsdam');
      await store.write('c', entry(50));
      final regions = await store.regions();
      expect(regions.map((r) => r.name), ['berlin', 'potsdam']);
      expect(regions[0].entries, 2);
      expect(regions[0].bytes, greaterThanOrEqualTo(300));
      expect(regions[1].entries, 1);

      await store.removeRegion('berlin');
      expect(await store.read('a'), isNull);
      // Still part of the other region.
      expect(await store.read('b'), isNotNull);
      expect(await store.read('c'), isNotNull);
      expect((await store.regions()).map((r) => r.name), ['potsdam']);
      await store.removeRegion('potsdam');
      expect(await store.read('b'), isNull);
      await store.close();
    });

    test('a passing entry that a region asks for becomes part of it', () async {
      final store = create(maxBytes: 1500);
      await store.write('a', entry(1000));
      await store.write('a', entry(1000), region: 'berlin');
      await store.write('b', entry(1000));
      await store.write('c', entry(1000));
      expect(await store.read('a'), isNotNull);
      await store.close();
    });
  });
}

/// A store on a disk that is full, or that cannot be read at all.
class _FullStore extends MemoryCacheStore {
  bool isFull = true, isBroken = false;

  @override
  Future<MapCacheEntry?> read(String key) async {
    if (isBroken) throw const FileSystemException('cannot read');
    return super.read(key);
  }

  @override
  Future<void> write(String key, MapCacheEntry entry, {String? region}) async {
    if (isFull) throw const FileSystemException('disk full');
    return super.write(key, entry, region: region);
  }
}

void main() {
  storeTests('MemoryCacheStore', ({int maxBytes = 1 << 20}) {
    return MemoryCacheStore(maxBytes: maxBytes);
  });

  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('map_cache_test'));
  tearDown(() => temp.deleteSync(recursive: true));

  storeTests('FileCacheStore', ({int maxBytes = 1 << 20}) {
    return FileCacheStore(temp.path, maxBytes: maxBytes);
  });

  group('FileCacheStore', () {
    test('is still there when the app starts again', () async {
      var store = FileCacheStore(temp.path);
      await store.write('https://example.com/a', entry(300));
      await store.write('https://example.com/b', entry(500), region: 'berlin');
      await store.close();

      store = FileCacheStore(temp.path);
      expect(
        (await store.read('https://example.com/a'))!.bytes,
        hasLength(300),
      );
      expect((await store.regions()).single.name, 'berlin');
      expect(await store.size(), greaterThan(800));
      // What was there before counts towards the limit.
      final small = FileCacheStore(temp.path, maxBytes: 600);
      await small.write('https://example.com/c', entry(400));
      expect(await small.read('https://example.com/a'), isNull);
      expect(await small.read('https://example.com/b'), isNotNull);
    });

    test('files that are not entries are left alone or tidied up', () async {
      File('${temp.path}/notes.txt').writeAsStringSync('mine');
      Directory('${temp.path}/ab').createSync();
      final half = File('${temp.path}/ab/${'ab' * 16}.part')
        ..writeAsStringSync('half a download');
      File('${temp.path}/ab/${'ab' * 16}').writeAsStringSync('broken');
      final store = FileCacheStore(temp.path);
      expect(await store.size(), 0);
      expect(half.existsSync(), isFalse);
      expect(File('${temp.path}/notes.txt').existsSync(), isTrue);
    });

    test('addresses are not readable from the file names', () async {
      final store = FileCacheStore(temp.path);
      await store.write('https://example.com/secret/path', entry(10));
      final names = temp
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last);
      expect(names.single, matches(RegExp(r'^[0-9a-f]{32}$')));
    });

    // Windows does not replace or delete a file that is open, as POSIX
    // systems do; the store has to keep its writes clear of its reads.
    Future<void> Function() readAll(
      FileCacheStore store,
      String key,
      List<Object> errors,
    ) {
      var reading = true;
      final readers = [
        for (var i = 0; i < 4; i++)
          () async {
            while (reading) {
              try {
                await store.read(key);
              } on Object catch (error) {
                errors.add(error);
              }
              // A read of a missing entry does no I/O: let the rest run.
              await Future<void>.delayed(Duration.zero);
            }
          }(),
      ];
      return () {
        reading = false;
        return Future.wait(readers);
      };
    }

    test('an entry can be replaced while it is being read', () async {
      final store = FileCacheStore(temp.path);
      const key = 'https://example.com/14/8800/5373.pbf';
      await store.write(key, entry(64 << 10, fill: 0));
      final errors = <Object>[];
      final stop = readAll(store, key, errors);
      for (var i = 1; i <= 100; i++) {
        try {
          await store.write(key, entry(64 << 10, fill: i));
        } on Object catch (error) {
          errors.add(error);
        }
      }
      await stop();
      expect(errors, isEmpty);
      expect((await store.read(key))!.bytes.first, 100);
      final parts = temp
          .listSync(recursive: true)
          .where((f) => f.path.endsWith('.part'));
      expect(parts, isEmpty);
    });

    test('a region removed while it is read stays removed', () async {
      const key = 'https://example.com/14/8800/5373.pbf';
      var store = FileCacheStore(temp.path);
      final errors = <Object>[];
      for (var i = 0; i < 20; i++) {
        await store.write(key, entry(64 << 10), region: 'berlin');
        final stop = readAll(store, key, errors);
        await store.removeRegion('berlin');
        await stop();
      }
      await store.close();
      expect(errors, isEmpty);

      store = FileCacheStore(temp.path);
      expect(await store.regions(), isEmpty);
      expect(await store.read(key), isNull);
    });
  });

  group('the name an answer is stored under', () {
    test('leaves out keys, tokens and sessions', () {
      String key(String url) => MapCache.defaultKey(Uri.parse(url));
      expect(
        key('https://tile.example.com/v1/3/4/5.glb?key=SECRET&session=abc'),
        'https://tile.example.com/v1/3/4/5.glb',
      );
      expect(
        key(
          'https://api.example.com/tiles/1/2/3.png?style=dark&access_token=T&v=2',
        ),
        'https://api.example.com/tiles/1/2/3.png?style=dark&v=2',
      );
      expect(
        key('https://a.example.com/x.json#part'),
        'https://a.example.com/x.json',
      );
      expect(
        key('https://a.example.com/x?API_KEY=1&Token=2&q=a%20b'),
        'https://a.example.com/x?q=a%20b',
      );
    });

    test('leaves out the signatures of presigned addresses', () {
      String key(String url) => MapCache.defaultKey(Uri.parse(url));
      expect(
        key(
          'https://bucket.s3.amazonaws.com/map.pmtiles?X-Amz-Algorithm=A'
          '&X-Amz-Credential=ID%2F20261219%2Fus-east-1%2Fs3%2Faws4_request'
          '&X-Amz-Date=20261219T120000Z&X-Amz-Expires=3600'
          '&X-Amz-Security-Token=SECRET&X-Amz-SignedHeaders=host'
          '&X-Amz-Signature=SECRET',
        ),
        'https://bucket.s3.amazonaws.com/map.pmtiles'
        '?X-Amz-Algorithm=A&X-Amz-SignedHeaders=host',
      );
      expect(
        key(
          'https://storage.googleapis.com/b/map.pmtiles?x-goog-algorithm=A'
          '&x-goog-credential=ID&x-goog-date=20261219T120000Z'
          '&x-goog-expires=600&x-goog-signedheaders=host'
          '&x-goog-signature=SECRET',
        ),
        'https://storage.googleapis.com/b/map.pmtiles'
        '?x-goog-algorithm=A&x-goog-signedheaders=host',
      );
    });

    test('leaves out a user with a password, and more names of keys', () {
      for (final (address, key) in [
        ('https://me:secret@example.com/1.png', 'https://example.com/1.png'),
        (
          'https://me:secret@example.com/1.png?v=2&key=a',
          'https://example.com/1.png?v=2',
        ),
        (
          'https://example.com/1?subscription-key=a&Policy=b&Key-Pair-Id=c'
              '&Signature=d&Expires=5&appid=e&tilesetId=road',
          'https://example.com/1?tilesetId=road',
        ),
      ]) {
        expect(MapCache.defaultKey(Uri.parse(address)), key);
      }
    });

    test('a name that is not UTF-8 is compared as it is written', () {
      expect(
        MapCache.defaultKey(
          Uri.parse('https://a.example.com/x.png?%FF=1&key=SECRET'),
        ),
        'https://a.example.com/x.png?%FF=1',
      );
    });
  });

  group('MapCache', () {
    final tile = Uri.parse('https://tiles.example.com/5/6/7.png?key=SECRET');

    test('asks the network once', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      final first = await cache.client.get(tile);
      final second = await cache.client.get(tile);
      expect(first.body, 'data of /5/6/7.png');
      expect(second.body, first.body);
      expect(second.headers['content-type'], 'text/plain');
      expect(server.requests, hasLength(1));
      expect(cache.stats.hits, 1);
      expect(cache.stats.downloads, 1);
      // The key is sent, but not stored.
      expect(server.requests.single.url.queryParameters['key'], 'SECRET');
      final store = cache.store as MemoryCacheStore;
      expect(
        await store.read('https://tiles.example.com/5/6/7.png'),
        isNotNull,
      );
    });

    test(
      'asks again when an entry is too old, and keeps what is unchanged',
      () async {
        final server = Server();
        var now = DateTime(2026, 1, 1);
        final cache = MapCache(
          httpClient: server.client,
          maxAge: const Duration(days: 7),
          clock: () => now,
        );
        await cache.client.get(tile);
        now = DateTime(2026, 1, 5);
        await cache.client.get(tile);
        expect(server.requests, hasLength(1));

        now = DateTime(2026, 1, 20);
        final again = await cache.client.get(tile);
        expect(server.requests, hasLength(2));
        // The server was told what we have, said "unchanged", and the entry
        // counts as new again.
        expect(server.requests.last.headers['If-None-Match'], '"v1"');
        expect(again.body, 'data of /5/6/7.png');
        now = DateTime(2026, 1, 22);
        await cache.client.get(tile);
        expect(server.requests, hasLength(2));
      },
    );

    test('an old entry is better than none when the network is gone', () async {
      final server = Server();
      var now = DateTime(2026, 1, 1);
      final cache = MapCache(
        httpClient: server.client,
        maxAge: const Duration(hours: 1),
        clock: () => now,
      );
      await cache.client.get(tile);
      now = DateTime(2026, 2, 1);
      server.down = true;
      expect((await cache.client.get(tile)).body, 'data of /5/6/7.png');
      // The same when the server is broken rather than away.
      server
        ..down = false
        ..status = 503;
      expect((await cache.client.get(tile)).statusCode, 200);
      // Without an entry the failure comes through.
      final other = Uri.parse('https://tiles.example.com/1/1/1.png');
      expect((await cache.client.get(other)).statusCode, 503);
      server.down = true;
      expect(
        () => cache.client.get(other),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('network first prefers what is new', () async {
      final server = Server();
      final cache = MapCache(
        httpClient: server.client,
        policy: MapCachePolicy.networkFirst,
      );
      await cache.client.get(tile);
      server
        ..body = ((uri) => 'newer')
        ..headers = {'etag': '"v2"'};
      expect((await cache.client.get(tile)).body, 'newer');
      expect(server.requests, hasLength(2));
      server.down = true;
      expect((await cache.client.get(tile)).body, 'newer');
    });

    test('offline only the store is used', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      await cache.client.get(tile);
      cache.policy = MapCachePolicy.cacheOnly;
      expect((await cache.client.get(tile)).body, 'data of /5/6/7.png');
      final missing = await cache.client.get(
        Uri.parse('https://tiles.example.com/9/9/9.png'),
      );
      expect(missing.statusCode, 504);
      expect(server.requests, hasLength(1));
      expect(cache.stats.failures, 1);
    });

    test('"nothing here" is remembered, errors are not', () async {
      final server = Server()..status = 404;
      final cache = MapCache(httpClient: server.client);
      expect((await cache.client.get(tile)).statusCode, 404);
      expect((await cache.client.get(tile)).statusCode, 404);
      expect(server.requests, hasLength(1));

      final other = Uri.parse('https://tiles.example.com/2/2/2.png');
      server.status = 500;
      expect((await cache.client.get(other)).statusCode, 500);
      server.status = 200;
      expect((await cache.client.get(other)).statusCode, 200);
      expect(server.requests, hasLength(3));
    });

    test('only what is asked for with GET is kept', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      await cache.client.post(tile, body: 'x');
      await cache.client.post(tile, body: 'x');
      expect(server.requests, hasLength(2));
      expect(await cache.size(), 0);
    });

    test('services can be left out', () async {
      final server = Server();
      final cache = MapCache(
        httpClient: server.client,
        shouldCache: (uri) => uri.host != 'tile.googleapis.com',
      );
      final google = Uri.parse('https://tile.googleapis.com/v1/a.glb');
      await cache.client.get(google);
      await cache.client.get(google);
      expect(server.requests, hasLength(2));
      expect(await cache.size(), 0);
    });

    test('an error report of a server is not kept', () async {
      final server = Server()
        ..headers = {'content-type': 'application/vnd.ogc.se_xml'}
        ..body = (uri) =>
            '\n  <?xml version="1.0"?>\n<ServiceExceptionReport>'
            '<ServiceException code="LayerNotDefined"/>'
            '</ServiceExceptionReport>';
      final cache = MapCache(httpClient: server.client);
      final wms = Uri.parse(
        'https://wms.example.com/wms?REQUEST=GetMap&BBOX=0,0,1,1',
      );
      expect((await cache.client.get(wms)).body, contains('LayerNotDefined'));
      await cache.client.get(wms);
      expect(server.requests, hasLength(2));
      expect(await cache.size(), 0);
      // Other documents are kept, whatever their kind.
      final report = server.body;
      server.body = (uri) => '<?xml version="1.0"?><Capabilities/>';
      final capabilities = Uri.parse('https://wms.example.com/capabilities');
      await cache.client.get(capabilities);
      await cache.client.get(capabilities);
      expect(server.requests, hasLength(3));

      // An old image is better than a report.
      var now = DateTime(2026, 1, 1);
      final aging = MapCache(
        httpClient: server.client,
        maxAge: const Duration(hours: 1),
        clock: () => now,
      );
      server.body = (uri) => 'image';
      await aging.client.get(wms);
      now = DateTime(2026, 2, 1);
      server.body = report;
      expect((await aging.client.get(wms)).body, 'image');
    });

    test('a tile outside a WMTS layer is kept as nothing there', () async {
      var asked = 0;
      final cache = MapCache(
        httpClient: MockClient((_) async {
          asked++;
          return http.Response(_outOfRange, 400);
        }),
      );
      final wmts = Uri.parse(
        'https://wmts.example.com/wmts?REQUEST=GetTile&TILEROW=9',
      );
      for (final policy in [
        MapCachePolicy.cacheFirst,
        MapCachePolicy.cacheFirst,
        MapCachePolicy.cacheOnly,
      ]) {
        cache.policy = policy;
        final response = await cache.client.get(wmts);
        expect(response.statusCode, 404);
        expect(response.bodyBytes, isEmpty);
      }
      expect(asked, 1);
    });

    test('parts of one file are kept apart, by their range', () async {
      final file = Uint8List.fromList(List.generate(100, (i) => i));
      final requests = <http.BaseRequest>[];
      final server = MockClient((request) async {
        requests.add(request);
        final range = request.headers['range'];
        if (range == null) return http.Response.bytes(file, 200);
        final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
        final start = int.parse(match[1]!), end = int.parse(match[2]!);
        return http.Response.bytes(
          file.sublist(start, end + 1),
          206,
          headers: {'content-range': 'bytes $start-$end/100', 'etag': '"v1"'},
        );
      });
      final cache = MapCache(httpClient: server);
      final url = Uri.parse('https://example.com/map.pmtiles?key=SECRET');
      Future<http.Response> part(int start, int end) =>
          cache.client.get(url, headers: {'Range': 'bytes=$start-$end'});

      expect((await part(0, 9)).bodyBytes, file.sublist(0, 10));
      expect((await part(10, 19)).bodyBytes, file.sublist(10, 20));
      // A part does not answer for the whole file.
      final whole = await cache.client.get(url);
      expect(whole.statusCode, 200);
      expect(whole.bodyBytes, file);
      expect(requests, hasLength(3));

      // From the store, each part with its own bytes and status.
      final again = await part(10, 19);
      expect(again.statusCode, 206);
      expect(again.bodyBytes, file.sublist(10, 20));
      expect(again.headers['content-range'], 'bytes 10-19/100');
      expect((await part(0, 9)).bodyBytes, file.sublist(0, 10));
      expect(requests, hasLength(3));
      expect(cache.stats.failures, 0);

      // Nor does the whole file answer for a part.
      expect((await part(20, 29)).bodyBytes, file.sublist(20, 30));
      expect(requests, hasLength(4));

      cache.policy = MapCachePolicy.cacheOnly;
      expect((await part(20, 29)).bodyBytes, file.sublist(20, 30));
      expect((await part(30, 39)).statusCode, 504);
      expect(requests, hasLength(4));
      // Stored without the key.
      final store = cache.store as MemoryCacheStore;
      expect(store.length, 4);
      expect(
        await store.read('https://example.com/map.pmtiles#bytes=10-19'),
        isNotNull,
      );
    });

    test('what servers say about their answers can be kept to', () async {
      final server = Server()
        ..headers = {'cache-control': 'private, max-age=3600'};
      var now = DateTime(2026, 1, 1, 12);
      final cache = MapCache(
        httpClient: server.client,
        honorServerExpiry: true,
        clock: () => now,
      );
      await cache.client.get(tile);
      now = DateTime(2026, 1, 1, 12, 30);
      await cache.client.get(tile);
      expect(server.requests, hasLength(1));
      now = DateTime(2026, 1, 1, 14);
      await cache.client.get(tile);
      expect(server.requests, hasLength(2));

      // Not to be stored at all.
      server.headers = {'cache-control': 'no-store'};
      final other = Uri.parse('https://tiles.example.com/3/3/3.png');
      await cache.client.get(other);
      await cache.client.get(other);
      expect(server.requests, hasLength(4));
    });
  });

  group('MapRegion', () {
    const berlin = MapRegion(
      bounds: LatLngBounds(
        southwest: LatLng(52.45, 13.25),
        northeast: LatLng(52.58, 13.50),
      ),
      minZoom: 10,
      maxZoom: 14,
    );

    test('knows the tiles that touch it', () {
      // Zoom 10: Berlin lies in column 549 and 550, row 335 and 336.
      final range = berlin.tileRange(10);
      expect(range.west, 549);
      expect(range.east, 550);
      expect(range.north, 335);
      expect(range.south, 336);
      expect(berlin.tileCount(10), 4);
      expect(berlin.tiles(10).toSet(), hasLength(4));
      expect(berlin.tiles(10), contains(const TileId(10, 550, 335)));
      // Four times as many, more or less, with every level.
      expect(berlin.tileCount(12), greaterThan(8));
      expect(berlin.tiles(12).length, berlin.tileCount(12));
    });

    test('a region all around the world has every column', () {
      for (final (west, east) in [(-180.0, 180.0), (-170.0, 190.0)]) {
        final world = MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(-80, west),
            northeast: LatLng(80, east),
          ),
          minZoom: 2,
          maxZoom: 2,
        );
        expect({for (final tile in world.tiles(2)) tile.x}, {0, 1, 2, 3});
        expect(world.tileCount(2), 16);
        expect(world.tileRange(2).west, 0);
        expect(world.tileRange(2).east, 3);
      }
      // Nearly all around, from the second column on: the first one too.
      const nearly = MapRegion(
        bounds: LatLngBounds(
          southwest: LatLng(1, -80),
          northeast: LatLng(2, 275),
        ),
        maxZoom: 2,
      );
      expect({for (final tile in nearly.tiles(2)) tile.x}, {0, 1, 2, 3});
      expect(nearly.tileCount(2), 4);
    });

    test('goes across the antimeridian', () {
      const fiji = MapRegion(
        bounds: LatLngBounds(
          southwest: LatLng(-19, 177),
          northeast: LatLng(-16, -178),
        ),
        maxZoom: 6,
      );
      final tiles = fiji.tiles(6).toList();
      expect(tiles.length, fiji.tileCount(6));
      final columns = tiles.map((t) => t.x).toSet();
      expect(columns, containsAll([63, 0]));
      expect(columns.every((x) => x == 63 || x == 0), isTrue);
    });

    test('asks sources for the zoom levels they have', () {
      // A vector source that ends at 14 serves a map zoomed in to 18.
      const close = MapRegion(
        bounds: LatLngBounds(southwest: LatLng(0, 0), northeast: LatLng(1, 1)),
        minZoom: 16,
        maxZoom: 18,
      );
      expect(close.tileZooms(sourceMinZoom: 0, sourceMaxZoom: 14), (
        min: 14,
        max: 14,
      ));
      expect(berlin.tileZooms(sourceMinZoom: 0, sourceMaxZoom: 14), (
        min: 10,
        max: 14,
      ));
      // Image tiles of 256 pixels are one level ahead.
      expect(
        berlin.tileZooms(sourceMinZoom: 0, sourceMaxZoom: 19, tileSize: 256),
        (min: 11, max: 15),
      );
    });
  });

  group('downloading a region', () {
    const region = MapRegion(
      bounds: LatLngBounds(
        southwest: LatLng(52.45, 13.25),
        northeast: LatLng(52.58, 13.50),
      ),
      minZoom: 10,
      maxZoom: 11,
    );
    const source = RasterTileSource.xyz(
      'https://tiles.example.com/{z}/{x}/{y}.png?key=SECRET',
      tileSize: 512,
      maxZoom: 19,
    );

    test('fetches every tile and keeps it', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      final download = cache.download('berlin', region, sources: [source]);
      final all = download.progress.toList();
      final result = await download.done;
      final reports = await all;

      final tiles = region.tileCount(10) + region.tileCount(11);
      expect(server.requests, hasLength(tiles));
      // One more piece of work: finding out about the source.
      expect(result.total, tiles + 1);
      expect(result.done, tiles + 1);
      expect(result.failed, 0);
      expect(result.isFinished, isTrue);
      expect(result.bytes, greaterThan(0));
      expect(reports.last.fraction, 1);
      expect(reports.length, greaterThanOrEqualTo(tiles));

      final kept = (await cache.regions()).single;
      expect(kept.name, 'berlin');
      expect(kept.entries, tiles);

      // Offline the map finds them, and nothing else.
      cache.policy = MapCachePolicy.cacheOnly;
      final tile = region.tiles(11).first;
      final offline = await cache.client.get(
        Uri.parse('https://tiles.example.com/11/${tile.x}/${tile.y}.png'),
      );
      expect(offline.statusCode, 200);
      expect(server.requests, hasLength(tiles));

      await cache.removeRegion('berlin');
      expect(await cache.size(), 0);
    });

    test(
      'works while the map itself is offline, and skips what is there',
      () async {
        final server = Server();
        final cache = MapCache(
          httpClient: server.client,
          policy: MapCachePolicy.cacheOnly,
        );
        await cache.download('a', region, sources: [source]).done;
        final count = server.requests.length;
        expect(count, greaterThan(0));
        // A second region over the same area needs no new download.
        final again = await cache.download('b', region, sources: [source]).done;
        expect(server.requests, hasLength(count));
        expect(again.failed, 0);
        expect((await cache.regions()).map((r) => r.name), ['a', 'b']);
        // Removing one leaves the other whole.
        await cache.removeRegion('a');
        expect((await cache.regions()).single.entries, count);
      },
    );

    test('counts what fails and says why, without the key', () async {
      final server = Server()..status = 500;
      final cache = MapCache(httpClient: server.client);
      final download = cache.download(
        'berlin',
        const MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(52.5, 13.3),
            northeast: LatLng(52.51, 13.31),
          ),
          minZoom: 10,
          maxZoom: 10,
        ),
        sources: [source],
      );
      final result = await download.done;
      expect(result.failed, 1);
      expect(result.isFinished, isTrue);
      // Tried three times.
      expect(server.requests, hasLength(3));
      expect(download.errors.single, contains('HTTP 500'));
      expect(download.errors.single, isNot(contains('SECRET')));

      // Without any of the query: not every secret has a name the cache
      // knows.
      final other = cache.download(
        'other',
        const MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(52.5, 13.3),
            northeast: LatLng(52.51, 13.31),
          ),
          minZoom: 10,
          maxZoom: 10,
        ),
        urls: [Uri.parse('https://files.example.com/style.json?auth=SECRET')],
      );
      await other.done;
      expect(
        other.errors.single,
        'HTTP 500 (https://files.example.com/style.json)',
      );
    });

    test('can be stopped', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      final download = cache.download(
        'wide',
        const MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(40, 0),
            northeast: LatLng(55, 20),
          ),
          minZoom: 8,
          maxZoom: 11,
        ),
        sources: [source],
        concurrency: 2,
      );
      await download.progress.first;
      download.cancel();
      final result = await download.done;
      expect(result.isCancelled, isTrue);
      expect(result.done, lessThan(2000));
      expect(server.requests.length, lessThan(2000));
    });

    test('stops adding requests at its limit', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      final result = await cache
          .download(
            'wide',
            const MapRegion(
              bounds: LatLngBounds(
                southwest: LatLng(40, 0),
                northeast: LatLng(55, 20),
              ),
              minZoom: 8,
              maxZoom: 12,
            ),
            sources: [source],
            limit: 50,
          )
          .done;
      expect(result.isTruncated, isTrue);
      expect(result.total, 50);
      expect(server.requests.length, lessThan(50));
    });

    test('takes what a vector layer needs: tiles and sprites', () async {
      final server = Server()
        ..body = (uri) => uri.path.endsWith('tiles.json')
            ? jsonEncode({
                'tiles': ['https://vector.example.com/{z}/{x}/{y}.pbf'],
                'minzoom': 0,
                'maxzoom': 14,
              })
            : 'x';
      final cache = MapCache(httpClient: server.client);
      final style = MapStyles.openFreeMap().copyWith(
        source: const VectorTileSource.tileJson(
          'https://vector.example.com/tiles.json',
        ),
        sprite: 'https://vector.example.com/sprites/basic',
      );
      final result = await cache
          .download('berlin', region, layers: [VectorTileLayer(style: style)])
          .done;
      expect(result.failed, 0);
      final paths = server.requests.map((r) => r.url.path).toSet();
      expect(
        paths,
        containsAll([
          '/tiles.json',
          '/sprites/basic.json',
          '/sprites/basic.png',
          '/sprites/basic@2x.json',
          '/sprites/basic@2x.png',
        ]),
      );
      final tiles = region.tileCount(10) + region.tileCount(11);
      expect(paths.where((p) => p.endsWith('.pbf')), hasLength(tiles));
    });

    test('takes the tiles of WMS and WMTS layers, for use offline', () async {
      final server = Server()..headers = {'content-type': 'image/png'};
      final cache = MapCache(httpClient: server.client);
      const wms = RasterTileSource.wms(
        'https://wms.example.com/service?key=SECRET',
        layers: ['streets'],
      );
      const wmts = RasterTileSource.wmts(
        'https://wmts.example.com/service',
        layer: 'ortho',
        format: 'image/jpeg',
      );
      final result = await cache
          .download(
            'berlin',
            region,
            layers: const [
              RasterTileLayer(source: wms),
              RasterTileLayer(source: wmts),
            ],
          )
          .done;
      expect(result.failed, 0);

      // 256 pixel tiles, so one level deeper than the region's zooms.
      final tiles = region.tileCount(11) + region.tileCount(12);
      final byHost = <String, List<Uri>>{};
      for (final request in server.requests) {
        byHost.putIfAbsent(request.url.host, () => []).add(request.url);
      }
      expect(byHost['wms.example.com'], hasLength(tiles));
      expect(byHost['wmts.example.com'], hasLength(tiles));
      // Every image of the WMS has a box of its own, with the key.
      final boxes = byHost['wms.example.com']!.map(
        (url) => url.queryParameters['BBOX'],
      );
      expect(boxes.toSet(), hasLength(tiles));
      expect(
        byHost['wms.example.com']!.every(
          (url) => url.queryParameters['key'] == 'SECRET',
        ),
        isTrue,
      );
      expect(
        byHost['wmts.example.com']!
            .map((url) => url.queryParameters['TILEMATRIX'])
            .toSet(),
        {'11', '12'},
      );

      // Offline the map finds every one of them where it asks for them.
      cache.policy = MapCachePolicy.cacheOnly;
      final asked = server.requests.length;
      final fetcher = TileFetcher(client: cache.client);
      for (final source in const [wms, wmts]) {
        final resolved = await fetcher.resolve(source);
        for (final tile in region.tiles(12)) {
          expect(await fetcher.fetch(resolved, tile), isNotNull);
        }
      }
      expect(server.requests, hasLength(asked));
      // The key is sent, not stored.
      final store = cache.store as MemoryCacheStore;
      final tile = region.tiles(11).first;
      final address = (await fetcher.resolve(wms)).urlFor(tile);
      expect(await store.read(MapCache.defaultKey(address)), isNotNull);
      expect(MapCache.defaultKey(address), isNot(contains('SECRET')));
    });

    test('an error report of a server fails, a tile outside the tile '
        'matrix is nothing to have', () async {
      final server = Server()
        ..body = (uri) => uri.host == 'wms.example.com'
            ? '<?xml version="1.0"?><ServiceExceptionReport version="1.3.0">'
                  '<ServiceException code="ServerBusy">Try later'
                  '</ServiceException></ServiceExceptionReport>'
            : 'png';
      final cache = MapCache(httpClient: server.client);
      final busy = cache.download(
        'berlin',
        const MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(52.5, 13.3),
            northeast: LatLng(52.51, 13.31),
          ),
          minZoom: 10,
          maxZoom: 10,
        ),
        sources: const [
          RasterTileSource.wms(
            'https://wms.example.com/wms?key=SECRET',
            layers: ['a'],
          ),
        ],
      );
      final failing = await busy.done;
      // Every tile failed; finding out about the source did not.
      expect(failing.failed, greaterThan(0));
      expect(failing.failed, failing.total - 1);
      expect(busy.errors.first, contains('ServerBusy'));
      expect(busy.errors.first, isNot(contains('SECRET')));
      // Nothing of it is kept.
      expect(await cache.size(), 0);

      var asked = 0;
      final limited = MapCache(
        httpClient: MockClient((_) async {
          asked++;
          return http.Response(
            '<ows:ExceptionReport><ows:Exception exceptionCode='
            '"TileOutOfRange" locator="TILECOL"/></ows:ExceptionReport>',
            400,
          );
        }),
      );
      final download = limited.download(
        'berlin',
        region,
        sources: const [
          RasterTileSource.wmts('https://wmts.example.com/wmts', layer: 'a'),
        ],
      );
      final result = await download.done;
      expect(result.failed, 0);
      expect(download.errors, isEmpty);
      // Asked once each, not again.
      expect(asked, region.tileCount(11) + region.tileCount(12));

      // Offline they are nothing there, as they are online.
      limited.policy = MapCachePolicy.cacheOnly;
      final fetcher = TileFetcher(client: limited.client);
      final resolved = await fetcher.resolve(
        const RasterTileSource.wmts(
          'https://wmts.example.com/wmts',
          layer: 'a',
        ),
      );
      for (final tile in region.tiles(12)) {
        expect(await fetcher.fetch(resolved, tile), isNull);
      }
      expect(asked, region.tileCount(11) + region.tileCount(12));
    });

    test('takes the picture of an image overlay that lies in it', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      final download = cache.download(
        'berlin',
        region,
        layers: [
          const ImageOverlayLayer.url(
            'https://images.example.com/plan.png?key=SECRET',
            headers: {'X-Archive': 'yes'},
            corners: ImageCorners(
              topLeft: LatLng(52.523, 13.359),
              topRight: LatLng(52.529, 13.388),
              bottomRight: LatLng(52.512, 13.390),
              bottomLeft: LatLng(52.5095, 13.370),
            ),
          ),
          // Elsewhere: not needed for this region.
          const ImageOverlayLayer.url(
            'https://images.example.com/paris.png',
            corners: ImageCorners.bounds(
              LatLngBounds(
                southwest: LatLng(48.85, 2.33),
                northeast: LatLng(48.87, 2.36),
              ),
            ),
          ),
          // A picture of the app itself: nothing to download.
          ImageOverlayLayer(
            image: MemoryImage(Uint8List(8)),
            corners: const ImageCorners.bounds(
              LatLngBounds(
                southwest: LatLng(52.5, 13.3),
                northeast: LatLng(52.51, 13.31),
              ),
            ),
          ),
        ],
      );
      final result = await download.done;
      expect(result.failed, 0);
      expect(result.total, 1);
      final request = server.requests.single;
      expect(request.url.path, '/plan.png');
      expect(request.headers['X-Archive'], 'yes');
      expect(request.headers['User-Agent'], 'flutter_gpu_map');

      // Offline the map finds it.
      cache.policy = MapCachePolicy.cacheOnly;
      final offline = await cache.client.get(
        Uri.parse('https://images.example.com/plan.png?key=SECRET'),
      );
      expect(offline.statusCode, 200);
      expect(server.requests, hasLength(1));
    });

    test(
      'a region of the whole world takes the picture of an overlay',
      () async {
        final server = Server();
        final cache = MapCache(httpClient: server.client);
        final result = await cache
            .download(
              'world',
              const MapRegion(
                bounds: LatLngBounds(
                  southwest: LatLng(-80, -180),
                  northeast: LatLng(80, 180),
                ),
                maxZoom: 0,
              ),
              layers: const [
                ImageOverlayLayer.url(
                  'https://images.example.com/plan.png',
                  corners: ImageCorners.bounds(
                    LatLngBounds(
                      southwest: LatLng(52.5, 13.3),
                      northeast: LatLng(52.51, 13.31),
                    ),
                  ),
                ),
              ],
            )
            .done;
        expect(result.total, 1);
        expect(server.requests.single.url.path, '/plan.png');
      },
    );

    test('a picture that is not there counts as failed', () async {
      final server = Server()..status = 404;
      final cache = MapCache(httpClient: server.client);
      final download = cache.download(
        'berlin',
        region,
        layers: const [
          ImageOverlayLayer.url(
            'https://images.example.com/gone.png',
            corners: ImageCorners.bounds(
              LatLngBounds(
                southwest: LatLng(52.5, 13.3),
                northeast: LatLng(52.51, 13.31),
              ),
            ),
          ),
        ],
      );
      final result = await download.done;
      expect(result.failed, 1);
      expect(download.errors.single, contains('HTTP 404'));
    });

    test('takes elevation tiles a level deeper', () async {
      final server = Server();
      final cache = MapCache(httpClient: server.client);
      await cache
          .download(
            'berlin',
            region,
            terrain: const MapTerrain(
              source: ElevationSource.xyz(
                'https://dem.example.com/{z}/{x}/{y}.png',
                maxZoom: 13,
              ),
            ),
          )
          .done;
      final zooms = server.requests
          .map((r) => int.parse(r.url.pathSegments.first))
          .toSet();
      expect(zooms, {10, 11, 12});
    });

    test('sends the headers of a tileset to its own server only', () async {
      final (x, y, z) = Wgs84.toEcef(
        52.5 * math.pi / 180,
        13.4 * math.pi / 180,
        40,
      );
      final server = Server()
        ..body = (uri) => uri.path.endsWith('.json')
            ? jsonEncode({
                'asset': {'version': '1.1'},
                'root': {
                  'geometricError': 1,
                  'boundingVolume': {
                    'sphere': [x, y, z, 5000],
                  },
                  'contents': [
                    {'uri': 'own.glb'},
                    {'uri': 'https://cdn.example.org/other.glb'},
                  ],
                },
              })
            : 'model';
      final result = await MapCache(httpClient: server.client)
          .download(
            'berlin',
            region,
            layers: [
              Tiles3DLayer(
                url: 'https://tiles.example.com/tileset.json?key=SECRET',
                headers: {'authorization': 'Bearer SECRET'},
              ),
            ],
          )
          .done;
      expect(result.failed, 0);
      expect(server.requests, hasLength(3));
      for (final request in server.requests) {
        final own = request.url.host == 'tiles.example.com';
        expect(request.headers.containsKey('authorization'), own);
        expect(request.url.queryParameters.containsKey('key'), own);
      }
    });

    test(
      'walks a 3D tileset down to the detail asked for, in the area',
      () async {
        // A tileset at Berlin: a root, a nested tileset, fine tiles under it,
        // and one branch far away.
        Map<String, Object?> sphere(double lat, double lng, double radius) {
          final (x, y, z) = Wgs84.toEcef(
            lat * math.pi / 180,
            lng * math.pi / 180,
            40,
          );
          return {
            'sphere': [x, y, z, radius],
          };
        }

        final files = <String, Object>{
          '/city/tileset.json': {
            'asset': {'version': '1.0'},
            'root': {
              'geometricError': 100,
              'boundingVolume': sphere(52.5, 13.4, 20000),
              'content': {'uri': 'root.b3dm'},
              'children': [
                {
                  'geometricError': 20,
                  'boundingVolume': sphere(52.5, 13.4, 5000),
                  'content': {'uri': 'nested/tileset.json'},
                },
                {
                  'geometricError': 20,
                  'boundingVolume': sphere(48.1, 11.5, 5000),
                  'content': {'uri': 'munich.b3dm'},
                },
              ],
            },
          },
          '/city/nested/tileset.json': {
            'asset': {'version': '1.0'},
            'root': {
              'geometricError': 20,
              'boundingVolume': sphere(52.5, 13.4, 5000),
              'content': {'uri': 'mid.b3dm'},
              'children': [
                {
                  'geometricError': 4,
                  'boundingVolume': sphere(52.5, 13.4, 1000),
                  'content': {'uri': 'fine.b3dm'},
                  'children': [
                    {
                      'geometricError': 0.5,
                      'boundingVolume': sphere(52.5, 13.4, 300),
                      'content': {'uri': 'finest.b3dm'},
                    },
                  ],
                },
                // A block five kilometers east of the area: near, but not
                // over it.
                {
                  'geometricError': 4,
                  'boundingVolume': sphere(52.5, 13.58, 300),
                  'content': {'uri': 'beside.b3dm'},
                },
              ],
            },
          },
        };
        final server = Server()
          ..body = (uri) {
            final file = files[uri.path];
            return file == null ? 'model' : jsonEncode(file);
          };
        final cache = MapCache(httpClient: server.client);
        final layer = Tiles3DLayer(
          url: 'https://tiles.example.com/city/tileset.json?key=SECRET',
        );

        var result = await cache
            .download('coarse', region, layers: [layer], detail: 5)
            .done;
        expect(result.failed, 0);
        var paths = server.requests.map((r) => r.url.path).toSet();
        expect(paths, {
          '/city/tileset.json',
          '/city/root.b3dm',
          '/city/nested/tileset.json',
          '/city/nested/mid.b3dm',
          '/city/nested/fine.b3dm',
        });
        // The key went along to every file.
        expect(
          server.requests.every(
            (r) => r.url.queryParameters['key'] == 'SECRET',
          ),
          isTrue,
        );

        // Finer, the next level comes too; what is there is not fetched again.
        final before = server.requests.length;
        result = await cache
            .download('fine', region, layers: [layer], detail: 1)
            .done;
        paths = server.requests.skip(before).map((r) => r.url.path).toSet();
        expect(paths, {'/city/nested/finest.b3dm'});
      },
    );
  });

  group('what the network and the store do wrong', () {
    final tile = Uri.parse('https://tiles.example.com/1/2/3.pbf');

    test('a download is not lost when the store cannot keep it', () async {
      final server = Server();
      final cache = MapCache(store: _FullStore(), httpClient: server.client);
      expect((await cache.client.get(tile)).body, 'data of /1/2/3.pbf');
      expect(server.requests, hasLength(1));
      expect(cache.stats.downloads, 1);
      expect(cache.stats.failures, 0);
    });

    test('an answer that is unchanged is used, kept or not', () async {
      var now = DateTime(2026);
      final server = Server();
      final store = _FullStore()..isFull = false;
      final cache = MapCache(
        store: store,
        httpClient: server.client,
        maxAge: Duration.zero,
        clock: () => now,
      );
      await cache.client.get(tile);
      now = DateTime(2027);
      store.isFull = true;
      expect((await cache.client.get(tile)).body, 'data of /1/2/3.pbf');
      expect(server.requests.last.headers, contains('If-None-Match'));
      expect(cache.stats.failures, 0);
    });

    test('a store that cannot be read is an empty one', () async {
      final server = Server();
      final store = _FullStore()..isBroken = true;
      final cache = MapCache(store: store, httpClient: server.client);
      expect((await cache.client.get(tile)).body, 'data of /1/2/3.pbf');
      cache.policy = MapCachePolicy.cacheOnly;
      expect((await cache.client.get(tile)).statusCode, 504);
    });

    test('a region that cannot be kept counts as failed', () async {
      final cache = MapCache(store: _FullStore(), httpClient: Server().client);
      final done = await cache
          .download(
            'r',
            const MapRegion(
              bounds: LatLngBounds(
                southwest: LatLng(0, 0),
                northeast: LatLng(1, 1),
              ),
              maxZoom: 0,
            ),
            urls: [tile],
          )
          .done;
      expect(done.failed, 1);
      // Also what the store has already as a passing entry.
      final store = _FullStore()..isFull = false;
      final second = MapCache(store: store, httpClient: Server().client);
      await second.client.get(tile);
      store.isFull = true;
      await expectLater(
        second.clientFor('r').get(tile),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a folder that could not be opened is tried again', () async {
      final parent = await Directory.systemTemp.createTemp('map_cache_retry');
      addTearDown(() => parent.delete(recursive: true));
      final path = '${parent.path}${Platform.pathSeparator}store';
      // A file is in the place of the folder.
      final block = await File(path).writeAsString('x');
      final store = FileCacheStore(path);
      await expectLater(store.read('a'), throwsA(isA<FileSystemException>()));
      await block.delete();
      await store.write('a', entry(3));
      expect((await store.read('a'))!.bytes, [7, 7, 7]);
      await store.close();
    });

    test('the page of a captive portal is not kept as a tile', () async {
      const page = '<!DOCTYPE html>\n<html><body>Log in</body></html>';
      final server = Server()
        ..headers = const {'content-type': 'text/html'}
        ..body = ((_) => page);
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      // It is handed on: what asked for it says what is wrong.
      expect((await cache.client.get(tile)).body, page);
      server.body = (_) => 'tile';
      expect((await cache.client.get(tile)).body, 'tile');
      // Better an old tile than the page.
      final old = MapCache(
        store: cache.store,
        httpClient: server.client,
        policy: MapCachePolicy.networkFirst,
      );
      server.body = (_) => page;
      expect((await old.client.get(tile)).body, 'tile');
    });

    test('a page that an older version kept is asked for again', () async {
      final store = MemoryCacheStore();
      await store.write(
        '$tile',
        MapCacheEntry(
          bytes: utf8.encode('<html>Log in</html>'),
          storedAt: DateTime.now(),
        ),
      );
      final cache = MapCache(store: store, httpClient: Server().client);
      expect((await cache.client.get(tile)).body, 'data of /1/2/3.pbf');
    });

    test('pages that were meant are kept, and tiles named as pages', () async {
      var body = '<html>help</html>';
      final server = Server()
        ..headers = const {'content-type': 'text/html'}
        ..body = ((_) => body);
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      final page = Uri.parse('https://example.com/help.html');
      final asked = Uri.parse('https://example.com/help');
      const accept = {'accept': 'text/html,*/*'};
      await cache.client.get(page);
      await cache.client.get(asked, headers: accept);
      // Scripts of tile servers often say text/html by mistake.
      body = 'tile';
      await cache.client.get(tile);
      expect(server.requests, hasLength(3));
      body = 'other';
      expect((await cache.client.get(page)).body, '<html>help</html>');
      expect(
        (await cache.client.get(asked, headers: accept)).body,
        '<html>help</html>',
      );
      expect((await cache.client.get(tile)).body, 'tile');
      expect(server.requests, hasLength(3));
    });

    test('a page instead of a tile fails in a region download', () async {
      final server = Server()..body = ((_) => '<html>Log in</html>');
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      final download = cache.download(
        'r',
        const MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(0, 0),
            northeast: LatLng(1, 1),
          ),
          maxZoom: 0,
        ),
        urls: [tile],
      );
      expect((await download.done).failed, 1);
      expect(download.errors.single, contains('web page'));
    });

    test('too many requests: an old entry is better than none', () async {
      final server = Server();
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
        policy: MapCachePolicy.networkFirst,
      );
      await cache.client.get(tile);
      server.status = 429;
      expect((await cache.client.get(tile)).body, 'data of /1/2/3.pbf');
      // Whether a key or a session is good, the server alone knows.
      server.status = 403;
      expect((await cache.client.get(tile)).statusCode, 403);
    });
  });

  group('asking the server again', () {
    final root = Uri.parse('https://tiles.example.com/root.json');

    test('goes past a fresh entry and replaces it', () async {
      final server = Server()..body = ((_) => 'session 1');
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      await cache.client.get(root);
      server.body = (_) => 'session 2';
      expect((await cache.client.get(root)).body, 'session 1');
      final headers = reloadHeadersFor(cache.client);
      expect(headers, isNotEmpty);
      expect(
        (await cache.client.get(root, headers: headers)).body,
        'session 2',
      );
      // The whole answer, not "unchanged", and nothing of ours in it.
      expect(server.requests, hasLength(2));
      expect(server.requests.last.headers, isNot(contains('If-None-Match')));
      expect(server.requests.last.headers, isNot(contains(reloadHeader)));
      expect((await cache.client.get(root)).body, 'session 2');
      expect(server.requests, hasLength(2));
    });

    test('falls back to the entry without a network, and offline', () async {
      final server = Server();
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      await cache.client.get(root);
      server.down = true;
      final headers = reloadHeadersFor(cache.client);
      expect((await cache.client.get(root, headers: headers)).statusCode, 200);
      cache.policy = MapCachePolicy.cacheOnly;
      expect((await cache.client.get(root, headers: headers)).statusCode, 200);
      expect(server.requests, hasLength(2));
    });

    test('never sends the header on', () async {
      final server = Server();
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
        shouldCache: (_) => false,
      );
      await cache.client.get(root, headers: reloadHeadersFor(cache.client));
      expect(server.requests.single.headers, isNot(contains(reloadHeader)));
      expect(reloadHeadersFor(server.client), isEmpty);
    });
  });

  group('tokens in answers', () {
    const answer =
        '{"type": "3DTILES", "url": "https://assets.example.com/1/tileset.json",'
        ' "accessToken": "SECRET", "attributions": []}';
    final endpoint = Uri.parse(
      'https://api.example.com/v1/assets/1/endpoint?access_token=MINE',
    );

    test('are not written to the store, and asked for anew', () async {
      final server = Server()..body = ((_) => answer);
      final store = MemoryCacheStore();
      final cache = MapCache(store: store, httpClient: server.client);
      expect((await cache.client.get(endpoint)).body, answer);
      final key = MapCache.defaultKey(endpoint);
      final kept = (await store.read(key))!;
      expect(utf8.decode(kept.bytes), isNot(contains('SECRET')));
      // Without the token the entry is of no use while there is a network.
      expect((await cache.client.get(endpoint)).body, answer);
      expect(server.requests, hasLength(2));
      expect(server.requests.last.headers, isNot(contains('If-None-Match')));
      // Offline it still says where the asset is.
      cache.policy = MapCachePolicy.cacheOnly;
      final offline = jsonDecode((await cache.client.get(endpoint)).body);
      expect(offline['url'], 'https://assets.example.com/1/tileset.json');
      expect(offline['accessToken'], '');
    });

    test('an entry of an older version is replaced', () async {
      final store = MemoryCacheStore();
      final key = MapCache.defaultKey(endpoint);
      await store.write(
        key,
        MapCacheEntry(bytes: utf8.encode(answer), storedAt: DateTime.now()),
      );
      final server = Server()..body = ((_) => answer);
      final cache = MapCache(store: store, httpClient: server.client);
      await cache.client.get(endpoint);
      expect(server.requests, hasLength(1));
      expect(
        utf8.decode((await store.read(key))!.bytes),
        isNot(contains('SECRET')),
      );
    });

    test('nor the key in the address of an asset kept elsewhere', () async {
      const external =
          '{"type": "3DTILES", "externalType": "3DTILES", "options": '
          '{"url": "https://tile.example.com/root.json?key=SECRET"}}';
      final server = Server()..body = ((_) => external);
      final store = MemoryCacheStore();
      final cache = MapCache(store: store, httpClient: server.client);
      expect((await cache.client.get(endpoint)).body, external);
      final kept = (await store.read(MapCache.defaultKey(endpoint)))!;
      expect(utf8.decode(kept.bytes), isNot(contains('SECRET')));
      expect(
        jsonDecode(utf8.decode(kept.bytes))['options']['url'],
        startsWith('https://tile.example.com/root.json'),
      );
    });

    test('a region of an ion asset still works offline', () async {
      final server = Server()
        ..body = (uri) => uri.path.endsWith('/endpoint')
            ? answer
            : jsonEncode({
                'asset': {'version': '1.0'},
                'geometricError': 0,
                'root': {
                  'boundingVolume': {
                    'region': [0, 0, 0.01, 0.01, 0, 10],
                  },
                  'geometricError': 0,
                },
              });
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      final done = await cache
          .download(
            'r',
            const MapRegion(
              bounds: LatLngBounds(
                southwest: LatLng(0, 0),
                northeast: LatLng(1, 1),
              ),
              maxZoom: 0,
            ),
            layers: const [Tiles3DLayer.ion(assetId: 1, accessToken: 'MINE')],
          )
          .done;
      expect(done.failed, 0);
      cache.policy = MapCachePolicy.cacheOnly;
      final found = await resolveIonEndpoint(
        cache.client,
        assetId: 1,
        accessToken: 'MINE',
      );
      final tileset = await cache.client.get(
        Uri.parse(found.url),
        headers: found.headers,
      );
      expect(tileset.statusCode, 200);
    });
  });

  group('the sprites of a region', () {
    const area = MapRegion(
      bounds: LatLngBounds(southwest: LatLng(0, 0), northeast: LatLng(1, 1)),
      maxZoom: 0,
    );
    VectorTileLayer layer(String sprite) => VectorTileLayer(
      style: MapStyle(
        source: const VectorTileSource.xyz(
          'https://tiles.example.com/{z}/{x}/{y}.pbf',
          headers: {'Authorization': 'Bearer abc'},
        ),
        layers: const [],
        sprite: sprite,
      ),
    );

    test('keep the key of their address and get the headers', () async {
      final server = Server();
      final cache = MapCache(
        store: MemoryCacheStore(),
        httpClient: server.client,
      );
      final done = await cache
          .download(
            'r',
            area,
            layers: [layer('https://example.com/sprite?key=k')],
          )
          .done;
      expect(done.failed, 0);
      final sprites = [
        for (final request in server.requests)
          if (request.url.host == 'example.com') request,
      ];
      expect(sprites.map((r) => '${r.url}'), {
        'https://example.com/sprite.json?key=k',
        'https://example.com/sprite.png?key=k',
        'https://example.com/sprite@2x.json?key=k',
        'https://example.com/sprite@2x.png?key=k',
      });
      for (final request in sprites) {
        expect(request.headers['Authorization'], 'Bearer abc');
      }
    });

    Future<MapDownloadProgress> without(bool Function(String path) missing) {
      final client = MockClient(
        (request) async => missing(request.url.path)
            ? http.Response('not here', 404)
            : http.Response('data', 200),
      );
      return MapCache(
        store: MemoryCacheStore(),
        httpClient: client,
      ).download('r', area, layers: [layer('https://example.com/sprite')]).done;
    }

    test('one resolution is enough, none is a failure', () async {
      expect((await without((path) => path.contains('@2x'))).failed, 0);
      expect((await without((path) => path.startsWith('/sprite.'))).failed, 0);
      expect((await without((path) => path.contains('sprite'))).failed, 1);
      // An index without its picture is no sheet.
      expect((await without((path) => path.endsWith('.png'))).failed, 1);
    });
  });
}
