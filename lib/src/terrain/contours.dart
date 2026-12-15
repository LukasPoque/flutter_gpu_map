import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import '../geometry/buffers.dart';
import '../geometry/line_mesher.dart';
import '../geometry/terrain_drape.dart';
import '../geometry/tile_mesh.dart';
import 'elevation_tile.dart';
import 'terrain_grid.dart';

/// One contour line: the points where the ground is at [level].
class ContourLine {
  /// Creates a contour line.
  ContourLine(this.level, this.points, {required this.closed});

  /// The height of the line in meters.
  final double level;

  /// Interleaved `x, y` in grid coordinates: 0 to the number of cells along
  /// each side, `y` growing south.
  final Float64List points;

  /// Whether the line returns to its first point (a hilltop or hollow
  /// inside the grid).
  final bool closed;
}

/// Traces the contour lines of a square height field every [interval]
/// meters, by marching squares.
///
/// [heights] holds `cells + 1` heights per side, row by row from the north.
/// Lines are returned whole: a line crossing many squares is one polyline.
List<ContourLine> traceContours(
  Float32List heights,
  int cells,
  double interval,
) {
  assert(heights.length == (cells + 1) * (cells + 1));
  assert(interval > 0);
  final side = cells + 1;
  var low = double.infinity, high = double.negativeInfinity;
  for (final h in heights) {
    if (h < low) low = h;
    if (h > high) high = h;
  }
  final lines = <ContourLine>[];
  if (!low.isFinite || high - low < 1e-6) return lines;

  // A crossing lies on one edge of the grid; edges are numbered so that the
  // two squares sharing an edge name the same crossing.
  int horizontal(int i, int j) => (j * side + i) * 2;
  int vertical(int i, int j) => (j * side + i) * 2 + 1;

  final first = (low / interval).floor() + 1;
  final last = (high / interval).ceil() - 1;
  for (var step = first; step <= last; step++) {
    // Nudged off the exact value so that no grid point lies on the line.
    final level = step * interval;
    final at = level + interval * 1e-6;
    // Segments as pairs of edge ids.
    final segments = <int>[];
    for (var j = 0; j < cells; j++) {
      for (var i = 0; i < cells; i++) {
        final row = j * side + i;
        final nw = heights[row] > at, ne = heights[row + 1] > at;
        final sw = heights[row + side] > at, se = heights[row + side + 1] > at;
        final index = (nw ? 8 : 0) | (ne ? 4 : 0) | (se ? 2 : 0) | (sw ? 1 : 0);
        if (index == 0 || index == 15) continue;
        final n = horizontal(i, j), s = horizontal(i, j + 1);
        final w = vertical(i, j), e = vertical(i + 1, j);
        switch (index) {
          case 1 || 14:
            segments
              ..add(w)
              ..add(s);
          case 2 || 13:
            segments
              ..add(s)
              ..add(e);
          case 3 || 12:
            segments
              ..add(w)
              ..add(e);
          case 4 || 11:
            segments
              ..add(n)
              ..add(e);
          case 6 || 9:
            segments
              ..add(n)
              ..add(s);
          case 7 || 8:
            segments
              ..add(n)
              ..add(w);
          case 5 || 10:
            // A saddle: the middle decides which corners are joined.
            final middle =
                (heights[row] +
                    heights[row + 1] +
                    heights[row + side] +
                    heights[row + side + 1]) /
                4;
            final joined = (middle > at) == (index == 5);
            if (joined) {
              segments
                ..add(n)
                ..add(w)
                ..add(s)
                ..add(e);
            } else {
              segments
                ..add(n)
                ..add(e)
                ..add(s)
                ..add(w);
            }
        }
      }
    }
    if (segments.isEmpty) continue;
    _chain(segments, heights, side, at, level, lines);
  }
  return lines;
}

/// Joins [segments] (pairs of edge ids) into polylines and appends them to
/// [out].
void _chain(
  List<int> segments,
  Float32List heights,
  int side,
  double at,
  double level,
  List<ContourLine> out,
) {
  final count = segments.length ~/ 2;
  // Every edge is touched by at most two segments.
  final byEdge = <int, int>{};
  final second = <int, int>{};
  for (var s = 0; s < count; s++) {
    for (final edge in [segments[s * 2], segments[s * 2 + 1]]) {
      if (byEdge.containsKey(edge)) {
        second[edge] = s;
      } else {
        byEdge[edge] = s;
      }
    }
  }
  final used = Uint8List(count);

  int? other(int edge, int segment) {
    final a = byEdge[edge], b = second[edge];
    if (a != null && a != segment && used[a] == 0) return a;
    if (b != null && b != segment && used[b] == 0) return b;
    return null;
  }

  /// Follows the line from [edge] of [segment] to its end, collecting the
  /// edges passed.
  List<int> walk(int segment, int edge) {
    final edges = <int>[];
    var s = segment, e = edge;
    while (true) {
      final next = other(e, s);
      if (next == null) break;
      used[next] = 1;
      e = segments[next * 2] == e ? segments[next * 2 + 1] : segments[next * 2];
      edges.add(e);
      s = next;
    }
    return edges;
  }

  void point(int edge, List<double> into) {
    final node = edge >> 1;
    final i = node % side, j = node ~/ side;
    final h0 = heights[node];
    if (edge.isEven) {
      final h1 = heights[node + 1];
      into
        ..add(i + (at - h0) / (h1 - h0))
        ..add(j.toDouble());
    } else {
      final h1 = heights[node + side];
      into
        ..add(i.toDouble())
        ..add(j + (at - h0) / (h1 - h0));
    }
  }

  for (var s = 0; s < count; s++) {
    if (used[s] != 0) continue;
    used[s] = 1;
    final a = segments[s * 2], b = segments[s * 2 + 1];
    final forward = walk(s, b);
    final closed = forward.isNotEmpty && forward.last == a;
    final backward = closed ? const <int>[] : walk(s, a);
    final edges = [...backward.reversed, a, b, ...forward];
    if (closed) edges.removeLast();
    final points = <double>[];
    for (final edge in edges) {
      point(edge, points);
    }
    if (points.length >= 4) {
      out.add(ContourLine(level, Float64List.fromList(points), closed: closed));
    }
  }
}

/// The heights of [tile] on a grid of [cells] squares per side, sampled
/// from [dem], the elevation tile [demId] that contains it.
///
/// Where [tile] lies on an edge of [dem], [neighbors] gives the elevation
/// tiles across it (see [elevationNeighbors]), so that the tiles on both
/// sides get the same heights along that edge and their lines meet.
Float32List sampleHeights(
  TileId tile,
  int cells,
  TileId demId,
  ElevationTile dem, {
  ElevationNeighbors? neighbors,
}) {
  assert(tile.isDescendantOrSelf(demId));
  final side = cells + 1;
  final out = Float32List(side * side);
  final scale = 1 / (1 << (tile.z - demId.z));
  final u0 = (tile.x - (demId.x << (tile.z - demId.z))) * scale;
  final v0 = (tile.y - (demId.y << (tile.z - demId.z))) * scale;
  for (var j = 0; j < side; j++) {
    for (var i = 0; i < side; i++) {
      out[j * side + i] = dem.sample(
        u0 + i / cells * scale,
        v0 + j / cells * scale,
        neighbors: neighbors,
      );
    }
  }
  return out;
}

/// The input of [buildContourMesh]. Plain data, so the job can be handed to
/// a background isolate.
class ContourBuildJob {
  /// Creates a build job.
  ContourBuildJob({
    required this.tile,
    required this.heights,
    required this.cells,
    required this.interval,
    required this.majorEvery,
    required this.color,
    required this.majorColor,
    required this.width,
    required this.majorWidth,
    this.terrain,
    this.labelSize = 0,
    this.labelAll = false,
  });

  /// The tile the contours are for.
  final TileId tile;

  /// `cells + 1` heights in meters per side, row by row from the north.
  final Float32List heights;

  /// The number of squares along each side of [heights].
  final int cells;

  /// The height between two neighboring lines, in meters.
  final double interval;

  /// Every this many lines one is a major line.
  final int majorEvery;

  /// Linear `r, g, b, a` of ordinary and of major lines.
  final List<double> color, majorColor;

  /// Stroke widths of ordinary and of major lines, in logical pixels.
  final double width, majorWidth;

  /// The terrain surface over [tile] to lay the lines on, or null on a flat
  /// map.
  final TerrainGrid? terrain;

  /// The font size of the heights written on the lines, in logical pixels;
  /// 0 for none. With major lines only those are labeled, unless
  /// [labelAll].
  final double labelSize;

  /// Whether every line carries its height, not only the major ones: for
  /// close views, which show few major lines.
  final bool labelAll;
}

/// What [buildContourMesh] makes of one tile.
class ContourMeshData {
  /// Creates the result of a build.
  ContourMeshData(this.mesh, this.labels);

  /// The lines, for the flat material.
  final FlatMeshData mesh;

  /// Where the heights of the lines may be written.
  final List<LabelCandidate> labels;
}

/// The height of a contour line as it is written on the map: whole meters.
String contourLabel(double level) => level.round().toString();

/// An angle difference brought into -pi..pi.
double _turn(double delta) {
  var d = delta;
  while (d > math.pi) {
    d -= 2 * math.pi;
  }
  while (d < -math.pi) {
    d += 2 * math.pi;
  }
  return d;
}

/// Finds places along a contour line where its height can be written.
///
/// [line] holds interleaved `x, z` in tile-local scene units, [labelWidth]
/// is the room the text needs along the line and [tileSize] the side of the
/// tile, both in the same units. A label is tried every [spacing] along the
/// line; where the line turns too sharply to read text along it, a place a
/// little further on is tried instead. [heightAt] gives the height of the
/// ground for labels on terrain.
List<LabelCandidate> placeContourLabels(
  Float64List line, {
  required String text,
  required double labelWidth,
  required double tileSize,
  required double spacing,
  double rank = 0,
  double Function(double x, double z)? heightAt,
}) {
  final n = line.length ~/ 2;
  final out = <LabelCandidate>[];
  if (n < 2) return out;
  final cumulative = Float64List(n);
  for (var i = 1; i < n; i++) {
    final dx = line[i * 2] - line[i * 2 - 2];
    final dz = line[i * 2 + 1] - line[i * 2 - 1];
    cumulative[i] = cumulative[i - 1] + math.sqrt(dx * dx + dz * dz);
  }
  final total = cumulative[n - 1];
  if (total < labelWidth * 1.5) return out;

  (double, double) pointAt(double distance) {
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

  /// A label around [at], or null when the line there cannot carry one.
  LabelCandidate? tryAt(double at) {
    final from = at - labelWidth / 2, to = at + labelWidth / 2;
    if (from < 0 || to > total) return null;
    final (ax, az) = pointAt(at);
    // Anchors beyond the tile belong to its neighbor.
    final half = tileSize / 2;
    if (ax < -half || az <= -half || ax >= half || az > half) return null;

    // Text bends with the line, but not around corners.
    final start = pointAt(from), end = pointAt(to);
    final cdx = end.$1 - start.$1, cdz = end.$2 - start.$2;
    if (math.sqrt(cdx * cdx + cdz * cdz) < labelWidth * 0.8) return null;
    final angle = math.atan2(cdz, cdx);
    double? previous;
    for (var i = 1; i < n; i++) {
      if (cumulative[i] < from || cumulative[i - 1] > to) continue;
      final direction = math.atan2(
        line[i * 2 + 1] - line[i * 2 - 1],
        line[i * 2] - line[i * 2 - 2],
      );
      // Numbers are short and small: they want a nearly straight stretch,
      // or their digits drift apart.
      if (_turn(direction - angle).abs() > 0.4 ||
          (previous != null && _turn(direction - previous).abs() > 0.25)) {
        return null;
      }
      previous = direction;
    }

    // The stretch the text may use, with room for the zooms at which it is
    // longer on the ground.
    final pathFrom = math.max(0.0, from - labelWidth * 0.3);
    final pathTo = math.min(total, to + labelWidth * 0.3);
    final first = pointAt(pathFrom), last = pointAt(pathTo);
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
    return LabelCandidate(
      text: text,
      x: ax,
      y: heightAt == null
          ? 0
          : math.max(
              heightAt(ax, az),
              math.max(heightAt(start.$1, start.$2), heightAt(end.$1, end.$2)),
            ),
      z: az,
      styleIndex: 0,
      rank: rank,
      angle: angle,
      lineLength: pathTo - pathFrom,
      path: Float64List.fromList(path),
      pathAnchor: at - pathFrom,
    );
  }

  final count = math.max(1, (total / spacing).round());
  for (var k = 0; k < count; k++) {
    final middle = total * (k + 0.5) / count;
    // The middle of the stretch, or the nearest readable place around it.
    for (final shift in const [0.0, 0.15, -0.15, 0.3, -0.3, 0.45, -0.45]) {
      final label = tryAt(middle + shift * total / count);
      if (label != null) {
        out.add(label);
        break;
      }
    }
  }
  return out;
}

/// Builds the contour lines of one tile as a mesh for the flat material,
/// and finds the places to write their heights.
ContourMeshData buildContourMesh(ContourBuildJob job) {
  final labels = <LabelCandidate>[];
  // A tile is 512 logical pixels wide at its own zoom.
  final unitsPerPixel =
      WebMercator.tileSizeUnits(job.tile.z) / WebMercator.tileSize;
  final positions = FloatBuffer(1 << 13);
  final slopes = FloatBuffer(1 << 12);
  final extrusions = FloatBuffer(1 << 13);
  final widths = FloatBuffer(1 << 12);
  final lineInfo = FloatBuffer(1 << 13);
  final colors = FloatBuffer(1 << 13);
  final indices = IndexBuffer(1 << 13);
  final mesher = LineMesher(
    positions: positions,
    extrusions: extrusions,
    widths: widths,
    lineInfo: lineInfo,
    colors: colors,
    indices: indices,
  );
  final tileSize = WebMercator.tileSizeUnits(job.tile.z);
  final terrain = job.terrain;
  final draper = terrain == null || terrain.isFlat
      ? null
      : TerrainDraper(terrain, tileSize);
  final level = terrain != null && terrain.isFlat ? terrain.minHeight : 0.0;

  for (final line in traceContours(job.heights, job.cells, job.interval)) {
    final major =
        job.majorEvery > 0 &&
        (line.level / job.interval).round() % job.majorEvery == 0;
    final c = major ? job.majorColor : job.color;
    final w = major ? job.majorWidth : job.width;
    final n = line.points.length ~/ 2;
    var path = Float64List(n * 2);
    for (var i = 0; i < n; i++) {
      path[i * 2] = (line.points[i * 2] / job.cells - 0.5) * tileSize;
      path[i * 2 + 1] = (0.5 - line.points[i * 2 + 1] / job.cells) * tileSize;
    }
    if (job.labelSize > 0 && (major || job.majorEvery <= 0 || job.labelAll)) {
      final text = contourLabel(line.level);
      labels.addAll(
        placeContourLabels(
          // A closed line comes back to where it started.
          line.closed
              ? Float64List.fromList([...path, path[0], path[1]])
              : path,
          text: text,
          labelWidth: (text.length * 0.6 + 0.6) * job.labelSize * unitsPerPixel,
          tileSize: tileSize,
          spacing: 240 * unitsPerPixel,
          // Round heights first: 1000 before 900, and both before the
          // lines in between.
          rank: !major && job.majorEvery > 0
              ? 2
              : (line.level / job.interval).round() % 10 == 0
              ? 0
              : 1,
          heightAt: draper?.heightAt,
        ),
      );
    }
    if (draper != null) path = draper.densify(path, closed: line.closed);
    final first = positions.length ~/ 3;
    mesher.addLine(
      path,
      closed: line.closed,
      width0: w,
      width1: w,
      r: c[0],
      g: c[1],
      b: c[2],
      a: c[3],
    );
    final count = positions.length ~/ 3;
    for (var v = first; v < count; v++) {
      if (draper == null) {
        positions[v * 3 + 1] = level;
        continue;
      }
      final x = positions[v * 3], z = positions[v * 3 + 2];
      positions[v * 3 + 1] = draper.heightAt(x, z);
      final (dx, dz) = draper.slopeBeside(
        x,
        z,
        extrusions[v * 3],
        extrusions[v * 3 + 2],
      );
      slopes.add2(dx, dz);
    }
  }
  return ContourMeshData(
    FlatMeshData(
      positions: positions.takeBytes(),
      extrusions: extrusions.takeBytes(),
      widths: widths.takeBytes(),
      lineInfo: lineInfo.takeBytes(),
      colors: colors.takeBytes(),
      indices: indices.takeBytes(),
      slopes: draper == null ? null : slopes.takeBytes(),
    ),
    labels,
  );
}

/// The height between contour lines that suits tiles of [zoom]: wide apart
/// on a map of a country, close together on a hiking map, and closer still
/// on a view of a single slope.
double contourIntervalFor(int zoom) => switch (zoom) {
  <= 9 => 500,
  10 => 200,
  11 || 12 => 100,
  13 => 50,
  14 => 20,
  _ => 10,
};

/// sRGB channel to linear light.
double contourLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
