import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../render/image_tile_layer.dart';
import '../terrain/hillshade.dart';
import '../terrain/map_terrain.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_source.dart';

/// Shades the relief of the land: slopes facing the light get lighter, slopes
/// facing away darker, the way mountains look on a printed topographic map.
///
/// Put it on top of the map it should shade. It works on a flat map and on a
/// map with terrain alike.
///
/// ```dart
/// GpuMap(
///   layers: const [VectorTileLayer(), HillshadeLayer()],
/// )
/// ```
class HillshadeLayer extends ImageTileLayer {
  /// Creates a hillshade layer.
  const HillshadeLayer({
    this.source = ElevationSources.terrarium,
    this.shadowColor = const Color(0x8C2B2418),
    this.highlightColor = const Color(0x59FFFFFF),
    this.lightDirection = 335,
    this.exaggeration = 1,
    this.opacity = 1,
    this.maxCachedTiles = 128,
    this.httpClient,
  }) : assert(opacity >= 0 && opacity <= 1);

  /// The elevation data the shading is computed from.
  final ElevationSource source;

  /// The color of slopes facing away from the light; its alpha is how dark
  /// the steepest of them get.
  final Color shadowColor;

  /// The color of slopes facing the light; its alpha is how bright the
  /// steepest of them get.
  final Color highlightColor;

  /// Where the light comes from, in degrees clockwise from north. Light
  /// from the north-west (the default) is what makes relief read as relief.
  final double lightDirection;

  /// How much stronger than natural the shading is.
  final double exaggeration;

  @override
  final double opacity;

  @override
  final int maxCachedTiles;

  /// The HTTP client for tile requests. The layer does not close a client it
  /// was given.
  @override
  final http.Client? httpClient;

  @override
  TileSource get tileSource => source;

  @override
  int get tileSize => 256;

  @override
  Object? get pictureKey =>
      Object.hash(shadowColor, highlightColor, lightDirection, exaggeration);

  @override
  Future<Texture2D?> pictureOf(Uint8List bytes, TileId id) async {
    // The sea stays flat even where the data holds the sea floor.
    final dem = await decodeElevationImage(bytes, source.encoding, 0);
    if (dem.min == dem.max) return null;
    final latitude = WebMercator.latFromY((id.y + 0.5) / (1 << id.z));
    final metersPerPixel =
        WebMercator.tileSizeUnits(id.z) *
        WebMercator.metersPerUnit(latitude) /
        dem.size;
    final pixels = shadeElevation(
      dem,
      metersPerPixel: metersPerPixel,
      lightDirection: lightDirection,
      exaggeration: exaggeration * hillshadeBoost(id.z),
      shadow: shadowColor,
      highlight: highlightColor,
    );
    return Texture2D.fromPixels(
      pixels,
      dem.size,
      dem.size,
      sampling: const TextureSampling(
        addressMode: gpu.SamplerAddressMode.clampToEdge,
      ),
    );
  }
}

/// How much the slopes of a tile at [zoom] are steepened before shading.
/// Seen from far away mountains are nearly flat; without this a map of a
/// whole country would show no relief at all.
double hillshadeBoost(int zoom) =>
    math.pow(2, (12 - zoom).clamp(0, 12) * 0.45).toDouble();
