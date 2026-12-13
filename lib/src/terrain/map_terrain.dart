import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../tiles/tile_source.dart';

/// How an elevation tile stores heights in the colors of its pixels.
enum ElevationEncoding {
  /// Mapzen Terrarium: `red * 256 + green + blue / 256 - 32768` meters.
  terrarium,

  /// Mapbox Terrain-RGB (also MapTiler):
  /// `-10000 + (red * 65536 + green * 256 + blue) * 0.1` meters.
  mapbox,
}

/// Where elevation tiles (a digital elevation model as PNG or WebP images)
/// are downloaded from.
class ElevationSource extends TileSource {
  /// A tile set described by the TileJSON document at [url].
  const ElevationSource.tileJson(
    String url, {
    this.encoding = ElevationEncoding.mapbox,
    super.attribution,
    super.headers,
  }) : super(tileJsonUrl: url, urlTemplate: null, minZoom: 0, maxZoom: 12);

  /// Tiles fetched from [urlTemplate]; see [TileSource] for its
  /// placeholders.
  const ElevationSource.xyz(
    String urlTemplate, {
    this.encoding = ElevationEncoding.terrarium,
    super.minZoom = 0,
    super.maxZoom = 12,
    super.attribution,
    super.headers,
    super.subdomains,
  }) : super(tileJsonUrl: null, urlTemplate: urlTemplate);

  /// How heights are stored in the tiles.
  final ElevationEncoding encoding;

  @override
  bool operator ==(Object other) =>
      super == other && other is ElevationSource && other.encoding == encoding;

  @override
  int get hashCode => Object.hash(super.hashCode, encoding);
}

/// Ready-made [ElevationSource]s.
abstract final class ElevationSources {
  /// The Mapzen terrain tiles in the AWS Open Data program: the whole world,
  /// free and without a key. See the
  /// [data sources](https://github.com/tilezen/joerd/blob/master/docs/attribution.md)
  /// for the credits its license asks for.
  static const terrarium = ElevationSource.xyz(
    'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png',
    maxZoom: 13,
    attribution: 'Terrain: Mapzen, AWS Terrain Tiles',
  );
}

/// Gives a `GpuMap` a ground with real heights: mountains rise and valleys
/// sink when the camera is tilted, and everything on the map follows them.
///
/// ```dart
/// GpuMap(
///   terrain: const MapTerrain(),
///   initialCamera: const MapCamera(
///     center: LatLng(47.42, 10.98),
///     zoom: 12,
///     pitch: 60,
///   ),
/// )
/// ```
@immutable
class MapTerrain {
  /// Creates a terrain description.
  const MapTerrain({
    this.source = ElevationSources.terrarium,
    this.exaggeration = 1,
    this.minElevation = 0,
  }) : assert(exaggeration >= 0);

  /// Where the heights come from.
  final ElevationSource source;

  /// How much taller than life the terrain is drawn. 1 is true to scale.
  final double exaggeration;

  /// Heights below this many meters are raised to it. Some elevation data,
  /// the default source included, also holds the sea floor; the default of 0
  /// keeps the sea flat. Lower it to show land below sea level.
  final double minElevation;

  @override
  bool operator ==(Object other) =>
      other is MapTerrain &&
      other.source == source &&
      other.exaggeration == exaggeration &&
      other.minElevation == minElevation;

  @override
  int get hashCode => Object.hash(source, exaggeration, minElevation);
}

/// The ground of a map with [MapTerrain], for placing things on it.
abstract interface class MapTerrainSurface {
  /// The height of the ground at [position] as the map draws it, in meters
  /// (including [MapTerrain.exaggeration]). 0 where the heights are not
  /// loaded yet.
  double elevationAt(LatLng position);
}
