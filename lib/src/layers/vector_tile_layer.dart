import 'package:http/http.dart' as http;

import '../render/vector_tile_renderer.dart';
import '../style/map_style.dart';
import '../style/map_styles.dart';
import 'map_layer.dart';

/// A map drawn from vector tiles: land, water, roads, buildings and labels,
/// styled by a [MapStyle].
///
/// With no arguments it shows OpenStreetMap data from OpenFreeMap, with
/// buildings in 3D when the camera is tilted:
///
/// ```dart
/// GpuMap(layers: const [VectorTileLayer()])
/// ```
///
/// Pick another look or tile server through [style]:
///
/// ```dart
/// VectorTileLayer(style: MapStyles.openFreeMap(theme: MapTheme.dark))
/// VectorTileLayer(style: MapStyles.osm())
/// ```
class VectorTileLayer extends MapLayer {
  /// Creates a vector tile layer.
  const VectorTileLayer({
    this.style,
    this.httpClient,
    this.showLabels = true,
    this.labelsOnly = false,
    this.maxCachedTiles = 256,
  });

  /// What to draw and where the tiles come from. Defaults to
  /// [MapStyles.openFreeMap].
  ///
  /// Styles are compared by identity. The functions on [MapStyles] return
  /// the same object for the same arguments, so calling them inline in a
  /// build method is fine; build a custom [MapStyle] once and keep it.
  final MapStyle? style;

  /// The HTTP client for tile requests, to add caching or authentication.
  /// The layer does not close a client it was given.
  final http.Client? httpClient;

  /// Whether to draw the style's text labels (place and street names).
  final bool showLabels;

  /// Draws nothing but the labels and icons of the style: the names for a
  /// map whose ground is a picture or a 3D model, such as image tiles or
  /// Google's Photorealistic 3D Tiles.
  ///
  /// ```dart
  /// GpuMap(
  ///   layers: const [
  ///     Tiles3DLayer.google(apiKey: '...'),
  ///     VectorTileLayer(labelsOnly: true),
  ///   ],
  /// )
  /// ```
  ///
  /// Over a 3D Tiles layer that is the ground of the map
  /// (`Tiles3DLayer.isGround`) the labels stand on the surface of its
  /// models, and those behind a building or a hill are hidden.
  final bool labelsOnly;

  /// How many downloaded tiles to keep in memory.
  final int maxCachedTiles;

  /// The style in effect.
  MapStyle get effectiveStyle => style ?? MapStyles.openFreeMap();

  @override
  MapLayerRenderer createRenderer() => VectorTileRenderer(this);
}
