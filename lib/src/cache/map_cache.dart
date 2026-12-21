import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../tiles/ogc_services.dart';
import '../tiles/url_privacy.dart';
import 'cache_control.dart';
import 'default_directory.dart';
import 'file_cache_store.dart';
import 'map_cache_store.dart';

/// When a [MapCache] asks the network and when its store.
enum MapCachePolicy {
  /// What is in the store is used; the network is asked for what is missing
  /// or older than `MapCache.maxAge`. The usual choice: fast, and still
  /// working where the connection is not.
  cacheFirst,

  /// The network is asked first, the store only when it does not answer.
  /// For data that changes often.
  networkFirst,

  /// Only the store is used, never the network: offline. What is not in
  /// the store is answered like a server that is down.
  cacheOnly,
}

/// How often a [MapCache] found what it was asked for.
class MapCacheStats {
  /// Answers taken from the store.
  int hits = 0;

  /// Answers taken from the network.
  int downloads = 0;

  /// Bytes taken from the network.
  int downloadedBytes = 0;

  /// Requests that neither the store nor the network could answer.
  int failures = 0;

  @override
  String toString() =>
      '$hits from the cache, $downloads downloaded '
      '(${(downloadedBytes / 1024).round()} KiB), $failures failed';
}

/// Keeps everything a map downloads, so that it is fast the next time and
/// there without a connection: vector, raster and elevation tiles, styles,
/// sprites and 3D Tiles alike.
///
/// Give it to the map, and every layer and the terrain use it:
///
/// ```dart
/// final cache = await MapCache.open();
///
/// GpuMap(
///   cache: cache,
///   layers: const [VectorTileLayer()],
/// )
/// ```
///
/// Or use [client] wherever an `http.Client` is taken: a single layer's
/// `httpClient`, `MapStyleJson.load`, your own requests.
///
/// For offline use, download an area ahead of time with `download` (see
/// `MapCacheDownloads`) and switch [policy] to [MapCachePolicy.cacheOnly]
/// when there is no connection.
///
/// Check the terms of the services you cache: some limit how long, or
/// whether, their data may be stored (Google's 3D Tiles among them). Use
/// [shouldCache] to leave a service out and [honorServerExpiry] to keep to
/// the lifetimes it states.
class MapCache {
  /// Creates a cache on [store]; without one, in memory.
  ///
  /// [httpClient] is what the network is asked with; the cache closes it
  /// only when it made it itself.
  MapCache({
    MapCacheStore? store,
    this.policy = MapCachePolicy.cacheFirst,
    this.maxAge,
    this.honorServerExpiry = false,
    this.shouldCache,
    String Function(Uri uri)? keyOf,
    http.Client? httpClient,
    @visibleForTesting DateTime Function()? clock,
  }) : store = store ?? MemoryCacheStore(),
       keyOf = keyOf ?? defaultKey,
       _inner = httpClient ?? http.Client(),
       _ownsInner = httpClient == null,
       _now = clock ?? DateTime.now {
    client = _CachingClient(this, null);
  }

  /// Opens a cache in a folder of the app's own storage (its application
  /// support folder, which the system does not empty). Entries that belong
  /// to no download region take up to [maxBytes] there. On the web, which
  /// has no files, the cache is in memory.
  ///
  /// [name] tells several caches of one app apart. The other arguments are
  /// those of the constructor.
  static Future<MapCache> open({
    String name = 'flutter_gpu_map',
    int maxBytes = 512 << 20,
    MapCachePolicy policy = MapCachePolicy.cacheFirst,
    Duration? maxAge,
    bool honorServerExpiry = false,
    bool Function(Uri uri)? shouldCache,
    String Function(Uri uri)? keyOf,
    http.Client? httpClient,
  }) async {
    final directory = await defaultCacheDirectory(name);
    return MapCache(
      store: directory == null
          ? MemoryCacheStore(maxBytes: maxBytes)
          : FileCacheStore(directory, maxBytes: maxBytes),
      policy: policy,
      maxAge: maxAge,
      honorServerExpiry: honorServerExpiry,
      shouldCache: shouldCache,
      keyOf: keyOf,
      httpClient: httpClient,
    );
  }

  /// Where the data is kept.
  final MapCacheStore store;

  /// When the network is asked. Change it at any time, for example to
  /// [MapCachePolicy.cacheOnly] when the device goes offline.
  MapCachePolicy policy;

  /// How old an entry may be before the network is asked again. Null (the
  /// default) uses entries however old they are. An entry that is too old
  /// is still used when the network does not answer.
  Duration? maxAge;

  /// Whether to keep to what servers say about their answers: an answer
  /// marked `no-store` is not kept, and one with a `max-age` is asked for
  /// again after that time instead of after [maxAge]. Downloads for offline
  /// regions are kept either way.
  bool honorServerExpiry;

  /// Which addresses to keep answers of; null keeps all. Requests to other
  /// addresses go to the network as if there were no cache.
  bool Function(Uri uri)? shouldCache;

  /// The name an answer is stored under: by default the address without
  /// the parts that differ from one visit to the next (see [defaultKey]).
  /// A part of a file, asked for with a `Range` header (PMTiles archives are
  /// read so), is stored under this name with the range after a `#`.
  final String Function(Uri uri) keyOf;

  /// What happened to the requests so far.
  final MapCacheStats stats = MapCacheStats();

  /// An HTTP client that answers from this cache: for `GpuMap.cache` this
  /// is used by itself; give it to anything else that takes a client.
  /// Closing it does nothing; [close] the cache instead.
  late final http.Client client;

  final http.Client _inner;
  final bool _ownsInner;
  final DateTime Function() _now;

  /// A client like [client] that keeps what it downloads as part of
  /// [region], and downloads what is in the store only as a passing entry
  /// once more only when it is too old.
  ///
  /// It asks the network whatever [policy] says: it is what downloads for
  /// offline use are made with.
  http.Client clientFor(String region) => _CachingClient(this, region);

  /// The query parameters [defaultKey] leaves out: keys, tokens, sessions
  /// and the signatures of presigned addresses (Amazon S3 and CloudFront,
  /// Google Cloud Storage), which change while the data behind them stays the same. In
  /// lower case: names are compared in any case.
  static const Set<String> volatileParameters = secretParameters;

  /// [uri] without its fragment, a user name with a password and the
  /// [volatileParameters]: the name its answer is stored under. So a tile is found again after a token
  /// was renewed, and no secret is written to the store.
  static String defaultKey(Uri uri) => withoutSecretParameters(uri);

  /// The regions downloaded for offline use, with their sizes.
  Future<List<MapCacheRegion>> regions() => store.regions();

  /// Removes a region downloaded for offline use.
  Future<void> removeRegion(String name) => store.removeRegion(name);

  /// Removes the passing entries, and with [regions] everything.
  Future<void> clear({bool regions = false}) => store.clear(regions: regions);

  /// The size of everything in the cache, in bytes.
  Future<int> size() => store.size();

  /// Closes the store and the HTTP client the cache made.
  Future<void> close() async {
    if (_ownsInner) _inner.close();
    await store.close();
  }

  // The headers worth keeping: what tells the kind and age of an answer,
  // and which part of a file it is.
  static const _keptHeaders = {
    'content-type',
    'content-range',
    'etag',
    'last-modified',
    'cache-control',
    'expires',
  };

  /// The name the answer to [request] is stored under: [keyOf] its address,
  /// and for a part of a file (a `Range` header, as PMTiles archives are
  /// read with) the range after a `#`, so that each part is an entry of its
  /// own and none answers for another or for the whole file.
  String _keyOf(http.BaseRequest request) {
    final key = keyOf(request.url);
    final range = request.headers['range'];
    return range == null ? key : '$key#${range.replaceAll(' ', '')}';
  }

  bool _isFresh(MapCacheEntry entry) {
    var limit = maxAge;
    if (honorServerExpiry) {
      final stated = _maxAgeOf(entry.headers['cache-control']);
      if (stated != null) limit = stated;
    }
    return limit == null || _now().difference(entry.storedAt) <= limit;
  }

  static Duration? _maxAgeOf(String? cacheControl) {
    if (cacheControl == null) return null;
    final match = RegExp(r'max-age\s*=\s*(\d+)').firstMatch(cacheControl);
    if (match == null) return null;
    return Duration(seconds: int.parse(match.group(1)!));
  }

  http.StreamedResponse _answer(http.BaseRequest request, MapCacheEntry entry) {
    return http.StreamedResponse(
      Stream.value(entry.bytes),
      entry.statusCode,
      contentLength: entry.bytes.length,
      request: request,
      headers: entry.headers,
    );
  }

  /// What is stored under [key] for [request], or null. A store that
  /// cannot be read has nothing.
  Future<MapCacheEntry?> _read(http.BaseRequest request, String key) async {
    final MapCacheEntry? entry;
    try {
      entry = await store.read(key);
    } on Object catch (error) {
      _reportStore('read', error);
      return null;
    }
    // The page of a captive portal that was kept before the cache told them
    // apart.
    return entry != null &&
            entry.statusCode == 200 &&
            isUnexpectedPage(request.url, request.headers, entry.bytes)
        ? null
        : entry;
  }

  /// Stores [entry]. A passing entry that cannot be kept (the disk is full)
  /// is only not there the next time; a [region] with a hole in it would
  /// fail offline, so there the error goes to the one who downloads it.
  Future<void> _write(String key, MapCacheEntry entry, String? region) async {
    try {
      await store.write(key, entry.withoutTokens, region: region);
    } on Object catch (error) {
      if (region != null) rethrow;
      _reportStore('written', error);
    }
  }

  bool _storeReported = false;

  // Said once: a full disk fails every time.
  void _reportStore(String what, Object error) {
    if (_storeReported) return;
    _storeReported = true;
    debugPrint('flutter_gpu_map: the map cache cannot be $what: $error');
  }

  /// Asks the network. Returns the entry to use and whether it is one to
  /// store, or the answer as it came when it is not one to keep.
  Future<(MapCacheEntry?, bool, http.Response?)> _download(
    http.BaseRequest request,
    MapCacheEntry? known,
    String? region,
  ) async {
    final copy = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects;
    // Let the server say "unchanged" instead of sending it all again.
    final etag = known?.headers['etag'];
    if (etag != null) copy.headers['If-None-Match'] = etag;
    final response = await http.Response.fromStream(await _inner.send(copy));
    if (response.statusCode == 304 && known != null) {
      return (known.at(_now()), true, null);
    }
    // Worth keeping: data, a part of it when a part was asked for, and
    // "there is nothing here". Not an error that a WMS server reports with
    // the status 200, nor the page of a captive portal, which would stand in
    // the place of the data for good.
    final partial =
        response.statusCode == 206 && request.headers.containsKey('range');
    final report = isExceptionReport(response.bodyBytes);
    // A tile outside the area of a WMTS layer is a report too, and says
    // "there is nothing here": kept as such, so that it is found offline.
    final outOfRange =
        report && exceptionCode(response.bodyBytes) == 'TileOutOfRange';
    if (!outOfRange &&
        ((!partial && !const {200, 204, 404}.contains(response.statusCode)) ||
            report ||
            _isPage(request, response))) {
      return (null, false, response);
    }
    final entry = MapCacheEntry(
      bytes: outOfRange ? Uint8List(0) : response.bodyBytes,
      storedAt: _now(),
      statusCode: outOfRange ? 404 : response.statusCode,
      headers: {
        for (final e in response.headers.entries)
          if (_keptHeaders.contains(e.key.toLowerCase()) &&
              !(outOfRange && e.key.toLowerCase() == 'content-type'))
            e.key.toLowerCase(): e.value,
      },
    );
    stats
      ..downloads += 1
      ..downloadedBytes += entry.bytes.length;
    final forbidden =
        region == null &&
        honorServerExpiry &&
        (entry.headers['cache-control'] ?? '').contains('no-store');
    return (entry, !forbidden, null);
  }

  static bool _isPage(http.BaseRequest request, http.Response response) =>
      response.statusCode == 200 &&
      isUnexpectedPage(request.url, request.headers, response.bodyBytes);

  Future<http.StreamedResponse> _send(
    http.BaseRequest request,
    String? region,
  ) async {
    // Between the package and this cache: no server sees it.
    final reload = request.headers.remove(reloadHeader) != null;
    if (request.method != 'GET' || !(shouldCache?.call(request.url) ?? true)) {
      return _inner.send(request);
    }
    final key = _keyOf(request);
    final known = await _read(request, key);
    // A download for a region fills the store, whatever the map does.
    final policy = region == null ? this.policy : MapCachePolicy.cacheFirst;

    if (policy == MapCachePolicy.cacheOnly) {
      if (known != null) {
        stats.hits++;
        return _answer(request, known);
      }
      stats.failures++;
      return http.StreamedResponse(
        const Stream.empty(),
        504,
        request: request,
        reasonPhrase: 'Not in the map cache',
      );
    }

    if (policy == MapCachePolicy.cacheFirst &&
        !reload &&
        known != null &&
        !known.lacksTokens &&
        _isFresh(known)) {
      stats.hits++;
      // What a region asks for becomes part of it.
      if (region != null) await _write(key, known, region);
      return _answer(request, known);
    }

    final MapCacheEntry? entry;
    final bool isKept;
    final http.Response? other;
    try {
      // "Unchanged" is no answer to who wants a new one, or who has the old
      // one without its token.
      final comparable = reload || (known?.lacksTokens ?? false) ? null : known;
      (entry, isKept, other) = await _download(request, comparable, region);
    } on Exception {
      // No connection.
      if (known != null) {
        stats.hits++;
        return _answer(request, known);
      }
      stats.failures++;
      rethrow;
    }
    // Outside of the part that waits for the network: what the store does
    // wrong is not a missing connection.
    if (entry != null) {
      if (isKept) await _write(key, entry, region);
      return _answer(request, entry);
    }
    // An error of the server, or too many requests: better an old answer
    // than none. Not a refusal (401, 403): a session that has run out has to
    // be seen to be renewed.
    if (known != null &&
        (other!.statusCode >= 500 ||
            other.statusCode == 429 ||
            isExceptionReport(other.bodyBytes) ||
            _isPage(request, other))) {
      stats.hits++;
      return _answer(request, known);
    }
    stats.failures++;
    return http.StreamedResponse(
      Stream.value(other!.bodyBytes),
      other.statusCode,
      contentLength: other.bodyBytes.length,
      request: request,
      headers: other.headers,
      reasonPhrase: other.reasonPhrase,
    );
  }
}

class _CachingClient extends http.BaseClient implements ReloadingClient {
  _CachingClient(this._cache, this._region);

  final MapCache _cache;
  final String? _region;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _cache._send(request, _region);

  // The cache outlives the layers that use its client.
  @override
  void close() {}
}
