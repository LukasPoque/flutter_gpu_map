import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../mvt/vector_tile.dart';
import '../render/color_space.dart';
import '../style/css_color.dart';
import '../style/expression_eval.dart';
import '../style/levels.dart';
import '../style/map_style.dart';
import '../style/line_trims.dart';
import '../style/sprite_sheet.dart';
import '../style/style_layer.dart';
import '../terrain/terrain_grid.dart';
import 'buffers.dart';
import 'earcut.dart';
import 'feature_query.dart';
import 'line_mesher.dart';
import 'line_progress.dart';
import 'terrain_drape.dart';
import 'tile_mesh.dart';

/// The input of [buildTileMesh]: one downloaded tile and how to draw it.
///
/// Plain data, so the job can be handed to a background isolate.
class TileBuildJob {
  /// Creates a build job.
  TileBuildJob({
    required this.bytes,
    required this.tile,
    required this.styleZoom,
    required MapStyle style,
    this.buildFlat = true,
    this.buildExtrusions = true,
    this.buildLabels = true,
    this.terrain,
    this.sprites,
    this.spriteWidth = 0,
    this.spriteHeight = 0,
    this.levelKey,
    this.states = const {},
  }) : style = style.layersOnly;

  /// The decompressed vector tile.
  final Uint8List bytes;

  /// The address of the tile [bytes] holds.
  final TileId tile;

  /// The integer zoom the mesh is styled for. Equal to the tile's zoom, or
  /// larger when the tile is shown closer than the source's deepest zoom.
  final int styleZoom;

  /// The style to apply: its layers, without its source and pictures.
  final MapStyle style;

  /// Whether to build the flat layers: [FillStyle], [LineStyle] and
  /// [CircleStyle].
  final bool buildFlat;

  /// Whether to build [ExtrusionStyle] layers.
  final bool buildExtrusions;

  /// Whether to collect [SymbolStyle] label candidates.
  final bool buildLabels;

  /// The terrain surface over [tile] to lay the geometry on, or null on a
  /// flat map.
  final TerrainGrid? terrain;

  /// The images of the style's sprite sheet by name, for fill patterns and
  /// for the size of icons. Null when the style has no sprite sheet.
  final Map<String, SpriteImage>? sprites;

  /// The size of the sprite sheet in pixels.
  final int spriteWidth, spriteHeight;

  /// The feature property that holds the level of a feature (`level`), for
  /// a layer that reports the levels it has in view: the build then lists
  /// the levels of the tile in [TileMeshData.levels]. Null for a layer that
  /// does not.
  final String? levelKey;

  /// The feature states of the source (see `MapController.setFeatureState`)
  /// by source layer (null for every layer) and feature id, for
  /// `Filter.state`.
  final Map<(String?, int), Map<String, Object?>> states;
}

/// How a polygon is tiled with a pattern: the size of one repeat in scene
/// units and the pattern's rectangle in the sprite sheet, in texture
/// coordinates.
typedef _Pattern = ({
  double sizeX,
  double sizeZ,
  double u,
  double v,
  double du,
  double dv,
});

/// How a line looks for one feature: its linear color, its opacity, its
/// alpha, its widths (with the gap of a casing) and offsets at the style
/// zoom and one closer.
typedef _LineLook = ({
  double r,
  double g,
  double b,
  double opacity,
  double alpha,
  double w0,
  double w1,
  double offset0,
  double offset1,
});

/// How a circle looks for one feature: its diameters and those of its
/// outline at the style zoom and one closer, and its colors.
typedef _CircleLook = ({
  double d0,
  double d1,
  double s0,
  double s1,
  Color fill,
  double fillAlpha,
  Color stroke,
  double strokeAlpha,
  bool hasFill,
  bool hasStroke,
});

/// The id a feature's state is kept under: its id, or else its place in
/// the data of the app.
int? stateIdOf(MvtFeature feature) =>
    feature.id ??
    switch (feature[r'$index']) {
      final int index => index,
      _ => null,
    };

/// Gives the features of [tile] their states from [states] (by source
/// layer, or null for all, and id); features without one get none.
void applyFeatureStates(
  MvtTile tile,
  Map<(String?, int), Map<String, Object?>> states,
) {
  for (final layer in tile.layers.values) {
    for (final feature in layer.features) {
      final id = stateIdOf(feature);
      feature.state = id == null
          ? const {}
          : states[(layer.name, id)] ?? states[(null, id)] ?? const {};
    }
  }
}

void _applyStates(
  MvtTile tile,
  Map<(String?, int), Map<String, Object?>> states,
) {
  if (states.isNotEmpty) applyFeatureStates(tile, states);
}

/// Decodes a vector tile and turns it into renderable meshes for one style.
///
/// Pure and synchronous: no GPU or Flutter binding involved, so it runs on
/// any isolate.
TileMeshData buildTileMesh(TileBuildJob job) {
  final tile = MvtTile.decode(job.bytes);
  _applyStates(tile, job.states);
  final tileSize = WebMercator.tileSizeUnits(job.tile.z);
  final builder = _TileBuilder(job, tile, tileSize);
  for (var i = 0; i < job.style.layers.length; i++) {
    builder.buildLayer(i);
  }
  return builder.finish();
}

/// [buildTileMesh] in small steps on the calling isolate, handing control
/// back to the event loop whenever a step has run for [slice].
///
/// For platforms without background isolates (the web): the UI keeps
/// drawing frames between steps instead of freezing for the whole build.
Future<TileMeshData> buildTileMeshSliced(
  TileBuildJob job, {
  Duration slice = const Duration(milliseconds: 5),
}) async {
  await Future<void>.delayed(Duration.zero);
  final watch = Stopwatch()..start();
  final tile = MvtTile.decode(job.bytes);
  _applyStates(tile, job.states);
  final tileSize = WebMercator.tileSizeUnits(job.tile.z);
  final builder = _TileBuilder(job, tile, tileSize);
  for (var i = 0; i < job.style.layers.length; i++) {
    if (watch.elapsed >= slice) {
      await Future<void>.delayed(Duration.zero);
      watch.reset();
    }
    builder.buildLayer(i);
  }
  return builder.finish();
}

/// How finely the geometry of a tile of [zoom] is cut so that it can bend
/// with the globe, as cells per side; 0 for tiles that are only shown on
/// the flat map.
int globeTileCells(int zoom) => switch (zoom) {
  <= 2 => 32,
  3 || 4 => 16,
  5 || 6 => 8,
  _ => 0,
};

/// The rank within its layer of a label whose feature has no value to sort
/// by: after all others.
const double _lastInLayer = 4.9e6;

/// [sort] as a rank within a layer, between -4.9e6 and 4.9e6 so that it never
/// reaches into the ranks of the next layer: values up to a million as they
/// are, larger ones (areas in square meters) closer and closer together,
/// but still in their order.
double _withinLayer(double sort) {
  const plain = 1e6;
  final size = sort.abs();
  if (size <= plain) return sort;
  if (size.isInfinite) return sort.sign * _lastInLayer;
  final beyond = math.log(size / plain);
  return sort.sign * (plain + (_lastInLayer - plain) * beyond / (1 + beyond));
}

class _TileBuilder {
  _TileBuilder(this.job, this.tile, this.tileSize)
    : zoom = job.styleZoom.toDouble() {
    lines = LineMesher(
      positions: positions,
      extrusions: extrusions,
      widths: widths,
      lineInfo: lineInfo,
      colors: colors,
      indices: indices,
    );
    // Scene units per ground meter at the tile's latitude: heights in meters
    // grow by this much so buildings keep their proportions in Mercator.
    final centerY = (job.tile.y + 0.5) / (1 << job.tile.z);
    final latitude = WebMercator.latFromY(centerY);
    unitsPerMeter = 1 / WebMercator.metersPerUnit(latitude);
    final terrain = job.terrain;
    if (terrain != null) {
      if (terrain.isFlat) {
        level = terrain.minHeight;
      } else {
        draper = TerrainDraper(terrain, tileSize);
      }
    }
    // The tiles of a map zoomed far out are bent onto the globe, which only
    // works for small triangles: theirs are cut along a grid, the way
    // terrain cuts them along its folds, over ground that is level.
    final cells = globeTileCells(job.tile.z);
    if (draper == null && cells > 0) {
      final side = cells + 1;
      draper = TerrainDraper(
        TerrainGrid(
          job.tile,
          cells,
          Float32List(side * side)..fillRange(0, side * side, level),
          isFinal: true,
        ),
        tileSize,
      );
    }
    if (draper != null) _enableBeside();
  }

  /// Whether the vertices carry the stream of slopes beside strokes and of
  /// the directions of offsets: on terrain, and once a line has an offset.
  bool _beside = false;

  /// Starts the stream of slopes and offset directions, with nothing for
  /// the vertices before.
  void _enableBeside() {
    if (_beside) return;
    _beside = true;
    final count = positions.length ~/ 3;
    while (slopes.length < count * 2) {
      slopes.add2(0, 0);
    }
    lines.beside = slopes;
  }

  /// The trim slot of every style layer; see [trimSlotsOf].
  late final List<int> _trimSlots = trimSlotsOf(job.style.layers);

  /// Lays geometry on the terrain; null where the ground is level.
  TerrainDraper? draper;

  /// The height of level ground.
  double level = 0;

  /// The height of the ground at tile-local ([x], [z]).
  double groundAt(double x, double z) => draper?.heightAt(x, z) ?? level;

  final TileBuildJob job;
  final MvtTile tile;
  final double tileSize;
  final double zoom;
  late final double unitsPerMeter;

  // Flat streams.
  final positions = FloatBuffer(1 << 14);
  final slopes = FloatBuffer(1 << 13);
  final extrusions = FloatBuffer(1 << 14);
  final widths = FloatBuffer(1 << 13);
  final lineInfo = FloatBuffer(1 << 14);
  final colors = FloatBuffer(1 << 14);
  final indices = IndexBuffer(1 << 14);
  late final LineMesher lines;

  // Extrusion streams.
  final ePositions = FloatBuffer(1 << 12);
  final eNormals = FloatBuffer(1 << 12);
  final eHeights = FloatBuffer(1 << 11);
  final eColors = FloatBuffer(1 << 12);
  final eIndices = IndexBuffer(1 << 12);
  double maxHeight = double.negativeInfinity;
  double minHeight = double.infinity;

  final labels = <LabelCandidate>[];

  /// Builds the style layer at [index].
  void buildLayer(int index) {
    final layers = job.style.layers;
    final layer = layers[index];
    if (!layer.isVisibleAt(job.styleZoom)) return;
    final source = tile.layers[layer.sourceLayer];
    if (source == null) return;
    switch (layer) {
      case FillStyle():
        if (job.buildFlat) _buildFill(layer, source);
      case LineStyle():
        if (job.buildFlat) _buildLine(layer, source, _trimSlots[index]);
      case CircleStyle():
        if (job.buildFlat) _buildCircle(layer, source);
      case ExtrusionStyle():
        if (job.buildExtrusions) _buildExtrusion(layer, source);
      case SymbolStyle():
        if (job.buildLabels) _buildSymbols(layer, source, index, layers.length);
    }
  }

  /// Takes the finished meshes. Call once, after every [buildLayer].
  TileMeshData finish() {
    final levelKey = job.levelKey;
    // The features whose states the style looks at.
    final stateLayers = {
      for (final layer in job.style.layers)
        if (layer.readsState) layer.sourceLayer,
    };
    return TileMeshData(
      levels: levelKey == null ? null : levelsIn(tile, levelKey),
      stateIds: stateLayers.isEmpty
          ? null
          : {
              for (final name in stateLayers)
                for (final feature in tile.layers[name]?.features ?? const [])
                  ?stateIdOf(feature),
            },
      flat: FlatMeshData(
        positions: positions.takeBytes(),
        extrusions: extrusions.takeBytes(),
        widths: widths.takeBytes(),
        lineInfo: lineInfo.takeBytes(),
        colors: colors.takeBytes(),
        indices: indices.takeBytes(),
        slopes: _beside ? slopes.takeBytes() : null,
      ),
      extrusion:
          ExtrusionMeshData(
              positions: ePositions.takeBytes(),
              normals: eNormals.takeBytes(),
              heights: eHeights.takeBytes(),
              colors: eColors.takeBytes(),
              indices: eIndices.takeBytes(),
            )
            ..maxHeight = maxHeight.isFinite ? maxHeight : 0
            ..minHeight = minHeight.isFinite ? minHeight : 0,
      labels: labels,
      tileSize: tileSize,
    );
  }

  /// Converts a ring or line from extent space to scene `x, z`.
  Float64List _toScene(Int32List path, int extent) {
    final scale = tileSize / extent;
    final half = extent / 2;
    final out = Float64List(path.length);
    for (var i = 0; i < path.length; i += 2) {
      out[i] = (path[i] - half) * scale;
      out[i + 1] = (half - path[i + 1]) * scale;
    }
    return out;
  }

  /// Whether a path's bounding box overlaps the tile grown by [margin]
  /// (in extent units). Geometry wholly inside the buffer is never visible.
  bool _touchesTile(Int32List path, int extent, int margin) {
    var minX = 1 << 30, minY = 1 << 30, maxX = -(1 << 30), maxY = -(1 << 30);
    for (var i = 0; i < path.length; i += 2) {
      final x = path[i], y = path[i + 1];
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    return maxX >= -margin &&
        maxY >= -margin &&
        minX <= extent + margin &&
        minY <= extent + margin;
  }

  void _buildFill(FillStyle layer, MvtLayer source) {
    final colorOf = FeatureColor(layer.color, zoom);
    final opacityOf = FeatureNumber(layer.opacity, zoom);
    _Pattern? pattern;
    final patternName = layer.pattern;
    if (patternName != null) {
      // Nothing is drawn until the pattern's image is there.
      final image = job.sprites?[patternName];
      if (image == null || job.spriteWidth <= 0 || job.spriteHeight <= 0) {
        return;
      }
      final unitsPerPixel = WebMercator.unitsPerPixel(zoom);
      // Half a pixel inside its rectangle, so that neighbors in the sheet
      // do not bleed in.
      pattern = (
        sizeX: image.displayWidth * unitsPerPixel,
        sizeZ: image.displayHeight * unitsPerPixel,
        u: (image.x + 0.5) / job.spriteWidth,
        v: (image.y + 0.5) / job.spriteHeight,
        du: (image.width - 1) / job.spriteWidth,
        dv: (image.height - 1) / job.spriteHeight,
      );
    }
    // The linear color of a feature, with its opacity.
    (double, double, double, double) look(Color color, double opacity) {
      final o = opacity.clamp(0.0, 1.0);
      if (pattern != null) return (1, 1, 1, o);
      return (
        srgbToLinear(color.r),
        srgbToLinear(color.g),
        srgbToLinear(color.b),
        color.a * o,
      );
    }

    final perFeature = colorOf.perFeature || opacityOf.perFeature;
    final same = look(colorOf.constant, opacityOf.constant);
    if (!perFeature && same.$4 <= 0) return;
    final filter = layer.filter;
    for (final feature in source.features) {
      if (feature.type != GeometryType.polygon) continue;
      if (filter != null && !filter.matches(feature, zoom: zoom)) continue;
      // Values that depend on the feature, for the features drawn only.
      final (r, g, b, a) = perFeature
          ? look(colorOf.of(feature), opacityOf.of(feature))
          : same;
      if (a <= 0) continue;
      final rings = feature.decodeGeometry();
      for (final polygon in classifyRings(rings)) {
        if (!_touchesTile(polygon.first, source.extent, 0)) continue;
        _addPolygon(polygon, source.extent, r, g, b, a, pattern);
      }
    }
  }

  /// Appends one vertex of a fill. A patterned fill marks itself with a 2
  /// where strokes carry their side, and carries the pattern's repeat size
  /// and sheet rectangle where strokes carry their direction and dashes.
  void _fillVertex(
    double x,
    double y,
    double z,
    double r,
    double g,
    double b,
    double a,
    _Pattern? pattern,
  ) {
    positions.add3(x, y, z);
    if (pattern == null) {
      extrusions.add3(0, 0, 0);
      lineInfo.add4(0, 0, 0, 0);
    } else {
      extrusions.add3(pattern.sizeX, 2, pattern.sizeZ);
      lineInfo.add4(pattern.u, pattern.v, pattern.du, pattern.dv);
    }
    widths.add2(0, 0);
    colors.add4(r, g, b, a);
    if (_beside) slopes.add2(0, 0);
  }

  void _addPolygon(
    List<Int32List> polygon,
    int extent,
    double r,
    double g,
    double b,
    double a,
    _Pattern? pattern,
  ) {
    var total = 0;
    for (final ring in polygon) {
      total += ring.length;
    }
    final flat = Float64List(total);
    final holes = <int>[];
    var offset = 0;
    for (var i = 0; i < polygon.length; i++) {
      if (i > 0) holes.add(offset ~/ 2);
      final scene = _toScene(polygon[i], extent);
      flat.setRange(offset, offset + scene.length, scene);
      offset += scene.length;
    }
    final triangles = earcut(flat, holes);
    if (triangles.isEmpty) return;
    final draper = this.draper;
    if (draper != null) {
      // On terrain every triangle is cut along the folds of the ground and
      // each piece gets the heights of its corners.
      for (var i = 0; i + 2 < triangles.length; i += 3) {
        final p = triangles[i] * 2;
        final q = triangles[i + 1] * 2;
        final s = triangles[i + 2] * 2;
        draper.split(
          flat[p],
          flat[p + 1],
          flat[q],
          flat[q + 1],
          flat[s],
          flat[s + 1],
          (piece) {
            final base = positions.length ~/ 3;
            for (var k = 0; k < piece.length; k += 2) {
              final x = piece[k], z = piece[k + 1];
              _fillVertex(x, draper.heightAt(x, z), z, r, g, b, a, pattern);
            }
            for (var k = 2; k < piece.length ~/ 2; k++) {
              indices.addTriangle(base, base + k - 1, base + k);
            }
          },
        );
      }
      return;
    }
    final base = positions.length ~/ 3;
    for (var i = 0; i < flat.length; i += 2) {
      _fillVertex(flat[i], level, flat[i + 1], r, g, b, a, pattern);
    }
    for (var i = 0; i + 2 < triangles.length; i += 3) {
      indices.addTriangle(
        base + triangles[i],
        base + triangles[i + 1],
        base + triangles[i + 2],
      );
    }
  }

  /// Gives the stroke vertices from [first] on the height of the ground
  /// under their line, and the slope of the ground beside it.
  ///
  /// A line with an [offset] (in logical pixels at the style zoom, which
  /// may be 0 there and grow at the next zoom) keeps the direction of its
  /// offset instead of a slope: each of its vertices gets the height of the
  /// ground where it is drawn at the style zoom, and lies level from there.
  void _groundStroke(int first, {double? offset}) {
    final count = positions.length ~/ 3;
    final draper = this.draper;
    if (draper == null) {
      if (level == 0) return;
      for (var v = first; v < count; v++) {
        positions[v * 3 + 1] = level;
      }
      return;
    }
    final unitsPerPixel = WebMercator.unitsPerPixel(zoom);
    for (var v = first; v < count; v++) {
      final x = positions[v * 3], z = positions[v * 3 + 2];
      final ex = extrusions[v * 3], ez = extrusions[v * 3 + 2];
      if (offset != null) {
        // As the material pushes it out at the style zoom.
        final reach = math.max(0.5 * widths[v * 2], 0.5) + 1;
        final mx = slopes[v * 2], mz = slopes[v * 2 + 1];
        positions[v * 3 + 1] = draper.heightAt(
          x + (ex * reach + mx * offset) * unitsPerPixel,
          z + (ez * reach + mz * offset) * unitsPerPixel,
        );
        continue;
      }
      positions[v * 3 + 1] = draper.heightAt(x, z);
      final (dx, dz) = draper.slopeBeside(x, z, ex, ez);
      slopes[v * 2] = dx;
      slopes[v * 2 + 1] = dz;
    }
  }

  void _buildLine(LineStyle layer, MvtLayer source, int trimSlot) {
    final colorOf = FeatureColor(layer.color, zoom);
    final opacityOf = FeatureNumber(layer.opacity, zoom);
    // Widths and offsets at the style zoom and one closer; the material
    // goes from one to the other.
    final width0 = FeatureNumber(layer.width, zoom);
    final width1 = FeatureNumber(layer.width, zoom + 1);
    final gapWidth = layer.gapWidth;
    final gap0 = gapWidth == null ? null : FeatureNumber(gapWidth, zoom);
    final gap1 = gapWidth == null ? null : FeatureNumber(gapWidth, zoom + 1);
    final offsetAt0 = FeatureNumber(layer.offset, zoom);
    final offsetAt1 = FeatureNumber(layer.offset, zoom + 1);
    LinePattern? pattern;
    final patternName = layer.pattern;
    if (patternName != null) {
      // Nothing is drawn until the pattern's image is there.
      final image = job.sprites?[patternName];
      if (image == null || job.spriteWidth <= 0 || job.spriteHeight <= 0) {
        return;
      }
      // Half a pixel inside its rectangle, as for fills.
      pattern = (
        u: (image.x + 0.5) / job.spriteWidth,
        v: (image.y + 0.5) / job.spriteHeight,
        du: (image.width - 1) / job.spriteWidth,
        dv: (image.height - 1) / job.spriteHeight,
      );
    }
    // Colors along the line, where the line says how far along it is.
    final gradient = layer.gradient;
    final styleStops =
        pattern == null && gradient != null && gradient.isNotEmpty
        ? ColorStops.of(gradient)
        : null;
    final colorsAlong =
        pattern == null && (styleStops != null || layer.pointColors);

    // The look of a feature: its linear color, opacity, alpha, the widths
    // and the offsets.
    _LineLook look(
      Color color,
      double opacity,
      double w0,
      double w1,
      double? g0,
      double? g1,
      double o0,
      double o1,
    ) {
      final o = opacity.clamp(0.0, 1.0);
      return (
        r: srgbToLinear(color.r),
        g: srgbToLinear(color.g),
        b: srgbToLinear(color.b),
        opacity: o,
        alpha: pattern == null ? color.a * o : o,
        w0: g0 == null ? w0 : g0 + 2 * w0,
        w1: g1 == null ? w1 : g1 + 2 * w1,
        offset0: o0,
        offset1: o1,
      );
    }

    bool hidden(_LineLook look) =>
        look.opacity <= 0 ||
        (look.alpha <= 0 && !colorsAlong) ||
        (look.w0 <= 0 && look.w1 <= 0);

    final perFeature = [
      colorOf.perFeature,
      opacityOf.perFeature,
      width0.perFeature,
      width1.perFeature,
      gap0?.perFeature ?? false,
      gap1?.perFeature ?? false,
      offsetAt0.perFeature,
      offsetAt1.perFeature,
    ].contains(true);
    final same = look(
      colorOf.constant,
      opacityOf.constant,
      width0.constant,
      width1.constant,
      gap0?.constant,
      gap1?.constant,
      offsetAt0.constant,
      offsetAt1.constant,
    );
    if (!perFeature && hidden(same)) return;
    final dash = layer.dash;
    final filter = layer.filter;
    Float64List? styleBreaks;
    for (final feature in source.features) {
      final isPolygon = feature.type == GeometryType.polygon;
      if (!isPolygon && feature.type != GeometryType.lineString) continue;
      if (filter != null && !filter.matches(feature, zoom: zoom)) continue;
      // Values that depend on the feature, for the features drawn only.
      final _LineLook it;
      if (perFeature) {
        // At the next zoom the same, unless the value reads the zoom.
        final w0 = width0.of(feature);
        final g0 = gap0?.of(feature);
        final o0 = offsetAt0.of(feature);
        it = look(
          colorOf.of(feature),
          opacityOf.of(feature),
          w0,
          width1.ofOr(feature, w0),
          g0,
          g0 == null ? null : gap1!.ofOr(feature, g0),
          o0,
          offsetAt1.ofOr(feature, o0),
        );
      } else {
        it = same;
      }
      if (hidden(it)) continue;
      final hasOffset = it.offset0 != 0 || it.offset1 != 0;
      if (hasOffset) _enableBeside();
      // Lines just outside the tile still reach into it by half their
      // width, and by their offset (a tile is 512 logical pixels at its own
      // zoom).
      final margin =
          source.extent ~/ 32 +
          (math.max(it.offset0.abs(), it.offset1.abs()) * source.extent / 512)
              .ceil();
      // Where along the whole line this piece runs, and its colors.
      double? start, end;
      ({Float64List shares, Float64List values})? known;
      ColorStops? stops;
      Float64List? breaks;
      if ((colorsAlong || trimSlot >= 0) && !isPolygon) {
        start = _number(feature[lineStartProperty]);
        end = _number(feature[lineEndProperty]);
        if (feature[lineAlongProperty] case final String code) {
          known = decodeProgress(code);
        }
        if (start != null && end != null && colorsAlong) {
          if (layer.pointColors) {
            final code = feature[lineColorsProperty];
            stops = code is String ? decodeColorStops(code) : null;
            breaks = stops?.breaks();
          }
          if (stops == null && styleStops != null) {
            stops = styleStops;
            breaks = styleBreaks ??= styleStops.breaks();
          }
        }
      }
      for (final path in feature.decodeGeometry()) {
        if (path.length < 4) continue;
        if (!_touchesTile(path, source.extent, margin)) continue;
        final scene = _toScene(path, source.extent);
        final first = positions.length ~/ 3;
        var line = draper?.densify(scene, closed: isPolygon) ?? scene;
        Float32List? pointColors;
        Float64List? progress;
        if (start != null && end != null) {
          progress = progressAlong(line, start, end, known: known);
          if (stops != null) {
            final split = splitAt(line, progress, breaks!);
            line = split.line;
            progress = split.progress;
            pointColors = linearColorsAt(stops, progress, it.opacity);
          }
        }
        lines.addLine(
          line,
          closed: isPolygon,
          width0: it.w0,
          width1: it.w1,
          r: it.r,
          g: it.g,
          b: it.b,
          a: it.alpha,
          cap: layer.cap,
          join: layer.join,
          dash: dash != null && dash.isNotEmpty ? dash[0] : 0,
          gap: dash != null && dash.length > 1 ? dash[1] : 0,
          offset0: it.offset0,
          offset1: it.offset1,
          pattern: pattern,
          pointColors: pointColors,
          progress: progress,
          trimSlot: trimSlot,
        );
        _groundStroke(first, offset: hasOffset ? it.offset0 : null);
      }
    }
  }

  void _buildCircle(CircleStyle layer, MvtLayer source) {
    final values = [
      FeatureNumber(layer.radius, zoom),
      FeatureNumber(layer.radius, zoom + 1),
      FeatureNumber(layer.strokeWidth, zoom),
      FeatureNumber(layer.strokeWidth, zoom + 1),
      FeatureNumber(layer.opacity, zoom),
      FeatureNumber(layer.strokeOpacity, zoom),
    ];
    final fillOf = FeatureColor(layer.color, zoom);
    final strokeOf = FeatureColor(layer.strokeColor, zoom);
    // Diameters at this zoom and the next, the colors and their alphas.
    _CircleLook look(List<double> v, Color fill, Color stroke) {
      final fillAlpha = fill.a * v[4].clamp(0.0, 1.0);
      final strokeAlpha = stroke.a * v[5].clamp(0.0, 1.0);
      final d0 = 2 * v[0], d1 = 2 * v[1], s0 = 2 * v[2], s1 = 2 * v[3];
      return (
        d0: d0,
        d1: d1,
        s0: s0,
        s1: s1,
        fill: fill,
        fillAlpha: fillAlpha,
        stroke: stroke,
        strokeAlpha: strokeAlpha,
        hasFill: fillAlpha > 0 && (d0 > 0 || d1 > 0),
        hasStroke: strokeAlpha > 0 && (s0 > 0 || s1 > 0),
      );
    }

    final perFeature =
        fillOf.perFeature ||
        strokeOf.perFeature ||
        values.any((v) => v.perFeature);
    final same = look(
      [for (final v in values) v.constant],
      fillOf.constant,
      strokeOf.constant,
    );
    if (!perFeature && !same.hasFill && !same.hasStroke) return;
    final filter = layer.filter;
    final extent = source.extent;
    for (final feature in source.features) {
      if (filter != null && !filter.matches(feature, zoom: zoom)) continue;
      // Values that depend on the feature, for the features drawn only.
      final _CircleLook it;
      if (perFeature) {
        // At the next zoom the same, unless the value reads the zoom.
        final r0 = values[0].of(feature), s0 = values[2].of(feature);
        it = look(
          [
            r0,
            values[1].ofOr(feature, r0),
            s0,
            values[3].ofOr(feature, s0),
            values[4].of(feature),
            values[5].of(feature),
          ],
          fillOf.of(feature),
          strokeOf.of(feature),
        );
      } else {
        it = same;
      }
      if (!it.hasFill && !it.hasStroke) continue;
      for (final path in feature.decodeGeometry()) {
        for (var i = 0; i + 1 < path.length; i += 2) {
          // Every tile draws the circles of its own points; those of the
          // neighbors end at the edge.
          final px = path[i], py = path[i + 1];
          if (px < 0 || py < 0 || px >= extent || py >= extent) continue;
          final scene = _toScene(Int32List.fromList([px, py]), extent);
          final first = positions.length ~/ 3;
          if (it.hasStroke) {
            // The outline is a larger circle under the fill.
            lines.addCircle(
              scene[0],
              scene[1],
              width0: it.d0 + it.s0,
              width1: it.d1 + it.s1,
              r: srgbToLinear(it.stroke.r),
              g: srgbToLinear(it.stroke.g),
              b: srgbToLinear(it.stroke.b),
              a: it.strokeAlpha,
            );
          }
          if (it.hasFill) {
            lines.addCircle(
              scene[0],
              scene[1],
              width0: it.d0,
              width1: it.d1,
              r: srgbToLinear(it.fill.r),
              g: srgbToLinear(it.fill.g),
              b: srgbToLinear(it.fill.b),
              a: it.fillAlpha,
            );
          }
          _groundStroke(first);
        }
      }
    }
  }

  double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  void _buildExtrusion(ExtrusionStyle layer, MvtLayer source) {
    final colorOf = FeatureColor(layer.color, zoom);
    final opacityOf = FeatureNumber(layer.opacity, zoom);
    if (!opacityOf.perFeature && opacityOf.constant <= 0) return;
    final filter = layer.filter;
    final colorKey = layer.colorProperty;
    for (final feature in source.features) {
      if (feature.type != GeometryType.polygon) continue;
      if (filter != null && !filter.matches(feature, zoom: zoom)) continue;
      final opacity = opacityOf.of(feature).clamp(0.0, 1.0);
      if (opacity <= 0) continue;
      final (top: height, :bottom) = extrusionHeightsOf(layer, feature, zoom);
      if (height <= bottom) continue;
      var color = colorOf.of(feature);
      if (colorKey != null) {
        final value = feature[colorKey];
        if (value is String) color = parseCssColor(value) ?? color;
      }
      final r = srgbToLinear(color.r);
      final g = srgbToLinear(color.g);
      final b = srgbToLinear(color.b);
      final a = color.a * opacity;
      final rings = feature.decodeGeometry();
      for (final polygon in classifyRings(rings)) {
        if (!_touchesTile(polygon.first, source.extent, 0)) continue;
        _addExtrusion(
          polygon,
          source.extent,
          bottom * unitsPerMeter,
          height * unitsPerMeter,
          r,
          g,
          b,
          a,
        );
      }
    }
  }

  void _addExtrusion(
    List<Int32List> polygon,
    int extent,
    double bottom,
    double top,
    double r,
    double g,
    double b,
    double a,
  ) {
    var total = 0;
    for (final ring in polygon) {
      total += ring.length;
    }
    final flat = Float64List(total);
    final holes = <int>[];
    final ringStarts = <int>[];
    var offset = 0;
    for (var i = 0; i < polygon.length; i++) {
      if (i > 0) holes.add(offset ~/ 2);
      ringStarts.add(offset);
      final scene = _toScene(polygon[i], extent);
      flat.setRange(offset, offset + scene.length, scene);
      offset += scene.length;
    }
    ringStarts.add(offset);

    // The block stands level on the ground under its middle, and its walls
    // reach down to the lowest ground it touches.
    var ground = level;
    if (draper != null) {
      final outer = ringStarts[1];
      var sumX = 0.0, sumZ = 0.0, lowest = double.infinity;
      for (var i = 0; i < outer; i += 2) {
        sumX += flat[i];
        sumZ += flat[i + 1];
        final h = groundAt(flat[i], flat[i + 1]);
        if (h < lowest) lowest = h;
      }
      final count = outer ~/ 2;
      ground = groundAt(sumX / count, sumZ / count);
      if (bottom <= 0) bottom = math.min(lowest - ground, 0);
    }
    top += ground;
    bottom += ground;
    if (top > maxHeight) maxHeight = top;
    if (bottom < minHeight) minHeight = bottom;

    // Roof.
    final triangles = earcut(flat, holes);
    final height = top - bottom;
    if (triangles.isNotEmpty) {
      final baseIndex = ePositions.length ~/ 3;
      for (var i = 0; i < flat.length; i += 2) {
        ePositions.add3(flat[i], top, flat[i + 1]);
        eNormals.add3(0, 1, 0);
        eHeights.add2(1, height);
        eColors.add4(r, g, b, a);
      }
      for (var i = 0; i + 2 < triangles.length; i += 3) {
        // Earcut returns clockwise triangles in a y-down plane; scene z is
        // flipped, so swap two corners to keep the roof facing up.
        eIndices.addTriangle(
          baseIndex + triangles[i],
          baseIndex + triangles[i + 2],
          baseIndex + triangles[i + 1],
        );
      }
    }

    // Walls: one quad per ring edge, with its own flat normal.
    for (var ringIndex = 0; ringIndex + 1 < ringStarts.length; ringIndex++) {
      final start = ringStarts[ringIndex];
      final end = ringStarts[ringIndex + 1];
      final count = (end - start) ~/ 2;
      if (count < 3) continue;
      // Signed area tells which side of each edge faces outward.
      var area = 0.0;
      for (var i = 0; i < count; i++) {
        final j = (i + 1) % count;
        area +=
            flat[start + i * 2] * flat[start + j * 2 + 1] -
            flat[start + j * 2] * flat[start + i * 2 + 1];
      }
      // Holes wind opposite to their outer ring, so the same rule turns
      // their walls to face into the hole.
      final sign = area > 0 ? 1.0 : -1.0;
      for (var i = 0; i < count; i++) {
        final j = (i + 1) % count;
        final x0 = flat[start + i * 2], z0 = flat[start + i * 2 + 1];
        final x1 = flat[start + j * 2], z1 = flat[start + j * 2 + 1];
        final ex = x1 - x0, ez = z1 - z0;
        final length = math.sqrt(ex * ex + ez * ez);
        if (length < 1e-6) continue;
        final nx = sign * ez / length;
        final nz = -sign * ex / length;
        final v = ePositions.length ~/ 3;
        ePositions
          ..add3(x0, bottom, z0)
          ..add3(x1, bottom, z1)
          ..add3(x1, top, z1)
          ..add3(x0, top, z0);
        for (var k = 0; k < 4; k++) {
          eNormals.add3(nx, 0, nz);
          eColors.add4(r, g, b, a);
        }
        eHeights
          ..add2(0, height)
          ..add2(0, height)
          ..add2(1, height)
          ..add2(1, height);
        if (sign > 0) {
          eIndices
            ..addTriangle(v, v + 2, v + 1)
            ..addTriangle(v, v + 3, v + 2);
        } else {
          eIndices
            ..addTriangle(v, v + 1, v + 2)
            ..addTriangle(v, v + 2, v + 3);
        }
      }
    }
  }

  void _buildSymbols(
    SymbolStyle layer,
    MvtLayer source,
    int styleIndex,
    int layerCount,
  ) {
    final filter = layer.filter;
    final extent = source.extent;
    final scale = tileSize / extent;
    final half = extent / 2;
    // Later style layers are more important, as in MapLibre styles.
    final layerRank = (layerCount - styleIndex) * 1e7;
    final sortProperty = layer.sortProperty;
    final sortKey = layer.sortKey;
    final sortOf = sortKey == null ? null : FeatureNumber(sortKey, zoom);
    final size = layer.size.at(zoom);
    final unitsPerPixel = WebMercator.unitsPerPixel(zoom);
    final iconExpression = layer.icon;
    final iconOf = iconExpression == null
        ? null
        : compiledExpression(iconExpression);
    // Which images the sprite sheet has: a `coalesce` of images passes over
    // those it lacks. Without a sprite sheet every name counts.
    final hasImage = job.sprites?.containsKey;
    // What a label looks like, at the zoom its picture is drawn for: worked
    // out for each feature where it depends on the feature.
    final lookZoom = zoom + 0.5;
    final sizeOf = FeatureNumber(layer.size, lookZoom);
    final colorOf = FeatureColor(layer.color, lookZoom);
    final haloColorOf = FeatureColor(layer.haloColor, lookZoom);
    final haloWidthOf = FeatureNumber(layer.haloWidth, lookZoom);
    final iconSizeOf = FeatureNumber(layer.iconSize, lookZoom);
    final iconRotateOf = FeatureNumber(layer.iconRotate, lookZoom);
    final iconOpacityOf = FeatureNumber(layer.iconOpacity, lookZoom);
    final looksDiffer = [
      sizeOf.perFeature,
      colorOf.perFeature,
      haloColorOf.perFeature,
      haloWidthOf.perFeature,
      iconSizeOf.perFeature,
      iconRotateOf.perFeature,
      iconOpacityOf.perFeature,
    ].contains(true);

    for (final feature in source.features) {
      if (filter != null && !filter.matches(feature, zoom: zoom)) continue;
      final text = labelTextOf(layer, feature, zoom: zoom);
      final iconName = layer.iconImage;
      final icon = iconOf != null
          ? iconOf.text(feature, zoom, hasImage: hasImage)
          : iconName == null
          ? null
          : fillTemplate(iconName, (key) => feature[key]);
      if (text == null && icon == null) continue;
      final label = text ?? '';
      final sort = sortOf != null
          ? sortOf.of(feature)
          : sortProperty != null
          ? _number(feature[sortProperty])
          : 0.0;
      final rank =
          layerRank +
          (sort == null || sort.isNaN
              ? _lastInLayer
              : _withinLayer(layer.sortDescending ? -sort : sort));
      final look = looksDiffer
          ? LabelLook(
              size: sizeOf.perFeature ? sizeOf.of(feature) : null,
              color: colorOf.perFeature ? colorOf.of(feature).toARGB32() : null,
              haloColor: haloColorOf.perFeature
                  ? haloColorOf.of(feature).toARGB32()
                  : null,
              haloWidth: haloWidthOf.perFeature
                  ? haloWidthOf.of(feature)
                  : null,
              iconSize: iconSizeOf.perFeature ? iconSizeOf.of(feature) : null,
              iconRotate: iconRotateOf.perFeature
                  ? iconRotateOf.of(feature)
                  : null,
              iconOpacity: iconOpacityOf.perFeature
                  ? iconOpacityOf.of(feature)
                  : null,
            )
          : null;

      if (layer.placement == SymbolPlacement.point) {
        if (feature.type == GeometryType.point) {
          for (final path in feature.decodeGeometry()) {
            for (var i = 0; i + 1 < path.length; i += 2) {
              final x = path[i], y = path[i + 1];
              // A point belongs to exactly one tile; the buffer copies in
              // neighboring tiles are skipped.
              if (x < 0 || y < 0 || x >= extent || y >= extent) continue;
              labels.add(
                LabelCandidate(
                  text: label,
                  icon: icon,
                  x: (x - half) * scale,
                  y: groundAt((x - half) * scale, (half - y) * scale),
                  z: (half - y) * scale,
                  styleIndex: styleIndex,
                  rank: rank,
                  look: look,
                ),
              );
            }
          }
        } else if (feature.type == GeometryType.polygon) {
          final rings = feature.decodeGeometry();
          if (rings.isEmpty) continue;
          final c = ringCentroid(rings.first);
          if (c == null) continue;
          if (c.$1 < 0 || c.$2 < 0 || c.$1 >= extent || c.$2 >= extent) {
            continue;
          }
          labels.add(
            LabelCandidate(
              text: label,
              icon: icon,
              x: (c.$1 - half) * scale,
              y: groundAt((c.$1 - half) * scale, (half - c.$2) * scale),
              z: (half - c.$2) * scale,
              styleIndex: styleIndex,
              rank: rank,
              look: look,
            ),
          );
        }
        continue;
      }

      if (feature.type != GeometryType.lineString) continue;
      // A rough width, enough to decide whether the label fits; the real
      // glyph metrics are only known on the UI isolate.
      final iconScale = look?.iconSize ?? layer.iconSize.at(zoom);
      final iconWidth = icon == null
          ? 0.0
          : (job.sprites?[icon]?.displayWidth ?? 16) * iconScale;
      final estimatedWidth =
          math.max(label.length * (look?.size ?? size) * 0.58, iconWidth) *
          unitsPerPixel;
      for (final path in feature.decodeGeometry()) {
        if (layer.upright) {
          _placeUpright(
            _toScene(path, extent),
            label,
            icon,
            styleIndex,
            rank,
            unitsPerPixel,
            look,
          );
        } else {
          _placeAlongLine(
            _toScene(path, extent),
            label,
            icon,
            estimatedWidth,
            styleIndex,
            rank,
            unitsPerPixel,
            look,
          );
        }
      }
    }
  }

  /// Places labels that face the screen (road shields) along [line], about
  /// every 300 logical pixels.
  void _placeUpright(
    Float64List line,
    String text,
    String? icon,
    int styleIndex,
    double rank,
    double unitsPerPixel,
    LabelLook? look,
  ) {
    final n = line.length ~/ 2;
    if (n < 2) return;
    final cumulative = Float64List(n);
    for (var i = 1; i < n; i++) {
      final dx = line[i * 2] - line[i * 2 - 2];
      final dz = line[i * 2 + 1] - line[i * 2 - 1];
      cumulative[i] = cumulative[i - 1] + math.sqrt(dx * dx + dz * dz);
    }
    final total = cumulative[n - 1];
    final spacing = 300 * unitsPerPixel;
    // A stub of road is not worth a shield.
    if (total < spacing * 0.25) return;
    final count = math.max(1, (total / spacing).round());
    final halfTile = tileSize / 2;
    for (var k = 0; k < count; k++) {
      final at = _pointAt(line, cumulative, total * (k + 0.5) / count);
      // Anchors in the buffer belong to the neighboring tile.
      if (at.$1 < -halfTile ||
          at.$2 <= -halfTile ||
          at.$1 >= halfTile ||
          at.$2 > halfTile) {
        continue;
      }
      labels.add(
        LabelCandidate(
          text: text,
          icon: icon,
          x: at.$1,
          y: groundAt(at.$1, at.$2),
          z: at.$2,
          styleIndex: styleIndex,
          rank: rank,
          look: look,
        ),
      );
    }
  }

  void _placeAlongLine(
    Float64List line,
    String text,
    String? icon,
    double labelWidth,
    int styleIndex,
    double rank,
    double unitsPerPixel,
    LabelLook? look,
  ) {
    final n = line.length ~/ 2;
    if (n < 2) return;
    final cumulative = Float64List(n);
    for (var i = 1; i < n; i++) {
      final dx = line[i * 2] - line[i * 2 - 2];
      final dz = line[i * 2 + 1] - line[i * 2 - 1];
      cumulative[i] = cumulative[i - 1] + math.sqrt(dx * dx + dz * dz);
    }
    final total = cumulative[n - 1];
    if (total < labelWidth * 1.1) return;

    // Repeat along long lines, roughly every 400 logical pixels.
    final spacing = math.max(400 * unitsPerPixel, labelWidth * 2.5);
    final count = math.max(1, (total / spacing).floor());
    final halfTile = tileSize / 2;
    for (var k = 0; k < count; k++) {
      final at = total * (k + 0.5) / count;
      final from = at - labelWidth / 2;
      final to = at + labelWidth / 2;
      if (from < 0 || to > total) continue;

      // Find the segment holding the anchor.
      var segment = 1;
      while (segment < n - 1 && cumulative[segment] < at) {
        segment++;
      }
      final x0 = line[segment * 2 - 2], z0 = line[segment * 2 - 1];
      final x1 = line[segment * 2], z1 = line[segment * 2 + 1];
      final segmentLength = cumulative[segment] - cumulative[segment - 1];
      if (segmentLength <= 0) continue;
      final t = (at - cumulative[segment - 1]) / segmentLength;
      final ax = x0 + (x1 - x0) * t;
      final az = z0 + (z1 - z0) * t;
      // Anchors in the buffer belong to the neighboring tile.
      if (ax < -halfTile ||
          az <= -halfTile ||
          ax >= halfTile ||
          az > halfTile) {
        continue;
      }

      // The text bends with the line, but not around corners: the stretch
      // under it must not fold back, and no single bend may be sharp.
      final start = _pointAt(line, cumulative, from);
      final end = _pointAt(line, cumulative, to);
      final cdx = end.$1 - start.$1, cdz = end.$2 - start.$2;
      final chord = math.sqrt(cdx * cdx + cdz * cdz);
      if (chord < labelWidth * 0.7) continue;
      final angle = math.atan2(cdz, cdx);
      var readable = true;
      double? previous;
      for (var i = 1; i < n; i++) {
        if (cumulative[i] < from || cumulative[i - 1] > to) continue;
        final sdx = line[i * 2] - line[i * 2 - 2];
        final sdz = line[i * 2 + 1] - line[i * 2 - 1];
        final direction = math.atan2(sdz, sdx);
        if (_turn(direction - angle).abs() > 0.9 ||
            (previous != null && _turn(direction - previous).abs() > 0.55)) {
          readable = false;
          break;
        }
        previous = direction;
      }
      if (!readable) continue;

      // The stretch of line the label may use, with room to spare for the
      // zooms at which the text is longer on the ground.
      final pathFrom = math.max(0.0, from - labelWidth * 0.3);
      final pathTo = math.min(total, to + labelWidth * 0.3);
      final first = _pointAt(line, cumulative, pathFrom);
      final last = _pointAt(line, cumulative, pathTo);
      final path = <double>[first.$1, first.$2];
      for (var i = 0; i < n; i++) {
        if (cumulative[i] > pathFrom && cumulative[i] < pathTo) {
          path
            ..add(line[i * 2])
            ..add(line[i * 2 + 1]);
        }
      }
      path
        ..add(last.$1)
        ..add(last.$2);

      labels.add(
        LabelCandidate(
          text: text,
          icon: icon,
          x: ax,
          // The label lies level: high enough to clear the ground under its
          // whole length.
          y: math.max(
            groundAt(ax, az),
            math.max(groundAt(start.$1, start.$2), groundAt(end.$1, end.$2)),
          ),
          z: az,
          styleIndex: styleIndex,
          rank: rank,
          angle: angle,
          lineLength: pathTo - pathFrom,
          path: Float64List.fromList(path),
          pathAnchor: at - pathFrom,
          look: look,
        ),
      );
    }
  }

  /// An angle difference brought into -pi..pi.
  static double _turn(double delta) {
    var d = delta;
    while (d > math.pi) {
      d -= 2 * math.pi;
    }
    while (d < -math.pi) {
      d += 2 * math.pi;
    }
    return d;
  }

  (double, double) _pointAt(
    Float64List line,
    Float64List cumulative,
    double distance,
  ) {
    final n = cumulative.length;
    var segment = 1;
    while (segment < n - 1 && cumulative[segment] < distance) {
      segment++;
    }
    final length = cumulative[segment] - cumulative[segment - 1];
    final t = length <= 0
        ? 0.0
        : ((distance - cumulative[segment - 1]) / length).clamp(0.0, 1.0);
    return (
      line[segment * 2 - 2] + (line[segment * 2] - line[segment * 2 - 2]) * t,
      line[segment * 2 - 1] +
          (line[segment * 2 + 1] - line[segment * 2 - 1]) * t,
    );
  }
}
