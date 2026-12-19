import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../data/map_data.dart';
import '../data/map_feature.dart';
import '../geo/lat_lng.dart';
import '../style/filter.dart';
import '../style/map_style.dart';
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

  List<Object?> get _look => [
    color,
    width,
    borderColor,
    borderWidth,
    dash == null ? null : Object.hashAll(dash!),
    cap,
    join,
  ];

  @override
  bool operator ==(Object other) =>
      other is MapPolyline &&
      listEquals(other._look, _look) &&
      listEquals(other.dash, dash) &&
      listEquals(other.points, points);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(_look),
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
  (MapData, MapStyle) of(
    List<T> shapes,
    (MapData, List<StyleLayer>, SpriteSheet?) Function() build, {
    Object? look,
  }) {
    for (var i = _known.length - 1; i >= 0; i--) {
      final (list, itsLook, data, style) = _known[i];
      if (itsLook == look &&
          (identical(list, shapes) || listEquals(list, shapes))) {
        return (data, style);
      }
    }
    final (data, styles, images) = build();
    final style = _styleFor(data, styles, null, images);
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
    if (listEquals(looks[i], look)) return i;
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

  (MapData, MapStyle) get _built => _shapes.of(polylines, () {
    final looks = <List<Object?>>[];
    final first = <MapPolyline>[];
    final features = <MapFeature>[];
    for (var i = 0; i < polylines.length; i++) {
      final line = polylines[i];
      final look = _lookOf(looks, [...line._look, line.dash]);
      if (look == first.length) first.add(line);
      features.add(
        MapFeature.line(line.points, properties: {_look: look}, id: i),
      );
    }
    return (
      MapData(features),
      [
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
          ),
      ],
      null,
    );
  });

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
