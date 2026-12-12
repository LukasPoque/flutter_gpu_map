import 'package:flutter/foundation.dart';

/// Where vector tiles are downloaded from.
///
/// Either a [TileJSON](https://github.com/mapbox/tilejson-spec) document that
/// describes the tile set, or a tile URL template used directly.
@immutable
class VectorTileSource {
  /// A tile set described by the TileJSON document at [url]. The tile URL
  /// template, zoom range and attribution are read from it.
  const VectorTileSource.tileJson(
    String url, {
    this.attribution,
    this.headers = const {},
  }) : tileJsonUrl = url,
       urlTemplate = null,
       minZoom = 0,
       maxZoom = 14;

  /// Tiles fetched from [urlTemplate], in which `{z}`, `{x}` and `{y}` are
  /// replaced by the tile address.
  const VectorTileSource.xyz(
    String this.urlTemplate, {
    this.minZoom = 0,
    this.maxZoom = 14,
    this.attribution,
    this.headers = const {},
  }) : tileJsonUrl = null;

  /// The TileJSON URL, or null for an [VectorTileSource.xyz] source.
  final String? tileJsonUrl;

  /// The tile URL template, or null until a TileJSON source is resolved.
  final String? urlTemplate;

  /// The lowest zoom the source has tiles for.
  final int minZoom;

  /// The highest zoom the source has tiles for. Closer zooms reuse (overzoom)
  /// these tiles.
  final int maxZoom;

  /// The credit line to show on the map. A TileJSON source falls back to the
  /// attribution in its document. HTML tags are stripped for display.
  final String? attribution;

  /// Extra HTTP headers sent with every request (an API key, for example).
  final Map<String, String> headers;

  @override
  bool operator ==(Object other) =>
      other is VectorTileSource &&
      other.tileJsonUrl == tileJsonUrl &&
      other.urlTemplate == urlTemplate &&
      other.minZoom == minZoom &&
      other.maxZoom == maxZoom &&
      other.attribution == attribution &&
      mapEquals(other.headers, headers);

  @override
  int get hashCode =>
      Object.hash(tileJsonUrl, urlTemplate, minZoom, maxZoom, attribution);
}
