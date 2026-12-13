import 'dart:typed_data';

import '../geo/tile_id.dart';

/// The terrain surface over one tile: heights on a square grid, joined into
/// triangles the same way everywhere, so that everything draped on a tile
/// lies in the same planes.
///
/// A grid of [cells] by [cells] squares has `cells + 1` heights along each
/// side, stored row by row from the north-west corner. Every square is cut
/// along its north-west to south-east diagonal.
///
/// Plain data, so it can be handed to a background isolate.
class TerrainGrid {
  /// Creates a grid over [tile] from its [heights] in scene units.
  TerrainGrid(this.tile, this.cells, this.heights, {required this.isFinal})
    : assert(cells >= 1),
      assert(heights.length == (cells + 1) * (cells + 1)) {
    var low = double.infinity, high = double.negativeInfinity;
    for (final h in heights) {
      if (h < low) low = h;
      if (h > high) high = h;
    }
    minHeight = low;
    maxHeight = high;
  }

  /// A grid at height 0.
  factory TerrainGrid.flat(TileId tile, {required bool isFinal}) =>
      TerrainGrid(tile, 1, Float32List(4), isFinal: isFinal);

  /// The tile this grid covers.
  final TileId tile;

  /// The number of squares along each side.
  final int cells;

  /// The heights of the grid points in scene units (Mercator meters, the
  /// unit of the scene's `y` axis).
  final Float32List heights;

  /// False while the grid stands in for elevation data that is still being
  /// downloaded; a better grid will replace it.
  final bool isFinal;

  /// The lowest height.
  late final double minHeight;

  /// The highest height.
  late final double maxHeight;

  /// Whether the whole tile is at one height.
  bool get isFlat => minHeight == maxHeight;

  /// The height at ([u], [v]), both 0..1 across the tile with `v` growing
  /// south: on the triangle of the grid that holds the point.
  double heightAt(double u, double v) {
    final gx = (u.clamp(0.0, 1.0)) * cells;
    final gy = (v.clamp(0.0, 1.0)) * cells;
    var i = gx.floor(), j = gy.floor();
    if (i >= cells) i = cells - 1;
    if (j >= cells) j = cells - 1;
    final fx = gx - i, fy = gy - j;
    final row = j * (cells + 1) + i;
    final nw = heights[row], ne = heights[row + 1];
    final sw = heights[row + cells + 1], se = heights[row + cells + 2];
    return fx >= fy
        ? nw + (ne - nw) * fx + (se - ne) * fy
        : nw + (sw - nw) * fy + (se - sw) * fx;
  }

  /// How fast the height changes at ([u], [v]): the height gained per unit
  /// of `u` and per unit of `v` on the triangle that holds the point.
  (double du, double dv) slopeAt(double u, double v) {
    final gx = (u.clamp(0.0, 1.0)) * cells;
    final gy = (v.clamp(0.0, 1.0)) * cells;
    var i = gx.floor(), j = gy.floor();
    if (i >= cells) i = cells - 1;
    if (j >= cells) j = cells - 1;
    final row = j * (cells + 1) + i;
    final nw = heights[row], ne = heights[row + 1];
    final sw = heights[row + cells + 1], se = heights[row + cells + 2];
    return gx - i >= gy - j
        ? ((ne - nw) * cells, (se - ne) * cells)
        : ((se - sw) * cells, (sw - nw) * cells);
  }

  /// The height at tile-local scene position ([x], [z]) of a tile whose side
  /// is [tileSize]: the origin is the tile center, `x` grows east and `z`
  /// north.
  double heightAtLocal(double x, double z, double tileSize) =>
      heightAt(x / tileSize + 0.5, 0.5 - z / tileSize);

  /// The part of this grid over [descendant], a tile inside [tile] (or
  /// [tile] itself). Its triangles are triangles of this grid wherever the
  /// descendant's edges fall on grid lines.
  TerrainGrid restrictTo(TileId descendant) {
    assert(descendant.isDescendantOrSelf(tile));
    final d = descendant.z - tile.z;
    if (d == 0) return this;
    final n = 1 << d;
    final part = cells >> d > 0 ? cells >> d : 1;
    final u0 = (descendant.x - (tile.x << d)) / n;
    final v0 = (descendant.y - (tile.y << d)) / n;
    final out = Float32List((part + 1) * (part + 1));
    for (var j = 0; j <= part; j++) {
      for (var i = 0; i <= part; i++) {
        out[j * (part + 1) + i] = heightAt(
          u0 + i / part / n,
          v0 + j / part / n,
        );
      }
    }
    return TerrainGrid(descendant, part, out, isFinal: isFinal);
  }
}
