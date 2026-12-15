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
    this.labels = true,
    this.labelAllFromZoom = 16,
    this.labelSize = 11,
    this.labelColor = const Color(0xFF6E4318),
    this.labelHaloColor = const Color(0xFFFBF8F1),
    this.labelFontFamily,
    this.httpClient,
  }) : assert(interval == null || interval > 0),
       assert(opacity >= 0 && opacity <= 1);

  /// The elevation data the lines are traced from.
  final ElevationSource source;

  /// The height between two neighboring lines, in meters. Null (the
  /// default) picks one that suits the zoom: 500 m on a map of a mountain
  /// range, 20 m on a hiking map, 10 m from zoom 15 on.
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

  /// Whether the heights of the lines are written on them, in meters above
  /// sea level: on the major lines, or on all lines when there are no major
  /// ones ([majorEvery] is 0). The numbers follow their lines and make room
  /// for each other.
  final bool labels;

  /// From this camera zoom on, every line carries its height, not only the
  /// major ones: a close view shows few major lines, or none. The major
  /// lines keep the first claim on the room.
  final double labelAllFromZoom;

  /// The font size of the heights, in logical pixels.
  final double labelSize;

  /// The color of the heights.
  final Color labelColor;

  /// The color of the outline around the heights. It interrupts the line
  /// under a number, as on a printed map, so it should be close to the
  /// color of the map.
  final Color labelHaloColor;

  /// The font family of the heights, a font of your app or of the system.
  /// Null uses the font of the platform.
  final String? labelFontFamily;

  /// The HTTP client for tile requests. The layer does not close a client it
  /// was given.
  final http.Client? httpClient;

  @override
  MapLayerRenderer createRenderer() => ContourRenderer(this);
}
