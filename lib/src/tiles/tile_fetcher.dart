import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../geo/tile_id.dart';
import 'gunzip.dart';
import 'tile_source.dart';

/// A [VectorTileSource] with its TileJSON document (if any) read: everything
/// needed to request tiles.
class ResolvedTileSource {
  /// Creates a resolved source.
  ResolvedTileSource({
    required this.urlTemplates,
    required this.minZoom,
    required this.maxZoom,
    required this.headers,
    this.attribution,
  });

  /// Tile URL templates with `{z}`, `{x}` and `{y}` placeholders. Requests
  /// are spread across them.
  final List<String> urlTemplates;

  /// The lowest zoom with tiles.
  final int minZoom;

  /// The highest zoom with tiles.
  final int maxZoom;

  /// Extra HTTP headers for every request.
  final Map<String, String> headers;

  /// The credit line, with HTML tags removed.
  final String? attribution;

  /// The URL of [tile].
  Uri urlFor(TileId tile) {
    final template = urlTemplates[(tile.x + tile.y) % urlTemplates.length];
    return Uri.parse(
      template
          .replaceAll('{z}', '${tile.z}')
          .replaceAll('{x}', '${tile.x}')
          .replaceAll('{y}', '${tile.y}'),
    );
  }
}

/// Thrown when a tile or TileJSON request fails.
class TileFetchException implements Exception {
  /// Creates an exception for [uri].
  TileFetchException(this.uri, this.message);

  /// The request that failed.
  final Uri uri;

  /// What went wrong.
  final String message;

  @override
  String toString() => 'TileFetchException: $message ($uri)';
}

/// Downloads TileJSON documents and vector tiles.
class TileFetcher {
  /// Creates a fetcher. Pass [client] to share or customize the HTTP client;
  /// the fetcher only closes a client it created itself.
  TileFetcher({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  bool _closed = false;

  /// Reads the TileJSON of [source], or wraps its URL template.
  Future<ResolvedTileSource> resolve(VectorTileSource source) async {
    final template = source.urlTemplate;
    if (template != null) {
      return ResolvedTileSource(
        urlTemplates: [template],
        minZoom: source.minZoom,
        maxZoom: source.maxZoom,
        headers: source.headers,
        attribution: _plainText(source.attribution),
      );
    }
    final uri = Uri.parse(source.tileJsonUrl!);
    final response = await _client.get(uri, headers: source.headers);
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
      minZoom: (json['minzoom'] as num?)?.toInt() ?? 0,
      maxZoom: (json['maxzoom'] as num?)?.toInt() ?? 14,
      headers: source.headers,
      attribution: _plainText(
        source.attribution ?? json['attribution'] as String?,
      ),
    );
  }

  /// Downloads [tile]. Returns null when the server has no data there (an
  /// empty ocean tile, for example).
  Future<Uint8List?> fetch(ResolvedTileSource source, TileId tile) async {
    final uri = source.urlFor(tile);
    final response = await _client.get(uri, headers: source.headers);
    switch (response.statusCode) {
      case 200:
        final bytes = response.bodyBytes;
        if (bytes.isEmpty) return null;
        // Some servers store tiles gzipped without declaring it.
        if (bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
          return gunzip(bytes);
        }
        return bytes;
      case 204 || 404:
        return null;
      default:
        throw TileFetchException(uri, 'HTTP ${response.statusCode}');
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
