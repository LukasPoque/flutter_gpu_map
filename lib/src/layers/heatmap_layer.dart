import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;

import '../geo/tile_id.dart';
import '../geometry/heatmap.dart';
import '../render/image_tile_layer.dart';
import '../style/filter.dart';
import '../style/zoom_value.dart';
import '../tiles/tile_source.dart';

/// Shows how dense the points of a vector tile layer lie, as colors on the
/// map: places where many points come together glow.
///
/// ```dart
/// GpuMap(
///   layers: const [
///     VectorTileLayer(),
///     HeatmapLayer(
///       source: VectorTileSource.tileJson('https://tiles.openfreemap.org/planet'),
///       sourceLayer: 'poi',
///     ),
///   ],
/// )
/// ```
///
/// Every point spreads its [weight] as a bell around itself that has faded
/// out [radius] pixels away; where the bells of many points add up to 1,
/// the map shows the last of [colors]. This is the heatmap of MapLibre
/// styles, painted once per tile: zoomed in further than the tiles of the
/// [source] go, the heat is magnified with the map instead of keeping its
/// radius on screen.
class HeatmapLayer extends ImageTileLayer {
  /// Creates a heatmap of the points in [sourceLayer] of [source].
  const HeatmapLayer({
    required this.source,
    required this.sourceLayer,
    this.filter,
    this.radius = const ZoomDouble(30),
    this.intensity = const ZoomDouble(1),
    this.weight = 1,
    this.weightProperty,
    this.weightStops,
    this.colors = defaultColors,
    this.heatOpacity = const ZoomDouble(1),
    this.minZoom = 0,
    this.maxZoom = 24,
    this.maxCachedTiles = 96,
    this.httpClient,
  });

  /// The colors of MapLibre's default heatmap: from nothing over blue,
  /// cyan, green and yellow to red.
  static const List<(double, Color)> defaultColors = [
    (0, Color(0x000000FF)),
    (0.1, Color(0xFF4169E1)),
    (0.3, Color(0xFF00FFFF)),
    (0.5, Color(0xFF00FF00)),
    (0.7, Color(0xFFFFFF00)),
    (1, Color(0xFFFF0000)),
  ];

  /// The vector tiles the points come from.
  final VectorTileSource source;

  /// The layer of the vector tiles whose points make the heat. Of lines
  /// and polygons every corner counts as a point.
  final String sourceLayer;

  /// Restricts the heat to matching features. Null takes all of them.
  final Filter? filter;

  /// How far the heat of a point reaches, in logical pixels.
  final ZoomDouble radius;

  /// Multiplies the heat of every point: raise it where points are few.
  final ZoomDouble intensity;

  /// How much one point counts. With [weightProperty] it is the factor the
  /// weight from that property is multiplied with.
  final double weight;

  /// The feature property a point's weight is read from (an earthquake's
  /// magnitude, say), or null when every point counts the same.
  final String? weightProperty;

  /// Maps the value of [weightProperty] to a weight, as stops of
  /// `value, weight` in rising order with straight lines between them.
  /// Null takes the value of the property as the weight.
  final List<(double, double)>? weightStops;

  /// The colors of the heat, as stops of `heat, color` in rising order:
  /// heat 0 is no point within reach, 1 is where the bells of the points
  /// add up to one. Give the first stop a transparent color.
  final List<(double, Color)> colors;

  /// The opacity of the heat, 0 to 1.
  final ZoomDouble heatOpacity;

  /// The layer shows nothing below this zoom.
  final double minZoom;

  /// The layer shows nothing at and above this zoom.
  final double maxZoom;

  @override
  final int maxCachedTiles;

  /// The HTTP client for tile requests. The layer does not close a client
  /// it was given.
  @override
  final http.Client? httpClient;

  @override
  TileSource get tileSource => source;

  // Vector tiles are cut for 512 pixels.
  @override
  int get tileSize => 512;

  // The opacity is part of the picture, where it can follow the zoom.
  @override
  double get opacity => 1;

  // The heat of a point reaches into the tiles around its own.
  @override
  int get neighborhood => 1;

  @override
  Object? get pictureKey => Object.hash(
    sourceLayer,
    filter,
    radius,
    intensity,
    weight,
    weightProperty,
    weightStops == null ? null : Object.hashAll(weightStops!),
    Object.hashAll(colors),
    heatOpacity,
    minZoom,
    maxZoom,
  );

  /// The job that paints tile [id] from the vector tiles [around] it.
  @visibleForTesting
  HeatmapJob? jobFor(TileId id, List<Uint8List?> around) {
    final zoom = id.z.toDouble();
    if (zoom + 0.5 <= minZoom || zoom - 0.5 >= maxZoom) return null;
    return HeatmapJob(
      tiles: around,
      sourceLayer: sourceLayer,
      filter: filter,
      radius: radius.at(zoom),
      intensity: intensity.at(zoom),
      opacity: heatOpacity.at(zoom),
      weight: weight,
      weightProperty: weightProperty,
      weightStops: weightStops,
      ramp: heatmapRamp(colors),
      zoom: zoom,
    );
  }

  @override
  Future<Texture2D?> pictureWith(
    Uint8List bytes,
    TileId id,
    List<Uint8List?> around,
  ) async {
    final job = jobFor(id, around);
    if (job == null) return null;
    final pixels = kIsWeb
        ? buildHeatmapPixels(job)
        : await compute(
            buildHeatmapPixels,
            job,
            debugLabel: 'flutter_gpu_map heatmap $id',
          );
    if (pixels == null) return null;
    return Texture2D.fromPixels(
      pixels,
      job.size,
      job.size,
      sampling: const TextureSampling(
        addressMode: gpu.SamplerAddressMode.clampToEdge,
      ),
    );
  }
}
