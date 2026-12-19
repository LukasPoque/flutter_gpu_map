import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../data/map_data.dart';
import '../data/map_feature.dart';
import '../geo/lat_lng.dart';
import '../style/filter.dart';
import '../style/map_style.dart';
import '../style/equality.dart';
import '../style/sprite_sheet.dart';
import '../style/style_layer.dart';
import '../style/zoom_value.dart';
import 'map_hit.dart';
import 'vector_tile_layer.dart';

/// The styles made for [MapData]s, so that a layer built again with equal
/// values keeps its style (styles are compared by identity).
final _stylesOf = Expando<List<MapStyle>>('styles');

MapStyle _styleFor(
  MapData data,
  List<StyleLayer> styles,
  String? sprite, [
  SpriteSheet? images,
]) {
  final known = _stylesOf[data] ??= [];
  for (final style in known) {
    if (style.sprite == sprite &&
        identical(style.images, images) &&
        listEquals(style.layers, styles)) {
      return style;
    }
  }
  final style = MapStyle(
    name: 'data',
    source: data.source,
    // Not a map of its own: nothing behind it.
    background: const Color(0x00000000),
    layers: List.unmodifiable(styles),
    sprite: sprite,
    images: images,
  );
  known.add(style);
  if (known.length > 4) known.removeAt(0);
  return style;
}

/// Draws data of your own, a [MapData], with the style layers of a vector
/// map: [FillStyle], [LineStyle], [CircleStyle], [SymbolStyle] and
/// [ExtrusionStyle]. Put it after the map it belongs on.
///
/// ```dart
/// DataLayer(
///   data: MapData.geoJson(text),
///   styles: const [
///     FillStyle(id: 'areas', color: ZoomColor(Color(0x552E7D32))),
///     LineStyle(id: 'lines', color: ZoomColor(Color(0xFF2E7D32)), width: ZoomDouble(3)),
///     CircleStyle(id: 'points', filter: Filter.geometry(GeometryType.point)),
///     SymbolStyle(id: 'names', textProperties: ['name']),
///   ],
/// )
/// ```
///
/// The style layers need no `sourceLayer`. Their filters see the
/// properties of the features. Fills draw polygons, lines draw lines and
/// the outlines of polygons, circles and symbols draw points (and the
/// corners of the rest: give them a filter by geometry where the data is
/// mixed).
///
/// For a few lines or areas, each in its own color, [PolylineLayer] and
/// [PolygonLayer] are shorter.
class DataLayer extends VectorTileLayer {
  /// Creates a layer that draws [data] with [styles], in their order.
  const DataLayer({
    required this.data,
    required this.styles,
    this.sprite,
    this.images,
    super.showLabels,
    super.maxCachedTiles,
    super.onTap,
    super.onHover,
    super.cursor,
    super.floors,
  });

  /// What to draw.
  final MapData data;

  /// How to draw it: the style layers, bottom first.
  final List<StyleLayer> styles;

  /// The address of a sprite sheet (without file extension) with the icons
  /// and patterns that [styles] name; see [MapStyle.sprite].
  final String? sprite;

  /// The icons and patterns that [styles] name, as a sheet made in the app
  /// (`SpriteSheet.fromImages`, `SpriteSheet.paint`); comes before [sprite].
  /// Keep the sheet: another one draws the layer again.
  final SpriteSheet? images;

  @override
  MapData get mapData => data;

  @override
  MapStyle get effectiveStyle => _styleFor(data, styles, sprite, images);
}

/// A line of a [PolylineLayer].
@immutable
class MapPolyline {
  /// Creates a line through [points], [width] logical pixels wide.
  const MapPolyline({
    required this.points,
    this.color = const Color(0xFF1E88E5),
    this.width = 4,
    this.borderColor = const Color(0xFFFFFFFF),
    this.borderWidth = 0,
    this.dash,
    this.cap = LineCap.round,
    this.join = LineJoin.round,
    this.offset = 0,
    this.gradient,
    this.pointColors,
    this.trim,
    this.geodesic = false,
  });

  /// The corners of the line.
  final List<LatLng> points;

  /// The color of the line; its alpha makes the line translucent.
  final Color color;

  /// The width of the line in logical pixels.
  final double width;

  /// The color of the border on both sides of the line.
  final Color borderColor;

  /// The width of that border in logical pixels; 0 for none.
  final double borderWidth;

  /// A dash pattern as `[dash, gap]` in multiples of the width; null for a
  /// solid line.
  final List<double>? dash;

  /// How the ends are drawn.
  final LineCap cap;

  /// How the corners are drawn.
  final LineJoin join;

  /// Draws the line this many logical pixels to the right of its points
  /// (to the left when negative), the border with it: two routes along
  /// the same street side by side. See [LineStyle.offset].
  final double offset;

  /// Colors along the line instead of [color], by how far along it they
  /// are: `(progress, color)` pairs from 0 at the first point to 1 at the
  /// last, measured on the ground. See [LineStyle.gradient].
  final List<(double, Color)>? gradient;

  /// A color for every point of the line, instead of [color]: the speed or
  /// the height along a recorded track. The colors mix from one point to
  /// the next. Ignored unless there is one per point.
  final List<Color>? pointColors;

  /// The part of the line that is not drawn, as a range `(start, end)` of
  /// how far along the line, from 0 at the first point to 1 at the last,
  /// measured on the ground: `(0, 0.3)` hides the first 30 %, the part of a
  /// route already travelled. Changing it does not cut the line into tiles
  /// again, so it can move every frame. See [LineStyle.trim].
  final (double, double)? trim;

  /// Whether the line follows the shortest way on the globe from each
  /// point to the next (a great circle), as a flight does, instead of a
  /// straight line on the flat map. It crosses the antimeridian the short
  /// way.
  final bool geodesic;

  List<Object?> get _look => [
    color,
    width,
    borderColor,
    borderWidth,
    dash == null ? null : Object.hashAll(dash!),
    cap,
    join,
    offset,
    gradient,
    pointColors != null,
  ];

  /// Whether [other] makes the same data and style layers, but for the
  /// values of its trim.
  bool _sameData(MapPolyline other) =>
      deepEquals(other._look, _look) &&
      listEquals(other.dash, dash) &&
      (other.trim == null) == (trim == null) &&
      other.geodesic == geodesic &&
      listEquals(other.pointColors, pointColors) &&
      listEquals(other.points, points);

  @override
  bool operator ==(Object other) =>
      other is MapPolyline && _sameData(other) && other.trim == trim;

  @override
  int get hashCode => Object.hash(
    deepHash(_look),
    points.length,
    points.isEmpty ? null : points.first,
    points.isEmpty ? null : points.last,
  );
}

/// An area of a [PolygonLayer].
@immutable
class MapPolygon {
  /// Creates an area inside [points], with [holes] left out.
  const MapPolygon({
    required this.points,
    this.holes = const [],
    this.color = const Color(0x551E88E5),
    this.borderColor = const Color(0xFF1E88E5),
    this.borderWidth = 2,
  });

  /// The corners of the outline; the first one need not be repeated.
  final List<LatLng> points;

  /// The outlines of the holes in the area.
  final List<List<LatLng>> holes;

  /// The color of the area; its alpha makes the area translucent.
  final Color color;

  /// The color of the outline.
  final Color borderColor;

  /// The width of the outline in logical pixels; 0 for none.
  final double borderWidth;

  List<Object?> get _look => [color, borderColor, borderWidth];

  @override
  bool operator ==(Object other) =>
      other is MapPolygon &&
      listEquals(other._look, _look) &&
      listEquals(other.points, points) &&
      other.holes.length == holes.length &&
      [
        for (var i = 0; i < holes.length; i++)
          listEquals(other.holes[i], holes[i]),
      ].every((equal) => equal);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(_look),
    points.length,
    holes.length,
    points.isEmpty ? null : points.first,
  );
}

/// What was made of the shapes of a [PolylineLayer] or [PolygonLayer]:
/// kept for the last few lists, so that a layer built again with equal
/// shapes is not cut into tiles again.
class _Shapes<T> {
  final _known = <(List<T>, Object?, MapData, MapStyle)>[];

  /// What [build] made of [shapes] and of the [look] of the layer as a
  /// whole, or makes now.
  ///
  /// Shapes that [sameData] finds to make the same data as those of an
  /// earlier list (they differ in their trims) keep that data, with the
  /// style layers [restyle] makes for them.
  (MapData, MapStyle) of(
    List<T> shapes,
    (MapData, List<StyleLayer>, SpriteSheet?) Function() build, {
    Object? look,
    bool Function(T a, T b)? sameData,
    (List<StyleLayer>, SpriteSheet?) Function()? restyle,
  }) {
    for (var i = _known.length - 1; i >= 0; i--) {
      final known = _known[i];
      final (list, itsLook, data, style) = known;
      if (itsLook == look &&
          (identical(list, shapes) || listEquals(list, shapes))) {
        // The most recently used last, so that it is the last to go.
        _known
          ..removeAt(i)
          ..add(known);
        return (data, style);
      }
    }
    if (sameData != null && restyle != null) {
      for (var i = _known.length - 1; i >= 0; i--) {
        final (list, itsLook, data, _) = _known[i];
        if (itsLook != look || list.length != shapes.length) continue;
        var same = true;
        for (var k = 0; same && k < list.length; k++) {
          same = identical(list[k], shapes[k]) || sameData(list[k], shapes[k]);
        }
        if (!same) continue;
        // In place of the shapes it was made for: a trim that moves every
        // frame does not push the shapes of other layers out.
        _known.removeAt(i);
        final (styles, images) = restyle();
        return _remember(
          shapes,
          look,
          data,
          _styleFor(data, styles, null, images),
        );
      }
    }
    final (data, styles, images) = build();
    return _remember(shapes, look, data, _styleFor(data, styles, null, images));
  }

  (MapData, MapStyle) _remember(
    List<T> shapes,
    Object? look,
    MapData data,
    MapStyle style,
  ) {
    _known.add((List.unmodifiable(shapes), look, data, style));
    if (_known.length > 6) _known.removeAt(0);
    return (data, style);
  }
}

/// The property of a shape's feature that names its look.
const _look = 'look';

/// The number of the look of a shape among [looks], added when new.
int _lookOf(List<List<Object?>> looks, List<Object?> look) {
  for (var i = 0; i < looks.length; i++) {
    if (deepEquals(looks[i], look)) return i;
  }
  looks.add(look);
  return looks.length - 1;
}

/// Draws lines of your own on the map, each with its own color and width:
/// a route, a track, a border.
///
/// ```dart
/// PolylineLayer(
///   polylines: [
///     MapPolyline(points: route, color: Colors.blue, width: 5, borderWidth: 1.5),
///   ],
/// )
/// ```
///
/// The lines keep their width in pixels at every zoom, lie on the terrain
/// and bend with the globe. For many lines styled by their properties use
/// a [DataLayer].
class PolylineLayer extends VectorTileLayer {
  /// Creates a layer of [polylines], drawn in their order.
  const PolylineLayer({
    required this.polylines,
    super.maxCachedTiles,
    super.onTap,
    super.onHover,
    super.cursor,
  });

  /// The lines.
  final List<MapPolyline> polylines;

  static final _shapes = _Shapes<MapPolyline>();

  /// The look of every line and the first line of each look. Lines of one
  /// look share their style layers; a trimmed line has a look of its own,
  /// for a trim of its own.
  static (List<int>, List<MapPolyline>) _looksOf(List<MapPolyline> lines) {
    final looks = <List<Object?>>[];
    final first = <MapPolyline>[];
    final of = <int>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final look = _lookOf(looks, [
        ...line._look,
        line.dash,
        if (line.trim != null) i,
      ]);
      if (look == first.length) first.add(line);
      of.add(look);
    }
    return (of, first);
  }

  /// The style layers of the looks whose first lines are [first].
  static List<StyleLayer> _stylesOf(List<MapPolyline> first) => [
    // The borders under every line, so that lines that meet join up.
    for (var i = 0; i < first.length; i++)
      if (first[i].borderWidth > 0)
        LineStyle(
          id: 'border-$i',
          filter: Filter.eq(_look, i),
          color: ZoomColor(first[i].borderColor),
          width: ZoomDouble(first[i].width + 2 * first[i].borderWidth),
          cap: first[i].cap,
          join: first[i].join,
          offset: ZoomDouble(first[i].offset),
          trim: first[i].trim,
        ),
    for (var i = 0; i < first.length; i++)
      LineStyle(
        id: 'line-$i',
        filter: Filter.eq(_look, i),
        color: ZoomColor(first[i].color),
        width: ZoomDouble(first[i].width),
        cap: first[i].cap,
        join: first[i].join,
        dash: first[i].dash,
        offset: ZoomDouble(first[i].offset),
        gradient: first[i].gradient,
        pointColors: first[i].pointColors != null,
        trim: first[i].trim,
      ),
  ];

  (MapData, MapStyle) get _built => _shapes.of(
    polylines,
    () {
      final (looks, first) = _looksOf(polylines);
      return (
        MapData([
          for (var i = 0; i < polylines.length; i++)
            MapFeature.line(
              polylines[i].points,
              properties: {_look: looks[i]},
              id: i,
              pointColors: polylines[i].pointColors,
              geodesic: polylines[i].geodesic,
            ),
        ]),
        _stylesOf(first),
        null,
      );
    },
    // Lines that differ only in their trims are the same data: a trim that
    // moves every frame changes the style, not the tiles.
    sameData: (a, b) => a._sameData(b),
    restyle: () => (_stylesOf(_looksOf(polylines).$2), null),
  );

  /// The lines as map data: the feature of each has its place in
  /// [polylines] as its id.
  MapData get data => _built.$1;

  @override
  MapData get mapData => data;

  /// The line that [hit] is on, for [onTap].
  MapPolyline? polylineOf(MapFeatureHit hit) => switch (hit.feature?.id) {
    final int i when i >= 0 && i < polylines.length => polylines[i],
    _ => null,
  };

  @override
  MapStyle get effectiveStyle => _built.$2;
}

/// Draws areas of your own on the map, each with its own colors: a zone, a
/// building, a search area.
///
/// ```dart
/// PolygonLayer(
///   polygons: [
///     MapPolygon(points: outline, holes: [courtyard], color: Color(0x5543A047)),
///   ],
/// )
/// ```
///
/// For many areas styled by their properties use a [DataLayer].
class PolygonLayer extends VectorTileLayer {
  /// Creates a layer of [polygons], drawn in their order.
  const PolygonLayer({
    required this.polygons,
    super.maxCachedTiles,
    super.onTap,
    super.onHover,
    super.cursor,
  });

  /// The areas.
  final List<MapPolygon> polygons;

  static final _shapes = _Shapes<MapPolygon>();

  (MapData, MapStyle) get _built => _shapes.of(polygons, () {
    final looks = <List<Object?>>[];
    final first = <MapPolygon>[];
    final features = <MapFeature>[];
    for (var i = 0; i < polygons.length; i++) {
      final polygon = polygons[i];
      final look = _lookOf(looks, polygon._look);
      if (look == first.length) first.add(polygon);
      features.add(
        MapFeature.polygon(
          polygon.points,
          holes: polygon.holes,
          properties: {_look: look},
          id: i,
        ),
      );
    }
    return (
      MapData(features),
      [
        for (var i = 0; i < first.length; i++) ...[
          if (first[i].color.a > 0)
            FillStyle(
              id: 'area-$i',
              filter: Filter.eq(_look, i),
              color: ZoomColor(first[i].color),
            ),
          if (first[i].borderWidth > 0 && first[i].borderColor.a > 0)
            LineStyle(
              id: 'outline-$i',
              filter: Filter.eq(_look, i),
              color: ZoomColor(first[i].borderColor),
              width: ZoomDouble(first[i].borderWidth),
              join: LineJoin.round,
            ),
        ],
      ],
      null,
    );
  });

  /// The areas as map data: the feature of each has its place in
  /// [polygons] as its id.
  MapData get data => _built.$1;

  @override
  MapData get mapData => data;

  /// The area that [hit] is in, for [onTap].
  MapPolygon? polygonOf(MapFeatureHit hit) => switch (hit.feature?.id) {
    final int i when i >= 0 && i < polygons.length => polygons[i],
    _ => null,
  };

  @override
  MapStyle get effectiveStyle => _built.$2;
}
