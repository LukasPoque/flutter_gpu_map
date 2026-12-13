import 'dart:ui' show Color;

import 'package:http/http.dart' as http;

import '../render/contour_renderer.dart';
import '../terrain/map_terrain.dart';
import 'map_layer.dart';

/// Draws contour lines: lines of equal height, the way a topographic map
/// shows the shape of the land.
///
/// The lines are computed from elevation tiles and stay sharp at any zoom.
/// Put the layer on top of the map it belongs on; together with a
/// `HillshadeLayer` it turns any map into a topographic one.
///
/// ```dart
/// GpuMap(
///   layers: const [VectorTileLayer(), HillshadeLayer(), ContourLayer()],
/// )
/// ```
class ContourLayer extends MapLayer {
  /// Creates a contour layer.
  const ContourLayer({
    this.source = ElevationSources.terrarium,
    this.interval,
    this.majorEvery = 5,
    this.color = const Color(0x99A0672C),
    this.majorColor = const Color(0xCC8A5520),
    this.width = 0.8,
    this.majorWidth = 1.5,
    this.opacity = 1,
    this.minZoom = 9,
    this.httpClient,
  }) : assert(interval == null || interval > 0),
       assert(opacity >= 0 && opacity <= 1);

  /// The elevation data the lines are traced from.
  final ElevationSource source;

  /// The height between two neighboring lines, in meters. Null (the
  /// default) picks one that suits the zoom: 500 m on a map of a mountain
  /// range down to 20 m on a hiking map.
  final double? interval;

  /// Every this many lines one is drawn as a major line ([majorColor],
  /// [majorWidth]). 0 draws no major lines.
  final int majorEvery;

  /// The color of ordinary lines.
  final Color color;

  /// The color of major lines.
  final Color majorColor;

  /// The stroke width of ordinary lines in logical pixels.
  final double width;

  /// The stroke width of major lines in logical pixels.
  final double majorWidth;

  /// How opaque the layer is, from 0 (invisible) to 1.
  final double opacity;

  /// The layer is hidden below this camera zoom, where the lines would be
  /// too crowded to read.
  final double minZoom;

  /// The HTTP client for tile requests. The layer does not close a client it
  /// was given.
  final http.Client? httpClient;

  @override
  MapLayerRenderer createRenderer() => ContourRenderer(this);
}
