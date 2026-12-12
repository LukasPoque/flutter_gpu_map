import 'dart:typed_data';

/// The flat (2D) geometry of one tile: every fill and line layer of the
/// style, triangulated into a single indexed mesh in style order, so drawing
/// the index buffer front to back of the list paints the layers correctly.
///
/// Vertices use tile-local scene coordinates: Mercator meters relative to the
/// tile center, `+x` east and `+z` north.
class FlatMeshData {
  /// Creates flat mesh data from its vertex streams.
  FlatMeshData({
    required this.positions,
    required this.extrusions,
    required this.widths,
    required this.lineInfo,
    required this.colors,
    required this.indices,
  });

  /// `x, 0, z` per vertex.
  final Float32List positions;

  /// `ex, side, ez` per vertex. `(ex, ez)` is the direction a line vertex is
  /// pushed out from the center line, scaled so that multiplying by half the
  /// line width lands on the stroke edge. `side` is -1 or 1 on a stroke's two
  /// edges, and 0 for fill vertices.
  final Float32List extrusions;

  /// `w0, w1` per vertex: the stroke width in logical pixels at the tile's
  /// style zoom and one zoom level closer. Zero for fills.
  final Float32List widths;

  /// `distance, dash, gap, 0` per vertex: distance along the line in scene
  /// units, and the dash pattern in multiples of the line width (0 = solid).
  final Float32List lineInfo;

  /// Linear `r, g, b, a` per vertex (straight alpha).
  final Float32List colors;

  /// Triangle indices, in painting order.
  final Uint32List indices;

  /// The number of vertices.
  int get vertexCount => positions.length ~/ 3;

  /// Whether there is nothing to draw.
  bool get isEmpty => indices.isEmpty;
}

/// The extruded (2.5D) geometry of one tile: building blocks as walls and
/// roofs, in tile-local scene coordinates with `+y` up.
class ExtrusionMeshData {
  /// Creates extrusion mesh data from its vertex streams.
  ExtrusionMeshData({
    required this.positions,
    required this.normals,
    required this.heights,
    required this.colors,
    required this.indices,
  });

  /// `x, y, z` per vertex.
  final Float32List positions;

  /// Unit outward normal per vertex.
  final Float32List normals;

  /// `t, height` per vertex: `t` is 0 at the base of a wall and 1 at its top
  /// (1 on roofs), `height` is the block's total height in scene units.
  final Float32List heights;

  /// Linear `r, g, b, a` per vertex.
  final Float32List colors;

  /// Triangle indices.
  final Uint32List indices;

  /// The tallest vertex, in scene units.
  double maxHeight = 0;

  /// The number of vertices.
  int get vertexCount => positions.length ~/ 3;

  /// Whether there is nothing to draw.
  bool get isEmpty => indices.isEmpty;
}

/// A label that may be shown for a tile, before text layout and collision
/// detection.
class LabelCandidate {
  /// Creates a label candidate.
  LabelCandidate({
    required this.text,
    required this.x,
    required this.z,
    required this.styleIndex,
    required this.rank,
    this.angle,
    this.lineLength = 0,
  });

  /// The text to draw.
  final String text;

  /// The anchor in tile-local scene coordinates.
  final double x;

  /// The anchor in tile-local scene coordinates.
  final double z;

  /// The index of the label's `SymbolStyle` in the style's layer list.
  final int styleIndex;

  /// Placement priority; lower ranks are placed first.
  final double rank;

  /// For a label along a line: the line's direction at the anchor in radians,
  /// counter-clockwise from `+x` (east) toward `+z` (north). Null for a point
  /// label.
  final double? angle;

  /// For a label along a line: the length of the reasonably straight stretch
  /// of line around the anchor, in scene units.
  final double lineLength;
}

/// Everything built from one vector tile for one style zoom.
class TileMeshData {
  /// Creates tile mesh data.
  TileMeshData({
    required this.flat,
    required this.extrusion,
    required this.labels,
    required this.tileSize,
  });

  /// The flat layers.
  final FlatMeshData flat;

  /// The extruded layers.
  final ExtrusionMeshData extrusion;

  /// Label candidates, unsorted.
  final List<LabelCandidate> labels;

  /// The side of the tile in scene units (Mercator meters).
  final double tileSize;
}
