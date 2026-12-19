import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../geo/tile_id.dart';
import 'gunzip.dart';
import 'ogc_services.dart';
import 'tile_source.dart';

/// A [TileSource] with its TileJSON document (if any) read: everything
/// needed to request tiles.
class ResolvedTileSource {
  /// Creates a resolved source.
  ResolvedTileSource({
    required this.urlTemplates,
    required this.minZoom,
    required this.maxZoom,
    required this.headers,
    this.subdomains = const [],
    this.attribution,
    this.provider,
  });

  /// Makes the tiles of a source without a server, or null.
  final TileProvider? provider;

  /// Tile URL templates with `{z}`, `{x}` and `{y}` placeholders. Requests
  /// are spread across them.
  final List<String> urlTemplates;

  /// The lowest zoom with tiles.
  final int minZoom;

  /// The highest zoom with tiles.
  final int maxZoom;

  /// Extra HTTP headers for every request.
  final Map<String, String> headers;

  /// The values of the `{s}` placeholder.
  final List<String> subdomains;

  /// The credit line, with HTML tags removed.
  final String? attribution;

  /// The URL of [tile]. With [highDpi] the `{r}` placeholder asks for a
  /// double-resolution image.
  Uri urlFor(TileId tile, {bool highDpi = false}) {
    final spread = tile.x + tile.y;
    var url = urlTemplates[spread % urlTemplates.length]
        .replaceAll('{z}', '${tile.z}')
        .replaceAll('{x}', '${tile.x}')
        .replaceAll('{y}', '${tile.y}')
        .replaceAll('{-y}', '${(1 << tile.z) - 1 - tile.y}')
        .replaceAll('{r}', highDpi ? '@2x' : '');
    if (subdomains.isNotEmpty) {
      url = url.replaceAll('{s}', subdomains[spread % subdomains.length]);
    }
    if (url.contains(bboxPlaceholder)) {
      url = url.replaceAll(bboxPlaceholder, bboxEpsg3857(tile));
    }
    return Uri.parse(url);
  }
}

/// Thrown when a tile or TileJSON request fails.
class TileFetchException implements Exception {
  /// Creates an exception for [uri].
  TileFetchException(this.uri, this.message);

  /// The request that failed, keys in its query included: print the
  /// exception rather than this.
  final Uri uri;

  /// What went wrong.
  final String message;

  /// The text of the exception names [uri] without its query and user
  /// information, where keys and tokens are.
  @override
  String toString() {
    final shown = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    );
    return 'TileFetchException: $message ($shown)';
  }
}

/// Downloads TileJSON documents and tiles.
class TileFetcher {
  /// Creates a fetcher. Pass [client] to share or customize the HTTP client;
  /// the fetcher only closes a client it created itself.
  TileFetcher({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  bool _closed = false;

  /// The `User-Agent` sent when a source sets none. Tile servers ask for
  /// one that is not a library default; apps should still send their own.
  static const String defaultUserAgent = 'flutter_gpu_map';

  /// [headers] with a `User-Agent`, where the platform lets us set one.
  static Map<String, String> _withUserAgent(Map<String, String> headers) {
    if (kIsWeb) return headers;
    for (final name in headers.keys) {
      if (name.toLowerCase() == 'user-agent') return headers;
    }
    return {...headers, 'User-Agent': defaultUserAgent};
  }

  /// Reads the TileJSON of [source], or wraps its URL template.
  Future<ResolvedTileSource> resolve(TileSource source) async {
    final headers = _withUserAgent(source.headers);
    final provider = source.provider;
    if (provider != null) {
      return ResolvedTileSource(
        urlTemplates: const [],
        minZoom: source.minZoom,
        maxZoom: source.maxZoom,
        headers: const {},
        attribution: _plainText(source.attribution),
        provider: provider,
      );
    }
    final template = source.urlTemplate;
    if (template != null) {
      return ResolvedTileSource(
        urlTemplates: [template],
        minZoom: source.minZoom,
        maxZoom: source.maxZoom,
        headers: headers,
        subdomains: source.subdomains,
        attribution: _plainText(source.attribution),
      );
    }
    final uri = Uri.parse(source.tileJsonUrl!);
    final response = await _get(uri, headers);
    if (response.statusCode != 200) {
      throw TileFetchException(uri, 'HTTP ${response.statusCode}');
    }
    final Object? json = jsonDecode(utf8.decode(response.bodyBytes));
    if (json is! Map<String, dynamic>) {
      throw TileFetchException(uri, 'not a TileJSON document');
    }
    final tiles = json['tiles'];
    if (tiles is! List || tiles.isEmpty) {
      throw TileFetchException(uri, 'TileJSON lists no tile URLs');
    }
    return ResolvedTileSource(
      urlTemplates: [
        // Templates may be relative to the document. Uri.resolve would
        // percent-encode the braces, so only resolve when needed.
        for (final t in tiles.cast<String>())
          t.contains('://') ? t : Uri.decodeFull(uri.resolve(t).toString()),
      ],
      minZoom: (json['minzoom'] as num?)?.toInt() ?? source.minZoom,
      maxZoom: (json['maxzoom'] as num?)?.toInt() ?? source.maxZoom,
      headers: headers,
      subdomains: source.subdomains,
      attribution: _plainText(
        source.attribution ?? json['attribution'] as String?,
      ),
    );
  }

  /// Downloads [tile]. Returns null when the server has no data there (an
  /// empty ocean tile, a tile outside the area of a WMTS layer). See
  /// [ResolvedTileSource.urlFor] for [highDpi].
  Future<Uint8List?> fetch(
    ResolvedTileSource source,
    TileId tile, {
    bool highDpi = false,
  }) async {
    final provider = source.provider;
    if (provider != null) return provider(tile);
    final uri = source.urlFor(tile, highDpi: highDpi);
    final response = await _get(uri, source.headers);
    final bytes = response.bodyBytes;
    // A text where a tile should be: what OGC services (WMS, WMTS) send to
    // report an error, WMS servers with the status 200.
    final text = isMarkup(bytes);
    final code = text ? exceptionCode(bytes) : null;
    if (code == 'TileOutOfRange') return null;
    switch (response.statusCode) {
      case 200:
        if (bytes.isEmpty) return null;
        if (text) {
          throw TileFetchException(
            uri,
            code == null
                ? 'a text instead of a tile'
                : 'the server reports $code',
          );
        }
        // Some servers store tiles gzipped without declaring it.
        if (bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
          return gunzip(bytes);
        }
        return bytes;
      case 204 || 404:
        return null;
      default:
        throw TileFetchException(
          uri,
          'HTTP ${response.statusCode}${code == null ? '' : ' ($code)'}',
        );
    }
  }

  /// Asks for [uri]. A failed connection is a [TileFetchException], whose
  /// text does not show the keys in the address.
  Future<http.Response> _get(Uri uri, Map<String, String> headers) async {
    try {
      return await _client.get(uri, headers: headers);
    } on http.ClientException catch (error) {
      throw TileFetchException(uri, error.message);
    }
  }

  /// Whether [close] was called.
  bool get isClosed => _closed;

  /// Releases the HTTP client.
  void close() {
    _closed = true;
    if (_ownsClient) _client.close();
  }
}

final _tags = RegExp('<[^>]*>');

String? _plainText(String? html) {
  if (html == null) return null;
  final text = html
      .replaceAll(_tags, '')
      .replaceAll('&copy;', '©')
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return text.isEmpty ? null : text;
}
