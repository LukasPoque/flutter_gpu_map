import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/tile_id.dart';
import 'map_terrain.dart';

/// Gives the elevation tile that lies `dx` tiles east and `dy` tiles south
/// of another one (each -1, 0 or 1), or null when its heights are not at
/// hand.
typedef ElevationNeighbors = ElevationTile? Function(int dx, int dy);

/// An elevation tile beside another one, as [elevationNeighbors] lists them:
/// where it lies (`dx` east, `dy` south), its id [dem], and [beside], the map
/// tile that touches the sampled tile there.
typedef ElevationNeighbor = ({int dx, int dy, TileId dem, TileId beside});

/// The elevation tiles around [demId] that hold heights of [tile], a tile
/// inside [demId] or [demId] itself: one across each edge of [demId] that
/// [tile] lies on, and one across each such corner.
///
/// The outermost half pixel of an elevation tile lies between its last pixel
/// center and the first one of the tile beside it, so the height of a shared
/// edge is known only from both. East and west go around the world; north of
/// the first row and south of the last there is nothing.
List<ElevationNeighbor> elevationNeighbors(TileId tile, TileId demId) {
  assert(tile.isDescendantOrSelf(demId));
  final d = tile.z - demId.z;
  final last = (1 << d) - 1;
  final lx = tile.x - (demId.x << d), ly = tile.y - (demId.y << d);
  final demCount = 1 << demId.z, tileCount = 1 << tile.z;
  final xs = [if (lx == 0) -1, 0, if (lx == last) 1];
  final ys = [
    if (ly == 0 && demId.y > 0) -1,
    0,
    if (ly == last && demId.y < demCount - 1) 1,
  ];
  return [
    for (final dy in ys)
      for (final dx in xs)
        if (dx != 0 || dy != 0)
          (
            dx: dx,
            dy: dy,
            dem: TileId(demId.z, (demId.x + dx) % demCount, demId.y + dy),
            beside: TileId(tile.z, (tile.x + dx) % tileCount, tile.y + dy),
          ),
  ];
}

/// The heights of one elevation tile, in meters.
class ElevationTile {
  /// Creates a tile of [size] by [size] heights, row by row from the north.
  ElevationTile(this.size, this.heights)
    : assert(heights.length == size * size) {
    var low = double.infinity, high = double.negativeInfinity;
    for (final h in heights) {
      if (h < low) low = h;
      if (h > high) high = h;
    }
    min = heights.isEmpty ? 0 : low;
    max = heights.isEmpty ? 0 : high;
  }

  /// Reads the heights out of the [rgba] pixels (four bytes each) of an
  /// elevation image of [width] by [height] pixels. Heights below
  /// [minElevation] are raised to it.
  factory ElevationTile.decode(
    Uint8List rgba,
    int width,
    int height,
    ElevationEncoding encoding, {
    double minElevation = double.negativeInfinity,
  }) {
    assert(width == height, 'Elevation tiles are square.');
    final size = math.min(width, height);
    final heights = Float32List(size * size);
    for (var y = 0; y < size; y++) {
      var p = y * width * 4;
      for (var x = 0; x < size; x++, p += 4) {
        final r = rgba[p], g = rgba[p + 1], b = rgba[p + 2];
        final meters = switch (encoding) {
          ElevationEncoding.terrarium => r * 256.0 + g + b / 256.0 - 32768.0,
          ElevationEncoding.mapbox =>
            -10000.0 + (r * 65536.0 + g * 256.0 + b) * 0.1,
        };
        heights[y * size + x] = meters < minElevation ? minElevation : meters;
      }
    }
    return ElevationTile(size, heights);
  }

  /// The number of heights along each side.
  final int size;

  /// The heights in meters, row by row from the north-west corner.
  final Float32List heights;

  /// The lowest height.
  late final double min;

  /// The highest height.
  late final double max;

  /// The height at ([u], [v]), both 0..1 across the tile with `v` growing
  /// south, interpolated between the four nearest pixel centers.
  ///
  /// Within half a pixel of an edge, two of those centers belong to the tile
  /// beside this one. With [neighbors] they are read there, and the two tiles
  /// give the same heights along the edge they share. Without, or where a
  /// neighbor is not at hand, the last pixel of this tile stands in for it.
  double sample(double u, double v, {ElevationNeighbors? neighbors}) {
    final x = (u * size - 0.5).clamp(-0.5, size - 0.5);
    final y = (v * size - 0.5).clamp(-0.5, size - 0.5);
    final x0 = x.floor(), y0 = y.floor();
    final fx = x - x0, fy = y - y0;
    final top =
        _at(x0, y0, neighbors) * (1 - fx) + _at(x0 + 1, y0, neighbors) * fx;
    final bottom =
        _at(x0, y0 + 1, neighbors) * (1 - fx) +
        _at(x0 + 1, y0 + 1, neighbors) * fx;
    return top * (1 - fy) + bottom * fy;
  }

  /// The height of pixel ([x], [y]), which may lie one pixel outside.
  double _at(int x, int y, ElevationNeighbors? neighbors) {
    final dx = x < 0 ? -1 : (x >= size ? 1 : 0);
    final dy = y < 0 ? -1 : (y >= size ? 1 : 0);
    if (dx == 0 && dy == 0) return heights[y * size + x];
    final other = neighbors?.call(dx, dy);
    if (other != null && other.size == size) {
      return other.heights[(y - dy * size) * size + (x - dx * size)];
    }
    return heights[(y - dy) * size + (x - dx)];
  }
}
