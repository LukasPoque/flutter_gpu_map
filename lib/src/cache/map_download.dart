import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/image_quad.dart';
import '../layers/contour_layer.dart';
import '../layers/heatmap_layer.dart';
import '../layers/hillshade_layer.dart';
import '../layers/image_overlay_layer.dart';
import '../layers/map_layer.dart';
import '../layers/model_layer.dart';
import '../render/model_renderer.dart'
    show gltfResources, modelResourceHeaders, resolveModelResource;
import '../layers/raster_tile_layer.dart';
import '../layers/tiles3d_layer.dart';
import '../layers/tiles3d_timeline_layer.dart';
import '../layers/vector_tile_layer.dart';
import '../style/sprite_sheet.dart';
import '../terrain/map_terrain.dart';
import '../tiles/ogc_services.dart';
import '../tiles/pmtiles.dart';
import '../tiles/tile_fetcher.dart';
import '../tiles/tile_source.dart';
import '../tiles/url_privacy.dart';
import '../tiles3d/cesium_ion.dart';
import '../tiles3d/ecef.dart';
import '../tiles3d/implicit_tiling.dart';
import '../tiles3d/tile_uri.dart';
import '../tiles3d/tileset.dart';
import 'cache_control.dart';
import 'map_cache.dart';

/// An area of the map and the zoom levels to have of it.
@immutable
class MapRegion {
  /// Creates a region: [bounds] from [minZoom] to [maxZoom], both as the
  /// camera counts zoom.
  const MapRegion({
    required this.bounds,
    this.minZoom = 0,
    required this.maxZoom,
  }) : assert(minZoom <= maxZoom);

  /// The area.
  final LatLngBounds bounds;

  /// The zoom levels the map will be looked at with.
  final double minZoom, maxZoom;

  /// The first and last column and row of the tiles of zoom [z] that touch
  /// the area. When the area crosses the antimeridian, the first column is
  /// higher than the last; when it goes all around the world, they are the
  /// first and the last column of the zoom level.
  ({int west, int east, int north, int south}) tileRange(int z) {
    final n = 1 << z;
    int row(double lat) =>
        (WebMercator.yFromLat(lat) * n).floor().clamp(0, n - 1);
    final north = row(bounds.northeast.latitude);
    final south = row(bounds.southwest.latitude);
    final (:west, :east) = _span();
    // Columns counted on from the first, past the antimeridian.
    final first = (WebMercator.xFromLng(west) * n).floor().clamp(0, n - 1);
    final last = (WebMercator.xFromLng(east) * n).floor();
    if (last - first + 1 >= n) {
      return (west: 0, east: n - 1, north: north, south: south);
    }
    return (west: first, east: last % n, north: north, south: south);
  }

  /// The west edge of the area in `[-180, 180)` and its east edge east of
  /// it, past 180 when the area crosses the antimeridian (given as west 170,
  /// east -170, or as west 170, east 190).
  ({double west, double east}) _span() {
    final west = LatLng(0, bounds.southwest.longitude).wrapped.longitude;
    var width = bounds.northeast.longitude - bounds.southwest.longitude;
    if (width < 0) width += 360;
    return (west: west, east: west + math.min(width, 360));
  }

  /// The part of the region in [area], the bounds of an archive, or null
  /// when they lie apart. The region itself where that is not one
  /// rectangle, or where [area] says nothing (empty, or across the
  /// antimeridian).
  MapRegion? _within(LatLngBounds area) {
    final (:west, :east) = _span();
    if (east > 180 || !(area.west < area.east && area.south < area.north)) {
      return this;
    }
    // As far beyond as `pmtilesMayHold` counts tiles on the edge.
    const margin = 1e-5;
    final part = LatLngBounds(
      southwest: LatLng(
        math.max(bounds.south, area.south - margin),
        math.max(west, area.west - margin),
      ),
      northeast: LatLng(
        math.min(bounds.north, area.north + margin),
        math.min(east, area.east + margin),
      ),
    );
    if (part.west > part.east || part.south > part.north) return null;
    return MapRegion(bounds: part, minZoom: minZoom, maxZoom: maxZoom);
  }

  /// The tiles of zoom [z] that touch the area.
  Iterable<TileId> tiles(int z) sync* {
    final range = tileRange(z);
    final n = 1 << z;
    final columns = range.east >= range.west
        ? range.east - range.west + 1
        : n - range.west + range.east + 1;
    for (var y = range.north; y <= range.south; y++) {
      for (var i = 0; i < columns; i++) {
        yield TileId(z, (range.west + i) % n, y);
      }
    }
  }

  /// How many tiles of zoom [z] touch the area.
  int tileCount(int z) {
    final range = tileRange(z);
    final columns = range.east >= range.west
        ? range.east - range.west + 1
        : (1 << z) - range.west + range.east + 1;
    return columns * (range.south - range.north + 1);
  }

  /// The tile zoom levels that a source with tiles from [sourceMinZoom] to
  /// [sourceMaxZoom], [tileSize] pixels wide, is asked for when the map
  /// shows this region. Sources stop at some zoom and are enlarged beyond
  /// it, so a region zoomed in further still needs their last level.
  ({int min, int max}) tileZooms({
    required int sourceMinZoom,
    required int sourceMaxZoom,
    int tileSize = 512,
  }) {
    // A map of 512-pixel tiles at zoom z shows 256-pixel tiles of z + 1.
    final offset = math.log(WebMercator.tileSize / tileSize) / math.ln2;
    final low = (minZoom + offset).floor().clamp(sourceMinZoom, sourceMaxZoom);
    final high = (maxZoom + offset).ceil().clamp(sourceMinZoom, sourceMaxZoom);
    return (min: low, max: high);
  }
}

/// How far a [MapDownload] is.
@immutable
class MapDownloadProgress {
  /// Creates a progress report.
  const MapDownloadProgress({
    this.done = 0,
    this.total = 0,
    this.failed = 0,
    this.bytes = 0,
    this.isFinished = false,
    this.isCancelled = false,
    this.isTruncated = false,
  });

  /// Requests that are through, failed ones included.
  final int done;

  /// Requests known so far. It grows while tile sets are being read: what a
  /// 3D tileset holds is only known tile by tile.
  final int total;

  /// Requests that failed for good.
  final int failed;

  /// Bytes received, from the network or from the store.
  final int bytes;

  /// Whether nothing is left to do.
  final bool isFinished;

  /// Whether the download was stopped by [MapDownload.cancel].
  final bool isCancelled;

  /// Whether the download stopped adding requests because it reached its
  /// limit: the region is then not complete.
  final bool isTruncated;

  /// [done] of [total], from 0 to 1.
  double get fraction => total == 0 ? 0 : done / total;

  @override
  String toString() =>
      '$done of $total requests, $failed failed, '
      '${(bytes / 1048576).toStringAsFixed(1)} MiB'
      '${isTruncated ? ', truncated' : ''}'
      '${isCancelled
          ? ', cancelled'
          : isFinished
          ? ', finished'
          : ''}';
}

/// A download of map data for offline use, started by
/// `MapCache.download`.
abstract class MapDownload {
  /// How far the download is: a report after every request.
  Stream<MapDownloadProgress> get progress;

  /// The latest report.
  MapDownloadProgress get current;

  /// Completes with the last report when nothing is left to do, also after
  /// [cancel]. Single requests that fail do not make it fail: see
  /// [MapDownloadProgress.failed] and [errors].
  Future<MapDownloadProgress> get done;

  /// What went wrong with the first few requests that failed.
  List<String> get errors;

  /// Stops the download. What is in the store already stays there.
  void cancel();
}

/// Downloads of whole areas into a [MapCache].
extension MapCacheDownloads on MapCache {
  /// Downloads everything the given layers, terrain and sources need to
  /// show [region], and keeps it in the store as the region called [name]
  /// until `removeRegion(name)`.
  ///
  /// ```dart
  /// final download = cache.download(
  ///   'berlin',
  ///   MapRegion(
  ///     bounds: LatLngBounds(
  ///       southwest: LatLng(52.45, 13.25),
  ///       northeast: LatLng(52.58, 13.50),
  ///     ),
  ///     minZoom: 10,
  ///     maxZoom: 16,
  ///   ),
  ///   layers: const [VectorTileLayer()],
  ///   terrain: const MapTerrain(),
  /// );
  /// download.progress.listen((p) => print(p.fraction));
  /// await download.done;
  /// ```
  ///
  /// Of the [layers], `VectorTileLayer` (tiles and sprites),
  /// `RasterTileLayer`, `HillshadeLayer`, `ContourLayer`, `Tiles3DLayer`,
  /// `Tiles3DTimelineLayer` (all of its captures), `ImageOverlayLayer` (its
  /// picture, when it comes from an address and lies on the region) and
  /// `ModelLayer` (the files of its models that come from an address,
  /// wherever the models stand) are read; others are left out. [sources] and
  /// [urls] add tile sets and single files of your own (a style document, a
  /// font).
  ///
  /// A 3D tileset has no zoom levels: [detail] says how fine its tiles
  /// have to be, as their error in meters. Two meters is enough for a view
  /// of a district; half a meter shows single buildings sharply and takes
  /// many times the space.
  ///
  /// With [highDpi], images are fetched in double resolution where a source
  /// has them, as maps on dense screens ask for them.
  ///
  /// The download makes at most [concurrency] requests at a time and stops
  /// adding new ones after [limit]: large areas at high zoom are millions
  /// of tiles. Mind the terms of the services you download from; many tile
  /// servers do not allow bulk downloads.
  MapDownload download(
    String name,
    MapRegion region, {
    List<MapLayer> layers = const [],
    MapTerrain? terrain,
    List<TileSource> sources = const [],
    List<Uri> urls = const [],
    double detail = 2,
    bool highDpi = false,
    int concurrency = 6,
    int limit = 100000,
  }) {
    final downloader = _Downloader(
      clientFor(name),
      region,
      detail: detail,
      highDpi: highDpi,
      concurrency: concurrency,
      limit: limit,
    );
    for (final layer in layers) {
      switch (layer) {
        case VectorTileLayer():
          final style = layer.effectiveStyle;
          downloader.addSource(style.source);
          if (style.sprite case final sprite?) {
            downloader.addSprite(sprite, style.source.headers);
          }
        case RasterTileLayer():
          downloader.addSource(layer.source, tileSize: layer.source.tileSize);
        case HillshadeLayer():
          downloader.addSource(layer.source, elevation: true);
        case HeatmapLayer():
          // One zoom level of tiles around each one is drawn from as well;
          // they are the tiles of the region or its rim.
          downloader.addSource(layer.source);
        case ContourLayer():
          downloader.addSource(layer.source, elevation: true);
        case Tiles3DLayer():
          downloader.addTileset(layer);
        case Tiles3DTimelineLayer():
          layer.captures.forEach(downloader.addTileset);
        case ImageOverlayLayer():
          downloader.addImage(layer);
        case ModelLayer():
          downloader.addModels(layer);
      }
    }
    if (terrain != null) downloader.addSource(terrain.source, elevation: true);
    for (final source in sources) {
      downloader.addSource(
        source,
        tileSize: source is RasterTileSource ? source.tileSize : 512,
      );
    }
    urls.forEach(downloader.addUrl);
    downloader.start();
    return downloader;
  }
}

class _Downloader implements MapDownload {
  _Downloader(
    this._client,
    this._region, {
    required this.detail,
    required this.highDpi,
    required this.concurrency,
    required this.limit,
  }) : _fetcher = TileFetcher(client: _client);

  final http.Client _client;
  final TileFetcher _fetcher;
  final MapRegion _region;
  final double detail;
  final bool highDpi;
  final int concurrency;
  final int limit;

  final _queue = Queue<Future<void> Function()>();
  final _progress = StreamController<MapDownloadProgress>.broadcast();
  final _done = Completer<MapDownloadProgress>();
  int _active = 0;
  int _finished = 0, _total = 0, _failed = 0, _bytes = 0;
  bool _cancelled = false, _truncated = false, _started = false;

  @override
  final List<String> errors = [];

  @override
  Stream<MapDownloadProgress> get progress => _progress.stream;

  @override
  Future<MapDownloadProgress> get done => _done.future;

  @override
  MapDownloadProgress get current => MapDownloadProgress(
    done: _finished,
    total: _total,
    failed: _failed,
    bytes: _bytes,
    isFinished: _done.isCompleted,
    isCancelled: _cancelled,
    isTruncated: _truncated,
  );

  @override
  void cancel() {
    if (_done.isCompleted) return;
    _cancelled = true;
    _total -= _queue.length;
    _queue.clear();
    _pump();
  }

  void start() {
    _started = true;
    // Also when there is nothing to do, and never before the caller has
    // the download in hand.
    scheduleMicrotask(_pump);
  }

  /// Adds a piece of work; false when the limit is reached.
  bool _add(Future<void> Function() work) {
    if (_cancelled) return false;
    if (_total >= limit) {
      _truncated = true;
      return false;
    }
    _total++;
    _queue.add(work);
    if (_started) _pump();
    return true;
  }

  void _pump() {
    while (_active < concurrency && _queue.isNotEmpty) {
      _active++;
      _run(_queue.removeFirst());
    }
    if (_active == 0 && _queue.isEmpty && !_done.isCompleted) {
      _done.complete(
        MapDownloadProgress(
          done: _finished,
          total: _total,
          failed: _failed,
          bytes: _bytes,
          isFinished: true,
          isCancelled: _cancelled,
          isTruncated: _truncated,
        ),
      );
      _progress
        ..add(current)
        ..close();
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    try {
      await work();
    } on Object catch (error) {
      _failed++;
      if (errors.length < 20) errors.add(_describe(error));
    }
    _active--;
    _finished++;
    if (!_progress.isClosed) _progress.add(current);
    _pump();
  }

  /// What to note for [error]: never an address with its query, where keys
  /// and signatures are, whatever their names.
  static String _describe(Object error) => withoutSecrets(switch (error) {
    http.ClientException(:final message, :final uri?) => '$message ($uri)',
    http.ClientException() => error.message,
    TileFetchException() => '${error.message} (${error.uri})',
    PMTilesException() => error.message,
    _ => '$error',
  });

  /// Does [work], twice more when it fails.
  Future<T> _retry<T>(Future<T> Function() work) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await work();
      } on Exception {
        if (attempt >= 2 || _cancelled) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 300 << attempt));
      }
    }
  }

  /// Downloads [uri], twice more when it fails. A file that is not there
  /// counts as done: there is nothing to have. So does a tile outside the
  /// area of a WMTS layer, which the cache keeps as a file not there.
  Future<Uint8List> _get(
    Uri uri, {
    Map<String, String> headers = const {},
    bool optional = true,
  }) async => await _find(uri, headers, optional: optional) ?? Uint8List(0);

  /// Like [_get]; null for an [optional] file that is not there.
  Future<Uint8List?> _find(
    Uri uri,
    Map<String, String> headers, {
    bool optional = true,
  }) => _retry(() async {
    final response = await _client.get(uri, headers: headers);
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    // OGC services report errors in a document, WMS servers with the
    // status 200.
    final report = isExceptionReport(bytes);
    final code = report ? exceptionCode(bytes) : null;
    if (optional && code == 'TileOutOfRange') return null;
    if (report) {
      throw http.ClientException(
        'the server reports ${code ?? 'an error'}',
        uri,
      );
    }
    // The login page of a network, which the cache does not keep.
    if (status == 200 && isUnexpectedPage(uri, headers, bytes)) {
      throw http.ClientException('a web page instead of the file', uri);
    }
    if (status == 200 || (optional && (status == 204 || status == 404))) {
      _bytes += bytes.length;
      return status == 200 ? bytes : null;
    }
    throw http.ClientException('HTTP $status', uri);
  });

  void addUrl(Uri uri, {bool optional = false}) =>
      _add(() => _get(uri, optional: optional));

  /// The sprite sheet at [sprite] in both resolutions, with the [headers]
  /// of the tiles, as the map asks for it. Many servers have one resolution
  /// only; without any the map would have no icons, which counts as a
  /// failure.
  void addSprite(String sprite, Map<String, String> headers) {
    final all = TileFetcher.withUserAgent(headers);
    final there = <String>{};
    var waiting = 4;
    var failed = false;
    for (final suffix in const ['', '@2x']) {
      for (final type in const ['json', 'png']) {
        final uri = spriteUri(sprite, '$suffix.$type');
        _add(() async {
          try {
            if (await _find(uri, all) != null) there.add('$suffix.$type');
          } on Object {
            failed = true;
            rethrow;
          } finally {
            waiting--;
          }
          final complete = const [
            '',
            '@2x',
          ].any((s) => there.containsAll(['$s.json', '$s.png']));
          if (waiting == 0 && !failed && !complete) {
            throw http.ClientException(
              'No sprite sheet at this address',
              Uri.parse(sprite),
            );
          }
        });
      }
    }
  }

  /// The tiles of [source] over the region. [elevation] sources are asked
  /// for a level deeper than their images alone would need: terrain and
  /// contours take their heights from the finer tiles.
  void addSource(
    TileSource source, {
    int tileSize = 512,
    bool elevation = false,
  }) {
    // Made in memory, or an archive on the device: nothing to download.
    if (source.provider != null) return;
    if (source.archive case final archive? when !archive.isRemote) return;
    _add(() async {
      final resolved = await _fetcher.resolve(source);
      // A PMTiles archive on a server: the parts of it that the map reads
      // for the region, as it reads them, so that they are found again.
      final PMTilesReader? reader;
      if (source.archive == null) {
        reader = null;
      } else if (resolved.archive == null) {
        throw PMTilesException(
          '${source.archive} cannot be shown: see the log',
        );
      } else {
        reader = await _fetcher.archiveOf(resolved);
      }
      final zooms = _region.tileZooms(
        sourceMinZoom: resolved.minZoom,
        sourceMaxZoom: resolved.maxZoom,
        tileSize: elevation ? 256 : tileSize,
      );
      final first = elevation
          ? math.max(zooms.min - 1, resolved.minZoom)
          : zooms.min;
      // An archive of a town is not looked through all over the world.
      final region = reader == null
          ? _region
          : _region._within(reader.header.bounds);
      if (region == null) return;
      var passed = 0;
      for (var z = first; z <= zooms.max; z++) {
        for (final tile in region.tiles(z)) {
          final bool added;
          if (reader case final archive?) {
            if (!pmtilesMayHold(archive, tile)) {
              // Frames, and [cancel], get their turn between them.
              if (++passed % 2000 == 0) {
                await Future<void>.delayed(Duration.zero);
                if (_cancelled) return;
              }
              continue;
            }
            added = _add(() async {
              _bytes += await _retry(() => fetchPMTile(archive, tile));
            });
          } else {
            final uri = resolved.urlFor(tile, highDpi: highDpi);
            added = _add(() => _get(uri, headers: resolved.headers));
          }
          if (!added) return;
        }
      }
    });
  }

  /// The picture of an image overlay from an address, when it lies on the
  /// region. A picture of the app's own needs no download.
  void addImage(ImageOverlayLayer layer) {
    final url = layer.url;
    final quad = ImageQuad.fromCorners(layer.corners);
    if (url == null || quad == null) return;
    final bounds = _region.bounds;
    // East of west, also across the antimeridian and all around the world.
    final span = _region._span();
    if (!quad.touches(
      WebMercator.xFromLng(span.west),
      WebMercator.yFromLat(bounds.north),
      WebMercator.xFromLng(span.east),
      WebMercator.yFromLat(bounds.south),
    )) {
      return;
    }
    _add(
      () => _get(
        Uri.parse(url),
        headers: TileFetcher.withUserAgent(layer.headers),
        optional: false,
      ),
    );
  }

  /// The files of the models of [layer] that come from an address, each
  /// once, and the files a `.gltf` file among them names. A model can be
  /// moved into the region later, so where they stand does not matter.
  void addModels(ModelLayer layer) {
    final sources = {
      for (final model in layer.models)
        if (model.source.url != null) model.source,
    };
    for (final source in sources) {
      final uri = Uri.parse(source.url!);
      final headers = TileFetcher.withUserAgent(source.headers);
      _add(() async {
        final bytes = await _get(uri, headers: headers, optional: false);
        // Next to the file or at an address of their own, with the
        // headers of the model on its server only, as the layer reads them.
        for (final name in gltfResources(bytes)) {
          final address = resolveModelResource(uri, name);
          _add(
            () => _get(
              address,
              headers: TileFetcher.withUserAgent(
                modelResourceHeaders(source, address),
              ),
              optional: false,
            ),
          );
        }
      });
    }
  }

  /// Whether [tile] may lie over the region: whether the circle around
  /// its middle reaches the area, whatever the heights.
  bool _touches(Tile3D tile) {
    // Tiles that span a good part of the Earth.
    if (tile.radius > 2e6) return true;
    const degrees = 180 / math.pi;
    final reach = tile.radius / Wgs84.a * degrees;
    final latitude = tile.latitude * degrees;
    final bounds = _region.bounds;
    if (latitude < bounds.southwest.latitude - reach ||
        latitude > bounds.northeast.latitude + reach) {
      return false;
    }
    // Degrees of longitude are shorter away from the equator.
    final wide = reach / math.max(math.cos(tile.latitude), 0.01);
    final west = bounds.southwest.longitude - wide;
    var east = bounds.northeast.longitude + wide;
    if (east < west) east += 360;
    if (east - west >= 360) return true;
    var longitude = tile.longitude * degrees;
    while (longitude < west) {
      longitude += 360;
    }
    while (longitude - 360 >= west) {
      longitude -= 360;
    }
    return longitude <= east;
  }

  /// The tiles of the tileset of [layer] over the region, down to [detail].
  void addTileset(Tiles3DLayer layer) {
    _add(() async {
      var headers = layer.headers;
      var address = layer.url;
      final asset = layer.ionAssetId;
      if (asset != null) {
        final endpoint = await resolveIonEndpoint(
          _client,
          assetId: asset,
          accessToken: layer.ionAccessToken ?? '',
          server: layer.ionServer,
        );
        address = endpoint.url;
        headers = {...headers, ...endpoint.headers};
      }
      final uri = Uri.parse(address);
      final origin = layer.origin;
      final root = parseTileset(
        _json(await _get(uri, headers: headers, optional: false), uri),
        uri,
        parentTransform: origin == null
            ? null
            : Mat4d.eastNorthUp(
                origin.latitude * math.pi / 180,
                origin.longitude * math.pi / 180,
                layer.originHeight,
                heading: layer.heading * math.pi / 180,
                scale: layer.scale,
              ),
      );
      if (root == null) throw FormatException('Tileset has no root');
      _add(() => _visit(root, uri, headers));
    });
  }

  static Map<String, Object?> _json(Uint8List bytes, Uri uri) {
    final Object? json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?>) {
      throw FormatException('Not a tileset: ${shownUri(uri)}');
    }
    return json;
  }

  /// Fetches [tile] and what is under it, of the tileset at [server]: its
  /// [headers] go to that server only, as on the map.
  Future<void> _visit(
    Tile3D tile,
    Uri server,
    Map<String, String> headers,
  ) async {
    if (!_touches(tile)) return;
    Map<String, String> headersFor(Uri uri) =>
        sameOrigin(uri, server) ? headers : const {};
    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      // The part of an implicit tree that starts here.
      final uri = tile.subtreeUri;
      final bytes = await _get(uri, headers: headersFor(uri), optional: false);
      final external = <String, Uint8List>{
        for (final name in Subtree.externalBuffers(bytes))
          name: await _get(
            resolveTileUri(uri, name),
            headers: headersFor(resolveTileUri(uri, name)),
          ),
      };
      tile.applySubtree(
        Subtree.parse(
          bytes,
          octree: tile.implicit!.tiling.isOctree,
          external: external,
        ),
      );
    }
    if (tile.hasExternalTileset) {
      final uri = tile.contentUris.first;
      final nested = parseTileset(
        _json(await _get(uri, headers: headersFor(uri), optional: false), uri),
        uri,
        parentTransform: tile.transform,
        parentAdditive: tile.additive,
        parent: tile,
      );
      if (nested != null) _add(() => _visit(nested, server, headers));
      return;
    }
    for (final uri in tile.contentUris) {
      if (!_add(() => _get(uri, headers: headersFor(uri)))) return;
    }
    // Finer tiles only while this one is coarser than asked for.
    if (tile.geometricError > detail) {
      for (final child in tile.children) {
        if (!_add(() => _visit(child, server, headers))) return;
      }
    }
  }
}
