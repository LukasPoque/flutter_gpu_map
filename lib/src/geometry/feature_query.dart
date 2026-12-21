import 'dart:math' as math;
import 'dart:typed_data';

import '../mvt/vector_tile.dart';
import '../style/expression_eval.dart';
import '../style/map_style.dart';
import '../style/style_layer.dart';
import 'line_mesher.dart';

/// A feature of a tile that was found under a point.
class FoundFeature {
  /// Creates a find.
  FoundFeature(this.layer, this.feature, {this.height = 0, this.along});

  /// The style layer that draws the feature there.
  final StyleLayer layer;

  /// The feature.
  final MvtFeature feature;

  /// For a building: how high above the ground it was hit, in meters.
  final double height;

  /// For a building: how far along the line of sight it was hit, as
  /// [SightAt] counts it. Null for what lies on the ground.
  final double? along;
}

/// Where the line of sight is at [meters] above the ground: the place as
/// fractions of the tile (0 to 1 from its west and north edges) and how
/// far along the line that is. Null where it never gets there.
typedef SightAt = ({double x, double y, double t})? Function(double meters);

/// The text a symbol layer shows for [feature] on a tile of style zoom
/// [zoom], or null when it has none.
String? labelTextOf(SymbolStyle layer, MvtFeature feature, {double zoom = 0}) {
  final expression = layer.text;
  if (expression != null) {
    final text = compiledExpression(expression).text(feature, zoom);
    if (text == null) return null;
    return layer.uppercase ? text.toUpperCase() : text;
  }
  for (final key in layer.textProperties) {
    final value = feature[key];
    if (value == null) continue;
    // Numbers as MapLibre writes them, `3` rather than `3.0`.
    final text = stringOf(value).trim();
    if (text.isEmpty) continue;
    return layer.uppercase ? text.toUpperCase() : text;
  }
  return null;
}

double? _number(Object? value) => switch (value) {
  final num number => number.toDouble(),
  final String text => double.tryParse(text),
  _ => null,
};

/// How high the top and the underside of [feature] are, in meters, as
/// [layer] extrudes it on a tile of style zoom [zoom].
({double top, double bottom}) extrusionHeightsOf(
  ExtrusionStyle layer,
  MvtFeature feature,
  double zoom,
) {
  final height = layer.height;
  var top = layer.defaultHeight;
  if (height != null) {
    top = height.valueFor(feature, zoom);
  } else if (layer.heightProperty case final key?) {
    top = _number(feature[key]) ?? top;
  }
  final base = layer.base;
  var bottom = 0.0;
  if (base != null) {
    bottom = base.valueFor(feature, zoom);
  } else if (layer.baseProperty case final key?) {
    bottom = _number(feature[key]) ?? 0;
  }
  return (top: top, bottom: bottom);
}

/// The width [layer] draws [feature] at, at [zoom]: with the gap of a
/// casing.
double _lineWidth(LineStyle layer, MvtFeature feature, double zoom) {
  final width = layer.width.valueFor(feature, zoom);
  final gap = layer.gapWidth;
  return gap == null ? width : gap.valueFor(feature, zoom) + 2 * width;
}

/// The radius [layer] draws [feature] at, at [zoom], with its outline; 0
/// where neither the fill nor the outline shows.
double _circleRadius(CircleStyle layer, MvtFeature feature, double zoom) {
  final radius = layer.radius.valueFor(feature, zoom);
  final stroke = layer.strokeWidth.valueFor(feature, zoom);
  if (stroke > 0 &&
      layer.strokeColor.valueFor(feature, zoom).a *
              layer.strokeOpacity.valueFor(feature, zoom) >
          0) {
    // The outline is a larger circle under the fill.
    return radius + stroke;
  }
  final fill =
      layer.color.valueFor(feature, zoom).a *
      layer.opacity.valueFor(feature, zoom);
  return fill > 0 ? radius : 0;
}

/// Whether [layer] draws [feature] at all at [zoom]: its color, opacity or
/// size may hide it.
bool _drawn(StyleLayer layer, MvtFeature feature, double zoom) =>
    switch (layer) {
      FillStyle() =>
        (layer.pattern != null ? 1.0 : layer.color.valueFor(feature, zoom).a) *
                layer.opacity.valueFor(feature, zoom) >
            0,
      // A patterned line, or one colored along its length, is drawn
      // whatever its color.
      LineStyle() =>
        (layer.pattern == null && layer.gradient == null && !layer.pointColors
                        ? layer.color.valueFor(feature, zoom).a
                        : 1.0) *
                    layer.opacity.valueFor(feature, zoom) >
                0 &&
            _lineWidth(layer, feature, zoom) > 0,
      ExtrusionStyle() => layer.opacity.valueFor(feature, zoom) > 0,
      CircleStyle() => _circleRadius(layer, feature, zoom) > 0,
      SymbolStyle() => true,
    };

/// Whether ([x], [y]) is inside the ring [polygon], given as pairs of
/// coordinates; its last point is joined to its first.
bool pointInPolygon(List<num> polygon, double x, double y) {
  var inside = false;
  final n = polygon.length;
  if (n < 6) return false;
  var px = polygon[n - 2].toDouble(), py = polygon[n - 1].toDouble();
  for (var i = 0; i < n; i += 2) {
    final cx = polygon[i].toDouble(), cy = polygon[i + 1].toDouble();
    if ((cy > y) != (py > y) && x < (px - cx) * (y - cy) / (py - cy) + cx) {
      inside = !inside;
    }
    px = cx;
    py = cy;
  }
  return inside;
}

/// The middle of the area of [ring] (pairs of coordinates), where the label
/// of an area goes; null for a ring without an area.
(double, double)? ringCentroid(Int32List ring) {
  var area = 0.0, cx = 0.0, cy = 0.0;
  final n = ring.length ~/ 2;
  if (n < 3) return null;
  for (var i = 0; i < n; i++) {
    final j = (i + 1) % n;
    final x0 = ring[i * 2].toDouble(), y0 = ring[i * 2 + 1].toDouble();
    final x1 = ring[j * 2].toDouble(), y1 = ring[j * 2 + 1].toDouble();
    final cross = x0 * y1 - x1 * y0;
    area += cross;
    cx += (x0 + x1) * cross;
    cy += (y0 + y1) * cross;
  }
  if (area.abs() < 1e-9) return null;
  return (cx / (3 * area), cy / (3 * area));
}

/// Whether ([x], [y]) is in the polygon [rings]: in its outline and in none
/// of its holes.
bool _inPolygon(List<Int32List> rings, double x, double y) {
  if (rings.isEmpty || !pointInPolygon(rings.first, x, y)) return false;
  for (var i = 1; i < rings.length; i++) {
    if (pointInPolygon(rings[i], x, y)) return false;
  }
  return true;
}

/// The squared distance from ([x], [y]) to the line [path]; with [closed]
/// also to the piece from its last point back to its first.
double _distanceSquared(List<num> path, double x, double y, bool closed) {
  var best = double.infinity;
  final n = path.length;
  if (n == 2) {
    final dx = path[0] - x, dy = path[1] - y;
    return dx * dx + dy * dy;
  }
  for (var i = 0; i + 3 < n || (closed && i + 1 < n); i += 2) {
    final j = (i + 2) % n;
    final ax = path[i].toDouble(), ay = path[i + 1].toDouble();
    final bx = path[j] - ax, by = path[j + 1] - ay;
    final length = bx * bx + by * by;
    final t = length == 0
        ? 0.0
        : (((x - ax) * bx + (y - ay) * by) / length).clamp(0.0, 1.0);
    final dx = ax + bx * t - x, dy = ay + by * t - y;
    final d = dx * dx + dy * dy;
    if (d < best) best = d;
  }
  return best;
}

/// [path] where a line with an [offset] (in units of the tile) is drawn:
/// beside its geometry. Tiles count rows to the south, so the right of the
/// line is the other way than in the scene.
List<num> _drawnPath(Int32List path, double offset, bool closed) => offset == 0
    ? path
    : offsetLine(
        Float64List.fromList([for (final v in path) v.toDouble()]),
        -offset,
        closed: closed,
      );

/// How far along the way from ([x0], [y0]) to ([x1], [y1]) the polygon
/// [rings] begins (0 at the start, 1 at the end), or null when the way
/// never is in it.
double? _entry(
  List<Int32List> rings,
  double x0,
  double y0,
  double x1,
  double y1,
) {
  if (_inPolygon(rings, x0, y0)) return 0;
  // The first edge the way crosses leads in (it starts outside).
  double? first;
  final dx = x1 - x0, dy = y1 - y0;
  for (final ring in rings) {
    final n = ring.length;
    if (n < 6) continue;
    var px = ring[n - 2].toDouble(), py = ring[n - 1].toDouble();
    for (var i = 0; i < n; i += 2) {
      final cx = ring[i].toDouble(), cy = ring[i + 1].toDouble();
      final ex = cx - px, ey = cy - py;
      final cross = dx * ey - dy * ex;
      if (cross != 0) {
        final s = ((px - x0) * ey - (py - y0) * ex) / cross;
        final u = ((px - x0) * dy - (py - y0) * dx) / cross;
        if (s >= 0 && s <= 1 && u >= 0 && u <= 1) {
          if (first == null || s < first) first = s;
        }
      }
      px = cx;
      py = cy;
    }
  }
  return first;
}

/// Finds what [style] draws of [tile] under a point: the building the line
/// of sight meets first, or else the topmost feature on the ground there.
/// Labels are not looked at; they are found on the screen.
///
/// The point is ([x], [y]) on the ground, as fractions of the tile. [zoom]
/// is the camera's, for widths that change with it. [pixel] is the size of
/// a logical pixel at the middle of the map, as a fraction of the tile:
/// the unit lines and circles are drawn in. [reach] widens everything by
/// that much, for the size of a finger. [sightAt] says where the line of
/// sight is at a height, for buildings; without it a building is found by
/// its footprint.
FoundFeature? findFeatureAt(
  MvtTile tile,
  MapStyle style, {
  required double x,
  required double y,
  required double zoom,
  required double pixel,
  double reach = 0,
  SightAt? sightAt,
}) {
  final styleZoom = zoom.floor();

  // Buildings stand in front of what is on the ground.
  FoundFeature? building;
  // Values that depend on the feature are those of its tile.
  final tileZoom = styleZoom.toDouble();
  for (final layer in style.layers) {
    if (layer is! ExtrusionStyle || !layer.isVisibleAt(styleZoom)) continue;
    if (!layer.opacity.dependsOnFeature && layer.opacity.at(zoom) <= 0) {
      continue;
    }
    final source = tile.layers[layer.sourceLayer];
    if (source == null) continue;
    final extent = source.extent.toDouble();
    for (final feature in source.features) {
      if (feature.type != GeometryType.polygon) continue;
      if (layer.filter?.matches(feature, zoom: tileZoom) == false) continue;
      if (!_drawn(layer, feature, zoom)) continue;
      final (top: height, :bottom) = extrusionHeightsOf(
        layer,
        feature,
        tileZoom,
      );
      if (height <= bottom) continue;
      final top = sightAt?.call(height), foot = sightAt?.call(bottom);
      for (final polygon in classifyRings(feature.decodeGeometry())) {
        double? along;
        var hitHeight = height;
        if (top == null || foot == null) {
          if (!_inPolygon(polygon, x * extent, y * extent)) continue;
          along = double.maxFinite;
        } else {
          final s = _entry(
            polygon,
            top.x * extent,
            top.y * extent,
            foot.x * extent,
            foot.y * extent,
          );
          if (s == null) continue;
          along = top.t + (foot.t - top.t) * s;
          hitHeight = height + (bottom - height) * s;
        }
        if (building == null || along < building.along!) {
          building = FoundFeature(
            layer,
            feature,
            height: hitHeight,
            along: along,
          );
        }
      }
    }
  }
  if (building != null) return building;

  for (final layer in style.layers.reversed) {
    if (!layer.isVisibleAt(styleZoom)) continue;
    final source = tile.layers[layer.sourceLayer];
    if (source == null) continue;
    final extent = source.extent.toDouble();
    final px = x * extent, py = y * extent;
    final filter = layer.filter;
    final tileZoom = styleZoom.toDouble();
    switch (layer) {
      case FillStyle():
        for (final feature in source.features.reversed) {
          if (feature.type != GeometryType.polygon) continue;
          if (filter != null && !filter.matches(feature, zoom: tileZoom)) {
            continue;
          }
          if (!_drawn(layer, feature, zoom)) continue;
          for (final polygon in classifyRings(feature.decodeGeometry())) {
            if (_inPolygon(polygon, px, py)) {
              return FoundFeature(layer, feature);
            }
          }
        }
      case LineStyle():
        for (final feature in source.features.reversed) {
          final closed = feature.type == GeometryType.polygon;
          if (!closed && feature.type != GeometryType.lineString) continue;
          if (filter != null && !filter.matches(feature, zoom: tileZoom)) {
            continue;
          }
          if (!_drawn(layer, feature, zoom)) continue;
          final width = _lineWidth(layer, feature, zoom);
          final within = (math.max(width, 1) / 2 * pixel + reach) * extent;
          final offset = layer.offset.valueFor(feature, zoom) * pixel * extent;
          for (final path in feature.decodeGeometry()) {
            if (path.length < 4) continue;
            final drawn = _drawnPath(path, offset, closed);
            if (_distanceSquared(drawn, px, py, closed) <= within * within) {
              return FoundFeature(layer, feature);
            }
          }
        }
      case CircleStyle():
        for (final feature in source.features.reversed) {
          if (filter != null && !filter.matches(feature, zoom: tileZoom)) {
            continue;
          }
          final radius = _circleRadius(layer, feature, zoom);
          if (radius <= 0) continue;
          final within = (radius * pixel + reach) * extent;
          for (final path in feature.decodeGeometry()) {
            for (var i = 0; i + 1 < path.length; i += 2) {
              final dx = path[i] - px, dy = path[i + 1] - py;
              if (dx * dx + dy * dy <= within * within) {
                return FoundFeature(layer, feature);
              }
            }
          }
        }
      case ExtrusionStyle() || SymbolStyle():
        break;
    }
  }
  return null;
}

/// Finds the feature of [tile] that the symbol layer [layer] shows a label
/// for at ([x], [y]), given as fractions of the tile, with the text [text]
/// (empty for an icon alone): the feature whose label goes there, or else
/// the first line or area with that text.
///
/// [zoom] is the style zoom of the tile, for filters and texts that read
/// it.
MvtFeature? findLabelFeature(
  MvtTile tile,
  SymbolStyle layer, {
  required String text,
  required double x,
  required double y,
  double zoom = 0,
}) {
  final source = tile.layers[layer.sourceLayer];
  if (source == null) return null;
  final px = x * source.extent, py = y * source.extent;
  // Whether the label of [feature], a line or an area, is anchored there.
  bool anchored(MvtFeature feature) {
    if (layer.placement == SymbolPlacement.point) {
      if (feature.type != GeometryType.polygon) return false;
      final rings = feature.decodeGeometry();
      final middle = rings.isEmpty ? null : ringCentroid(rings.first);
      return middle != null &&
          (middle.$1 - px).abs() <= 1 &&
          (middle.$2 - py).abs() <= 1;
    }
    return feature.type == GeometryType.lineString &&
        feature.decodeGeometry().any(
          (path) =>
              path.length >= 4 && _distanceSquared(path, px, py, false) <= 1,
        );
  }

  MvtFeature? byText;
  for (final feature in source.features) {
    if (layer.filter?.matches(feature, zoom: zoom) == false) continue;
    final itsText = labelTextOf(layer, feature, zoom: zoom) ?? '';
    if (itsText != text) continue;
    if (feature.type != GeometryType.point) {
      if (anchored(feature)) return feature;
      if (text.isNotEmpty) byText ??= feature;
      continue;
    }
    for (final path in feature.decodeGeometry()) {
      for (var i = 0; i + 1 < path.length; i += 2) {
        if ((path[i] - px).abs() <= 1 && (path[i + 1] - py).abs() <= 1) {
          return feature;
        }
      }
    }
  }
  return byText;
}

/// Whether the segments from ([ax], [ay]) to ([bx], [by]) and from ([cx],
/// [cy]) to ([dx], [dy]) cross or touch.
bool _crosses(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double dx,
  double dy,
) {
  double side(
    double px,
    double py,
    double qx,
    double qy,
    double rx,
    double ry,
  ) => (qx - px) * (ry - py) - (qy - py) * (rx - px);
  final d1 = side(cx, cy, dx, dy, ax, ay), d2 = side(cx, cy, dx, dy, bx, by);
  final d3 = side(ax, ay, bx, by, cx, cy), d4 = side(ax, ay, bx, by, dx, dy);
  return ((d1 > 0) != (d2 > 0) || d1 == 0 || d2 == 0) &&
      ((d3 > 0) != (d4 > 0) || d3 == 0 || d4 == 0) &&
      !(d1 == 0 &&
          d2 == 0 &&
          d3 == 0 &&
          d4 == 0 &&
          (math.max(ax, bx) < math.min(cx, dx) ||
              math.max(cx, dx) < math.min(ax, bx) ||
              math.max(ay, by) < math.min(cy, dy) ||
              math.max(cy, dy) < math.min(ay, by)));
}

/// Whether the path [path] (pairs of coordinates; with [closed] also the
/// piece back to its start) has a point in [area] or crosses its edge.
bool _pathMeetsArea(List<num> path, List<double> area, bool closed) {
  final points = path.length ~/ 2;
  for (var i = 0; i < points; i++) {
    if (pointInPolygon(
      area,
      path[i * 2].toDouble(),
      path[i * 2 + 1].toDouble(),
    )) {
      return true;
    }
  }
  final edges = area.length ~/ 2;
  final segments = closed ? points : points - 1;
  for (var i = 0; i < segments; i++) {
    final j = (i + 1) % points;
    final ax = path[i * 2].toDouble(), ay = path[i * 2 + 1].toDouble();
    final bx = path[j * 2].toDouble(), by = path[j * 2 + 1].toDouble();
    for (var k = 0; k < edges; k++) {
      final l = (k + 1) % edges;
      if (_crosses(
        ax,
        ay,
        bx,
        by,
        area[k * 2],
        area[k * 2 + 1],
        area[l * 2],
        area[l * 2 + 1],
      )) {
        return true;
      }
    }
  }
  return false;
}

/// Whether the polygon [rings] (outline and holes) and [area] overlap.
bool _polygonMeetsArea(List<Int32List> rings, List<double> area) {
  // The area inside the polygon: its corners are, and not in a hole.
  for (var i = 0; i + 1 < area.length; i += 2) {
    if (_inPolygon(rings, area[i], area[i + 1])) return true;
  }
  // The outline in the area, or crossing it.
  return rings.isNotEmpty && _pathMeetsArea(rings.first, area, true);
}

/// Finds everything that [style] draws of [tile] on the ground within
/// [area]: a polygon given as pairs of coordinates, as fractions of the
/// tile (0 to 1 from its west and north edges). [zoom] is the camera's, and
/// [pixel] the size of a logical pixel at the middle of the map as a
/// fraction of the tile, for lines with an offset: without it they are
/// looked for at their geometry.
///
/// A feature is found when any part of it lies in the area: an area that
/// overlaps it, a line that has a point in it or crosses its edge, a point
/// in it. Each style layer that draws a feature finds it once. Buildings
/// are found by their footprint; labels are not looked at (they are found
/// on the screen).
List<FoundFeature> findFeaturesIn(
  MvtTile tile,
  MapStyle style, {
  required List<double> area,
  required double zoom,
  double pixel = 0,
}) {
  final styleZoom = zoom.floor();
  final found = <FoundFeature>[];
  final tileZoom = styleZoom.toDouble();
  for (final layer in style.layers) {
    if (!layer.isVisibleAt(styleZoom) || layer is SymbolStyle) continue;
    final source = tile.layers[layer.sourceLayer];
    if (source == null) continue;
    final extent = source.extent.toDouble();
    final scaled = [for (final v in area) v * extent];
    final filter = layer.filter;
    for (final feature in source.features) {
      if (filter != null && !filter.matches(feature, zoom: tileZoom)) {
        continue;
      }
      if (!_drawn(layer, feature, zoom)) continue;
      final meets = switch (layer) {
        FillStyle() || ExtrusionStyle() =>
          feature.type == GeometryType.polygon &&
              classifyRings(
                feature.decodeGeometry(),
              ).any((polygon) => _polygonMeetsArea(polygon, scaled)),
        LineStyle() =>
          (feature.type == GeometryType.lineString ||
                  feature.type == GeometryType.polygon) &&
              feature.decodeGeometry().any(
                (path) => _pathMeetsArea(
                  _drawnPath(
                    path,
                    layer.offset.valueFor(feature, zoom) * pixel * extent,
                    feature.type == GeometryType.polygon,
                  ),
                  scaled,
                  feature.type == GeometryType.polygon,
                ),
              ),
        CircleStyle() => feature.decodeGeometry().any((path) {
          for (var i = 0; i + 1 < path.length; i += 2) {
            if (pointInPolygon(
              scaled,
              path[i].toDouble(),
              path[i + 1].toDouble(),
            )) {
              return true;
            }
          }
          return false;
        }),
        SymbolStyle() => false,
      };
      if (meets) found.add(FoundFeature(layer, feature));
    }
  }
  return found;
}

/// A place of [feature] within [area] (both as fractions of the tile, see
/// [findFeaturesIn]): its first corner or point that lies in the area, or
/// else the middle of the area.
({double x, double y}) placeIn(
  MvtFeature feature,
  List<double> area,
  int extent,
) {
  final scaled = [for (final v in area) v * extent];
  for (final path in feature.decodeGeometry()) {
    for (var i = 0; i + 1 < path.length; i += 2) {
      final x = path[i].toDouble(), y = path[i + 1].toDouble();
      if (pointInPolygon(scaled, x, y)) return (x: x / extent, y: y / extent);
    }
  }
  var sx = 0.0, sy = 0.0;
  final n = area.length ~/ 2;
  for (var i = 0; i < n; i++) {
    sx += area[i * 2];
    sy += area[i * 2 + 1];
  }
  return (x: sx / n, y: sy / n);
}
