import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;

import '../geo/tile_id.dart';
import '../layers/map_layer.dart';
import '../tiles/tile_source.dart';
import 'raster_tile_renderer.dart';

/// A layer drawn as one picture per tile, lying on the ground: what
/// [RasterTileRenderer] needs from its layer.
abstract class ImageTileLayer extends MapLayer {
  /// Const constructor for subclasses.
  const ImageTileLayer();

  /// Where the tiles come from.
  TileSource get tileSource;

  /// The side of a tile on screen at its own zoom, in logical pixels.
  int get tileSize;

  /// How opaque the layer is, from 0 to 1.
  double get opacity;

  /// How many pictures to keep in memory.
  int get maxCachedTiles;

  /// The HTTP client for tile requests, or null for the layer's own.
  http.Client? get httpClient;

  /// Everything [pictureOf] depends on besides the bytes. When it changes,
  /// the pictures made so far are thrown away.
  Object? get pictureKey => null;

  /// Turns the downloaded [bytes] of tile [id] into its picture. Returns
  /// null, or throws, when there is nothing to show.
  Future<Texture2D?> pictureOf(Uint8List bytes, TileId id) =>
      Texture2D.fromEncodedBytes(
        bytes,
        sampling: const TextureSampling(
          addressMode: gpu.SamplerAddressMode.clampToEdge,
        ),
      );

  /// How many tiles around a tile its picture is made from: 0 for a
  /// picture of the tile alone, 1 when what is in the eight tiles around it
  /// reaches into it. With 1, [pictureWith] gets those tiles too, and a
  /// tile without data of its own still gets a picture.
  int get neighborhood => 0;

  /// Like [pictureOf], for a layer with a [neighborhood]: [around] holds
  /// the downloaded bytes of the nine tiles around and including [id], row
  /// by row from the north-west (`around[4]` is [bytes]), with null where
  /// there is no tile.
  Future<Texture2D?> pictureWith(
    Uint8List bytes,
    TileId id,
    List<Uint8List?> around,
  ) => pictureOf(bytes, id);

  @override
  MapLayerRenderer createRenderer() => RasterTileRenderer(this);
}
