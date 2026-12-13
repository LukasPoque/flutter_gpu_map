import 'tile_source.dart';

const _osm = '© OpenStreetMap contributors';

/// The route networks drawn by [RasterSources.waymarkedTrails].
enum TrailKind {
  /// Signposted hiking and walking routes.
  hiking,

  /// Signposted cycling routes.
  cycling,

  /// Mountain bike routes.
  mtb,

  /// Horse riding routes.
  riding,

  /// Inline skating routes.
  skating,

  /// Ski slopes and nordic trails.
  slopes,
}

/// Ready-made [RasterTileSource]s for maps drawn from OpenStreetMap data.
///
/// ```dart
/// GpuMap(layers: const [RasterTileLayer(source: RasterSources.openTopoMap)])
/// ```
///
/// These are free community servers, each with a usage policy: light use
/// only, no bulk downloads, and a `User-Agent` that names your app. Before
/// shipping, read the policy and send your own identification:
///
/// ```dart
/// RasterSources.osm.copyWith(headers: {'User-Agent': 'com.example.myapp'})
/// ```
///
/// For anything with real traffic use a commercial or self-hosted server
/// through [RasterTileSource.xyz].
abstract final class RasterSources {
  /// The standard OpenStreetMap map ("OSM Carto").
  /// [Usage policy](https://operations.osmfoundation.org/policies/tiles/).
  static const osm = RasterTileSource.xyz(
    'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    maxZoom: 19,
    attribution: _osm,
  );

  /// The Humanitarian OpenStreetMap Team style, hosted by OpenStreetMap
  /// France.
  static const osmHumanitarian = RasterTileSource.xyz(
    'https://{s}.tile.openstreetmap.fr/hot/{z}/{x}/{y}.png',
    subdomains: ['a', 'b', 'c'],
    maxZoom: 19,
    attribution:
        '$_osm, Tiles style by Humanitarian OpenStreetMap Team '
        'hosted by OpenStreetMap France',
  );

  /// OpenTopoMap: a topographic map with contour lines and hill shading.
  /// [Usage](https://opentopomap.org/about).
  static const openTopoMap = RasterTileSource.xyz(
    'https://{s}.tile.opentopomap.org/{z}/{x}/{y}.png',
    subdomains: ['a', 'b', 'c'],
    maxZoom: 17,
    attribution: 'Map data: $_osm, SRTM | Map style: © OpenTopoMap (CC-BY-SA)',
  );

  /// CyclOSM: a map for cyclists, with cycle ways, routes and bike parking.
  /// [Usage](https://www.cyclosm.org/).
  static const cyclOsm = RasterTileSource.xyz(
    'https://{s}.tile-cyclosm.openstreetmap.fr/cyclosm/{z}/{x}/{y}.png',
    subdomains: ['a', 'b', 'c'],
    maxZoom: 20,
    attribution: '$_osm | CyclOSM, hosted by OpenStreetMap France',
  );

  /// CyclOSM Lite: only the cycling infrastructure of [cyclOsm] on a
  /// transparent background, to put on top of another map.
  static const cyclOsmLite = RasterTileSource.xyz(
    'https://{s}.tile-cyclosm.openstreetmap.fr/cyclosm-lite/{z}/{x}/{y}.png',
    subdomains: ['a', 'b', 'c'],
    maxZoom: 20,
    attribution: '$_osm | CyclOSM, hosted by OpenStreetMap France',
  );

  /// Signposted routes of one [kind] on a transparent background, to put on
  /// top of another map. From [Waymarked Trails](https://waymarkedtrails.org).
  static RasterTileSource waymarkedTrails(TrailKind kind) =>
      RasterTileSource.xyz(
        'https://tile.waymarkedtrails.org/${kind.name}/{z}/{x}/{y}.png',
        maxZoom: 18,
        attribution: '$_osm | © waymarkedtrails.org (CC-BY-SA)',
      );

  /// A [Thunderforest](https://www.thunderforest.com) map, which needs an
  /// [apiKey]. [style] is one of `cycle` (OpenCycleMap), `outdoors`,
  /// `landscape`, `transport`, `transport-dark`, `atlas`, `neighbourhood`,
  /// `mobile-atlas`, `pioneer` or `spinal-map`.
  static RasterTileSource thunderforest({
    required String apiKey,
    String style = 'cycle',
  }) => RasterTileSource.xyz(
    'https://{s}.tile.thunderforest.com/$style/{z}/{x}/{y}{r}.png'
    '?apikey=${Uri.encodeQueryComponent(apiKey)}',
    subdomains: const ['a', 'b', 'c'],
    maxZoom: 22,
    attribution: 'Maps © Thunderforest, Data $_osm',
  );
}
