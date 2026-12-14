import 'package:flutter/foundation.dart';

import '../geo/tile_id.dart';

/// Makes the bytes of a tile without a server: see
/// [VectorTileSource.memory]. Returns null for a tile with nothing in it.
typedef TileProvider = Future<Uint8List?> Function(TileId tile);

/// Where map tiles are downloaded from.
///
/// Either a [TileJSON](https://github.com/mapbox/tilejson-spec) document that
/// describes the tile set, or a tile URL template used directly. Use
/// [VectorTileSource] for vector tiles and [RasterTileSource] for image
/// tiles.
///
/// A URL template may contain these placeholders:
///
/// * `{z}`, `{x}`, `{y}`: the tile address.
/// * `{-y}`: the row counted from the south, for TMS servers.
/// * `{s}`: one of [subdomains], to spread requests over several hosts.
/// * `{r}`: `@2x` on high-density screens, nothing otherwise.
@immutable
abstract class TileSource {
  /// Const constructor for subclasses.
  const TileSource({
    required this.tileJsonUrl,
    required this.urlTemplate,
    required this.minZoom,
    required this.maxZoom,
    this.attribution,
    this.headers = const {},
    this.subdomains = const [],
    this.provider,
  });

  /// Makes the tiles of a source that has no server; null for a source that
  /// downloads them.
  final TileProvider? provider;

  /// The TileJSON URL, or null for a source made from a URL template.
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

  /// Extra HTTP headers sent with every request (an API key, for example, or
  /// a `User-Agent` that names your app).
  final Map<String, String> headers;

  /// The values the `{s}` placeholder of the URL template cycles through.
  final List<String> subdomains;

  @override
  bool operator ==(Object other) =>
      other is TileSource &&
      other.runtimeType == runtimeType &&
      other.tileJsonUrl == tileJsonUrl &&
      other.urlTemplate == urlTemplate &&
      other.minZoom == minZoom &&
      other.maxZoom == maxZoom &&
      other.attribution == attribution &&
      other.provider == provider &&
      mapEquals(other.headers, headers) &&
      listEquals(other.subdomains, subdomains);

  @override
  int get hashCode => Object.hash(
    runtimeType,
    tileJsonUrl,
    urlTemplate,
    minZoom,
    maxZoom,
    attribution,
  );
}

/// Where vector tiles (Mapbox Vector Tile format) are downloaded from.
class VectorTileSource extends TileSource {
  /// A tile set described by the TileJSON document at [url]. The tile URL
  /// template, zoom range and attribution are read from it.
  const VectorTileSource.tileJson(
    String url, {
    super.attribution,
    super.headers,
  }) : super(tileJsonUrl: url, urlTemplate: null, minZoom: 0, maxZoom: 14);

  /// Tiles fetched from [urlTemplate], in which `{z}`, `{x}` and `{y}` are
  /// replaced by the tile address.
  const VectorTileSource.xyz(
    String urlTemplate, {
    super.minZoom = 0,
    super.maxZoom = 14,
    super.attribution,
    super.headers,
    super.subdomains,
  }) : super(tileJsonUrl: null, urlTemplate: urlTemplate);

  /// Tiles that [provider] makes in memory, in the Mapbox Vector Tile
  /// format: for data of your own. `MapData` is such a source, made from
  /// GeoJSON or from features.
  const VectorTileSource.memory(
    TileProvider provider, {
    super.minZoom = 0,
    super.maxZoom = 14,
    super.attribution,
  }) : super(tileJsonUrl: null, urlTemplate: null, provider: provider);
}

/// Where raster tiles (PNG, JPEG or WebP images) are downloaded from.
///
/// Ready-made sources for OpenStreetMap based maps live in `RasterSources`.
///
/// ```dart
/// const RasterTileSource.xyz(
///   'https://tiles.example.com/{z}/{x}/{y}.png?key=...',
///   maxZoom: 18,
///   attribution: '© Example',
/// )
/// ```
class RasterTileSource extends TileSource {
  /// A tile set described by the TileJSON document at [url]. The tile URL
  /// template, zoom range and attribution are read from it.
  const RasterTileSource.tileJson(
    String url, {
    this.tileSize = 256,
    super.attribution,
    super.headers,
  }) : super(tileJsonUrl: url, urlTemplate: null, minZoom: 0, maxZoom: 19);

  /// Tiles fetched from [urlTemplate]; see [TileSource] for its
  /// placeholders.
  const RasterTileSource.xyz(
    String urlTemplate, {
    super.minZoom = 0,
    super.maxZoom = 19,
    this.tileSize = 256,
    super.attribution,
    super.headers,
    super.subdomains,
  }) : super(tileJsonUrl: null, urlTemplate: urlTemplate);

  const RasterTileSource._({
    required super.tileJsonUrl,
    required super.urlTemplate,
    required super.minZoom,
    required super.maxZoom,
    required this.tileSize,
    super.attribution,
    super.headers,
    super.subdomains,
  });

  /// The side of a tile on screen at its own zoom level, in logical pixels:
  /// 256 for classic "slippy map" tiles, 512 for tiles cut on the vector
  /// tile grid. This is about the grid, not the image: a `@2x` image of a
  /// 256 tile is 512 pixels wide and still has a tile size of 256.
  final int tileSize;

  /// A copy of this source with some fields replaced. [headers] are added to
  /// the existing ones.
  RasterTileSource copyWith({
    String? attribution,
    Map<String, String>? headers,
    int? minZoom,
    int? maxZoom,
  }) => RasterTileSource._(
    tileJsonUrl: tileJsonUrl,
    urlTemplate: urlTemplate,
    minZoom: minZoom ?? this.minZoom,
    maxZoom: maxZoom ?? this.maxZoom,
    tileSize: tileSize,
    attribution: attribution ?? this.attribution,
    headers: headers == null ? this.headers : {...this.headers, ...headers},
    subdomains: subdomains,
  );

  @override
  bool operator ==(Object other) =>
      super == other && other is RasterTileSource && other.tileSize == tileSize;

  @override
  int get hashCode => Object.hash(super.hashCode, tileSize);
}
