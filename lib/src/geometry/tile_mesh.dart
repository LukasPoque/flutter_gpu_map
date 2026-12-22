import 'dart:typed_data';

/// The flat (2D) geometry of one tile: every fill and line layer of the
/// style, triangulated into a single indexed mesh in style order, so drawing
/// the index buffer front to back of the list paints the layers correctly.
///
/// Vertices use tile-local scene coordinates: Mercator meters relative to the
/// tile center, `+x` east and `+z` north. On a map with terrain `y` is the
/// height of the ground.
class FlatMeshData {
  /// Creates flat mesh data from its vertex streams.
  FlatMeshData({
    required this.positions,
    required this.extrusions,
    required this.widths,
    required this.lineInfo,
    required this.colors,
    required this.indices,
    this.slopes,
  });

  /// `x, y, z` per vertex; `y` is 0 on a flat map.
  final Float32List positions;

  /// `dx, dz` per vertex, only on terrain and where a line has an offset:
  /// the height the ground gains per scene unit east and north on the side
  /// a stroke vertex is pushed out to, so that the stroke's edges stay on
  /// the ground. On a line with an offset instead the direction a positive
  /// offset moves the vertex in (see `offsetLine`).
  final Float32List? slopes;

  /// `ex, side, ez` per vertex. `(ex, ez)` is the direction a line vertex is
  /// pushed out from the center line, scaled so that multiplying by half the
  /// line width lands on the stroke edge. `side` is -1 or 1 on a stroke's two
  /// edges, and 0 for fill vertices; on a patterned line it is 4 more. A
  /// patterned fill has `side` 2 and the size of one repeat in `ex, ez`. The
  /// corners of the square around a circle have `side` 8.
  final Float32List extrusions;

  /// `w0, w1` per vertex: the stroke width in logical pixels at the tile's
  /// style zoom and one zoom level closer. Zero for fills.
  final Float32List widths;

  /// `distance, dash, offset, trim` per vertex: the distance along the line
  /// in scene units; the dash pattern in multiples of the line width
  /// (`packDash`, 0 = solid), or the opacity of a patterned line; the
  /// offset in logical pixels (`packOffsets`, 0 = none); and the trim slot
  /// and progress along the line (`packTrim`, 0 = not trimmed). A patterned
  /// fill carries its rectangle in the sprite sheet instead: `u, v, width,
  /// height`.
  final Float32List lineInfo;

  /// Linear `r, g, b, a` per vertex (straight alpha). A patterned line
  /// carries its rectangle in the sprite sheet instead: `u, v, width,
  /// height`.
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
  /// (1 on roofs), `height` is how far the top is above the base of the wall
  /// in scene units.
  final Float32List heights;

  /// Linear `r, g, b, a` per vertex.
  final Float32List colors;

  /// Triangle indices.
  final Uint32List indices;

  /// The highest vertex, in scene units.
  double maxHeight = 0;

  /// The lowest vertex, in scene units.
  double minHeight = 0;

  /// The number of vertices.
  int get vertexCount => positions.length ~/ 3;

  /// Whether there is nothing to draw.
  bool get isEmpty => indices.isEmpty;
}

/// How one label looks where values of its `SymbolStyle` are worked out for
/// its feature (`ZoomDouble.expression`): the values of the feature. Null
/// takes the value of the style layer.
///
/// Plain data, so it can come from the isolate that builds the tile.
class LabelLook {
  /// Creates the look of a label.
  const LabelLook({
    this.size,
    this.color,
    this.haloColor,
    this.haloWidth,
    this.iconSize,
    this.iconRotate,
    this.iconOpacity,
  });

  /// The font size in logical pixels.
  final double? size;

  /// The text color, as 32-bit ARGB.
  final int? color;

  /// The color of the outline around the text, as 32-bit ARGB.
  final int? haloColor;

  /// The width of the outline around the text, in logical pixels.
  final double? haloWidth;

  /// How much larger than its natural size the icon is drawn.
  final double? iconSize;

  /// How far the icon is turned clockwise on the screen, in degrees.
  final double? iconRotate;

  /// The opacity of the icon, 0 to 1.
  final double? iconOpacity;

  @override
  bool operator ==(Object other) =>
      other is LabelLook &&
      other.size == size &&
      other.color == color &&
      other.haloColor == haloColor &&
      other.haloWidth == haloWidth &&
      other.iconSize == iconSize &&
      other.iconRotate == iconRotate &&
      other.iconOpacity == iconOpacity;

  @override
  int get hashCode => Object.hash(
    size,
    color,
    haloColor,
    haloWidth,
    iconSize,
    iconRotate,
    iconOpacity,
  );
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
    this.y = 0,
    this.angle,
    this.lineLength = 0,
    this.icon,
    this.path,
    this.pathAnchor = 0,
    this.look,
  });

  /// The text to draw; empty for a label that is only an icon.
  final String text;

  /// The values of the label's look worked out for its feature; null when
  /// it looks as its style layer says.
  final LabelLook? look;

  /// The name of the sprite image to draw with the label, if any.
  final String? icon;

  /// For a label along a line: the stretch of line the label may follow,
  /// as interleaved `x, z` in tile-local scene coordinates, so that the text
  /// can bend with the line.
  final Float64List? path;

  /// How far along [path] the anchor is, in scene units.
  final double pathAnchor;

  /// The anchor in tile-local scene coordinates.
  final double x;

  /// The height of the ground at the anchor, in scene units.
  final double y;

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
    this.levels,
    this.stateIds,
  });

  /// The flat layers.
  final FlatMeshData flat;

  /// The extruded layers.
  final ExtrusionMeshData extrusion;

  /// Label candidates, unsorted.
  final List<LabelCandidate> labels;

  /// The side of the tile in scene units (Mercator meters).
  final double tileSize;

  /// Every level a feature of the tile is on, when the build was asked for
  /// them (`TileBuildJob.levelKey`); null otherwise.
  final Set<String>? levels;

  /// The ids of the features (their id, or else their place `$index` in
  /// data of the app) whose feature state the style reads (`Filter.state`):
  /// the tile is built again when one of their states changes. Null when
  /// the style reads no state.
  final Set<int>? stateIds;
}
