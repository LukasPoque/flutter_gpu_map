import 'package:flutter/foundation.dart';

import '../geo/tile_id.dart';
import 'ogc_services.dart';
import 'pmtiles.dart';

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
/// * `{bbox-epsg-3857}`: the bounding box of the tile in Web Mercator
///   meters, `minx,miny,maxx,maxy`, for WMS servers.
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
    this.archive,
  });

  /// Makes the tiles of a source that has no server; null for a source that
  /// downloads them.
  final TileProvider? provider;

  /// The PMTiles archive the tiles are read from; null for other sources.
  final PMTilesArchive? archive;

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
      other.archive == archive &&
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
    archive,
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

  /// Tiles that [provider] makes in memory or reads, in the Mapbox Vector
  /// Tile format: for data of your own, or from an MBTiles file or a
  /// database (see the README for an MBTiles reader). Gzipped tiles are
  /// unpacked. `MapData` is such a source, made from GeoJSON or from
  /// features.
  const VectorTileSource.memory(
    TileProvider provider, {
    super.minZoom = 0,
    super.maxZoom = 14,
    super.attribution,
  }) : super(tileJsonUrl: null, urlTemplate: null, provider: provider);

  /// Tiles read from a [PMTiles](https://docs.protomaps.com/pmtiles/)
  /// archive: one file on a server, read in parts, or on the device. See
  /// [PMTilesArchive]. The zoom levels come from the archive, and so does
  /// the credit line unless [attribution] is given. [headers] are sent
  /// with every request to the server.
  const VectorTileSource.pmtiles(
    PMTilesArchive archive, {
    super.attribution,
    super.headers,
  }) : super(
         tileJsonUrl: null,
         urlTemplate: null,
         minZoom: 0,
         maxZoom: 14,
         archive: archive,
       );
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

  /// Images from a [WMS](https://www.ogc.org/standards/wms/) server: one
  /// GetMap request per map tile, in EPSG:3857 (Web Mercator), with the
  /// bounding box of the tile.
  ///
  /// ```dart
  /// const RasterTileSource.wms(
  ///   'https://maps.example.com/wms',
  ///   layers: ['roads', 'rivers'],
  ///   attribution: '© Example',
  /// )
  /// ```
  ///
  /// [url] is the address of the service, as its capabilities name it. Its
  /// own query is kept (a key, a `map` parameter), except for parameters
  /// the source sets itself. The server has to offer the [layers] in
  /// EPSG:3857; servers that know only other projections cannot be used.
  ///
  /// * [styles]: one style per layer; empty (the default) for the default
  ///   styles.
  /// * [format]: the image format, `image/png` by default; `image/jpeg`
  ///   for photos.
  /// * [transparent]: whether the image is transparent where there is no
  ///   data (default true), to lie on top of another map.
  /// * [version]: `1.3.0` (the default) or `1.1.1`, which names the
  ///   projection with `SRS` instead of `CRS`.
  /// * [parameters]: more query parameters, such as `TIME` or `DPI`. A
  ///   parameter of the same name replaces the one the source sets.
  /// * [tileSize]: the side of a tile in logical pixels and of each image
  ///   in pixels, 256 by default.
  /// * [minZoom], [maxZoom]: the zoom levels to ask the server for, 0 to 19
  ///   by default. A WMS draws any scale: raise [maxZoom] for sharp images
  ///   closer in.
  /// * [subdomains]: the values of a `{s}` placeholder in [url].
  const factory RasterTileSource.wms(
    String url, {
    required List<String> layers,
    List<String> styles,
    String format,
    bool transparent,
    String version,
    Map<String, String> parameters,
    int minZoom,
    int maxZoom,
    int tileSize,
    String? attribution,
    Map<String, String> headers,
    List<String> subdomains,
  }) = _WmsTileSource;

  /// Tiles from a [WMTS](https://www.ogc.org/standards/wmts/) server whose
  /// tile matrix set is Web Mercator: `GoogleMapsCompatible`, or another
  /// name for the same grid (`EPSG:3857`, `WebMercatorQuad`), where tile
  /// matrix `z` has `2^z` by `2^z` tiles. Other projections cannot be used.
  ///
  /// A [url] with `{TileMatrix}`, `{TileRow}` and `{TileCol}` is a RESTful
  /// template, as the `ResourceURL` of the capabilities gives it; `{Style}`,
  /// `{TileMatrixSet}` and `{Layer}` in it are filled in too, and other
  /// placeholders, such as a dimension `{Time}`, from [parameters]:
  ///
  /// ```dart
  /// const RasterTileSource.wmts(
  ///   'https://tiles.example.com/wmts/{Layer}/{Style}/{TileMatrixSet}/'
  ///   '{TileMatrix}/{TileRow}/{TileCol}.png',
  ///   layer: 'roads',
  /// )
  /// ```
  ///
  /// Any other [url] is the address of the service, and the source sends
  /// GetTile requests in key-value pairs (KVP) to it:
  ///
  /// ```dart
  /// const RasterTileSource.wmts(
  ///   'https://tiles.example.com/wmts',
  ///   layer: 'roads',
  ///   tileMatrixSet: 'EPSG:3857',
  ///   tileMatrix: 'EPSG:3857:{z}',
  /// )
  /// ```
  ///
  /// * [layer]: the identifier of the layer.
  /// * [style]: the identifier of the style, `default` by default.
  /// * [tileMatrixSet]: the identifier of the tile matrix set,
  ///   `GoogleMapsCompatible` by default.
  /// * [tileMatrix]: the identifier of the tile matrix of a zoom level, with
  ///   `{z}` for the zoom: `{z}` by default, `EPSG:3857:{z}` for servers
  ///   that put the name of the set before it.
  /// * [format]: the image format of KVP requests, `image/png` by default.
  /// * [parameters]: more query parameters, such as a dimension (`TIME`).
  ///   In a RESTful template a parameter fills the placeholder of its name
  ///   instead (`{Time}`, the name in any case), encoded for a path.
  /// * [tileSize]: the side of a tile, 256 by default; 512 for tile matrix
  ///   sets of 512 pixel tiles.
  /// * [minZoom], [maxZoom]: the tile matrices the server has, 0 to 19 by
  ///   default.
  /// * [subdomains]: the values of a `{s}` placeholder in [url].
  ///
  /// A tile outside the area of the layer (`TileOutOfRange`) counts as a
  /// tile with nothing in it.
  const factory RasterTileSource.wmts(
    String url, {
    required String layer,
    String style,
    String tileMatrixSet,
    String tileMatrix,
    String format,
    Map<String, String> parameters,
    int minZoom,
    int maxZoom,
    int tileSize,
    String? attribution,
    Map<String, String> headers,
    List<String> subdomains,
  }) = _WmtsTileSource;

  /// Tiles that [provider] reads or makes, as PNG, JPEG or WebP images:
  /// from an MBTiles file, a database, or memory. Return null for a tile
  /// that has no image. See the README for an MBTiles reader.
  const RasterTileSource.memory(
    TileProvider provider, {
    super.minZoom = 0,
    super.maxZoom = 19,
    this.tileSize = 256,
    super.attribution,
  }) : super(tileJsonUrl: null, urlTemplate: null, provider: provider);

  /// Images read from a [PMTiles](https://docs.protomaps.com/pmtiles/)
  /// archive: one file on a server, read in parts, or on the device. See
  /// [PMTilesArchive]. The zoom levels come from the archive, and so does
  /// the credit line unless [attribution] is given. [tileSize] is not in
  /// the archive: 256 for classic tiles, 512 for tiles cut on the vector
  /// grid. [headers] are sent with every request to the server.
  const RasterTileSource.pmtiles(
    PMTilesArchive archive, {
    this.tileSize = 256,
    super.attribution,
    super.headers,
  }) : super(
         tileJsonUrl: null,
         urlTemplate: null,
         minZoom: 0,
         maxZoom: 19,
         archive: archive,
       );

  const RasterTileSource._({
    required super.tileJsonUrl,
    required super.urlTemplate,
    required super.minZoom,
    required super.maxZoom,
    required this.tileSize,
    super.attribution,
    super.headers,
    super.subdomains,
    super.provider,
    super.archive,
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
    provider: provider,
    archive: archive,
  );

  @override
  bool operator ==(Object other) =>
      super == other && other is RasterTileSource && other.tileSize == tileSize;

  @override
  int get hashCode => Object.hash(super.hashCode, tileSize);
}

// The URL templates of these two hold everything that tells two sources
// apart, so equality and hashing come from `TileSource`. The templates are
// made when asked for: a const constructor cannot build strings from lists
// and maps.

class _WmsTileSource extends RasterTileSource {
  const _WmsTileSource(
    this.url, {
    required this.layers,
    this.styles = const [],
    this.format = 'image/png',
    this.transparent = true,
    this.version = '1.3.0',
    this.parameters = const {},
    super.minZoom = 0,
    super.maxZoom = 19,
    super.tileSize = 256,
    super.attribution,
    super.headers,
    super.subdomains,
  }) : super._(tileJsonUrl: null, urlTemplate: null);

  final String url;
  final List<String> layers;
  final List<String> styles;
  final String format;
  final bool transparent;
  final String version;
  final Map<String, String> parameters;

  @override
  String get urlTemplate => wmsTemplate(
    url,
    layers: layers,
    styles: styles,
    format: format,
    transparent: transparent,
    version: version,
    tileSize: tileSize,
    parameters: parameters,
  );
}

class _WmtsTileSource extends RasterTileSource {
  const _WmtsTileSource(
    this.url, {
    required this.layer,
    this.style = 'default',
    this.tileMatrixSet = 'GoogleMapsCompatible',
    this.tileMatrix = '{z}',
    this.format = 'image/png',
    this.parameters = const {},
    super.minZoom = 0,
    super.maxZoom = 19,
    super.tileSize = 256,
    super.attribution,
    super.headers,
    super.subdomains,
  }) : super._(tileJsonUrl: null, urlTemplate: null);

  final String url;
  final String layer;
  final String style;
  final String tileMatrixSet;
  final String tileMatrix;
  final String format;
  final Map<String, String> parameters;

  @override
  String get urlTemplate => wmtsTemplate(
    url,
    layer: layer,
    style: style,
    tileMatrixSet: tileMatrixSet,
    tileMatrix: tileMatrix,
    format: format,
    parameters: parameters,
  );
}
