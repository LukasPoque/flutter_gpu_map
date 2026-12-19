import 'package:flutter/services.dart' show MouseCursor, SystemMouseCursors;
import 'package:http/http.dart' as http;

import '../camera/map_controller.dart';
import '../data/map_data.dart';
import '../render/vector_tile_renderer.dart';
import '../style/map_style.dart';
import '../style/map_styles.dart';
import 'map_floor_controller.dart';
import 'map_hit.dart';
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
    this.onTap,
    this.onHover,
    this.cursor,
    this.floors,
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

  /// Called when the user taps something this layer draws: a road, a
  /// building, a place name, with the feature of the map that it is and
  /// its properties. The topmost thing under the finger gets the tap;
  /// `GpuMap.onTap` is called as well.
  final void Function(MapFeatureHit hit)? onTap;

  /// Called while the mouse moves over something this layer draws (on the
  /// web and on desktops), with what it is over, and once with null when
  /// it leaves. Each layer hears of its own features, whatever lies above
  /// them.
  final void Function(MapFeatureHit? hit)? onHover;

  /// The mouse cursor over what this layer draws. Left out, it is a hand
  /// ([SystemMouseCursors.click]) for a layer that takes taps.
  final MouseCursor? cursor;

  /// The floors of a building map: the layer tells this controller the
  /// levels of the features in its tiles in view (read from the property
  /// [MapFloorController.key]), for a floor switcher. When its level
  /// changes, the layer takes [effectiveStyle] again, which an
  /// `IndoorLayer` makes for that level; the tiles are not downloaded again.
  ///
  /// For a style of your own, filter by the level with `Filter.onLevel`
  /// and build the layer again when the level changes.
  final MapFloorController? floors;

  /// For a layer that draws data of the app's own: that data.
  MapData? get mapData => null;

  @override
  bool get handlesTaps => onTap != null;

  @override
  void handleTap(MapHit hit, MapController controller) {
    if (hit is MapFeatureHit) onTap?.call(hit);
  }

  @override
  bool get handlesHover => onHover != null || cursor != null || handlesTaps;

  @override
  void handleHover(MapHit? hit, MapController controller) {
    if (hit == null || hit is MapFeatureHit) {
      onHover?.call(hit as MapFeatureHit?);
    }
  }

  @override
  MouseCursor get hoverCursor =>
      cursor ?? (handlesTaps ? SystemMouseCursors.click : MouseCursor.defer);

  /// The style in effect.
  MapStyle get effectiveStyle => style ?? MapStyles.openFreeMap();

  @override
  MapLayerRenderer createRenderer() => VectorTileRenderer(this);
}
