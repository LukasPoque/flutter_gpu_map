import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../tiles/tile_source.dart';
import 'style_layer.dart';

/// Everything needed to draw a vector map: where the tiles come from and how
/// each layer of them is drawn.
///
/// Ready-made styles for OpenStreetMap data live in [MapStyles]. Build your
/// own by listing [StyleLayer]s against the schema of your tile source:
///
/// ```dart
/// const style = MapStyle(
///   source: VectorTileSource.tileJson('https://tiles.openfreemap.org/planet'),
///   background: Color(0xFFF2EFE9),
///   layers: [
///     FillStyle(
///       id: 'water',
///       sourceLayer: 'water',
///       color: ZoomColor(Color(0xFFAAD3DF)),
///     ),
///   ],
/// );
/// ```
@immutable
class MapStyle {
  /// Creates a style.
  const MapStyle({
    required this.source,
    required this.layers,
    this.background = const Color(0xFFF2EFE9),
    this.name = 'custom',
    this.sprite,
  });

  /// A short name, used in debug output.
  final String name;

  /// Where the vector tiles come from.
  final VectorTileSource source;

  /// The color behind every layer.
  final Color background;

  /// The layers, in drawing order (later layers draw on top).
  final List<StyleLayer> layers;

  /// The address of the style's sprite sheet, without file extension: the
  /// icons, road shields and fill patterns its layers name. Null when the
  /// style uses none.
  final String? sprite;

  /// A copy of this style with some fields replaced.
  MapStyle copyWith({
    String? name,
    VectorTileSource? source,
    Color? background,
    List<StyleLayer>? layers,
    String? sprite,
  }) => MapStyle(
    name: name ?? this.name,
    source: source ?? this.source,
    background: background ?? this.background,
    layers: layers ?? this.layers,
    sprite: sprite ?? this.sprite,
  );
}
