import 'dart:ui' show Color;
import 'equality.dart';

import 'package:flutter/foundation.dart';

import 'expression.dart';
import 'filter.dart';
import 'zoom_value.dart';

/// How the ends of a line are drawn.
enum LineCap {
  /// The line stops exactly at its end point.
  butt,

  /// The line ends in a half circle centered on its end point.
  round,

  /// The line extends half its width past its end point.
  square,
}

/// How the corners of a line are drawn.
enum LineJoin {
  /// Corners are extended to a sharp point (beveled when very acute).
  miter,

  /// Corners are cut off flat.
  bevel,

  /// Corners are rounded.
  round,
}

/// Where a label sits relative to its feature.
enum SymbolPlacement {
  /// The label is centered on a point and stays upright on screen.
  point,

  /// The label follows a line, lying flat on the map (street names).
  line,
}

/// The point of an icon that sits on the place it marks.
enum SymbolAnchor {
  /// The middle of the icon: a dot, a badge.
  center,

  /// The middle of its lower edge: a pin, a flag.
  bottom,
}

/// What an icon follows, as MapLibre's `icon-rotation-alignment` and
/// `icon-pitch-alignment` say: the map or the screen.
enum SymbolAlignment {
  /// The map: the icon turns with the map ([SymbolStyle.iconRotate] is
  /// then measured from north), or lies on the ground.
  map,

  /// The screen: the icon keeps its turn on the screen, or stands upright
  /// facing it.
  viewport,

  /// For [SymbolStyle.iconRotationAlignment] [viewport]; for
  /// [SymbolStyle.iconPitchAlignment] the same as the rotation alignment.
  auto,
}

/// One drawing instruction of a [MapStyle]: which features of which source
/// layer to draw, and how. Layers draw in list order, later ones on top.
@immutable
sealed class StyleLayer {
  const StyleLayer({
    required this.id,
    this.sourceLayer = '',
    this.filter,
    this.minZoom = 0,
    this.maxZoom = 24,
  });

  /// A unique name for this layer within its style.
  final String id;

  /// The vector tile layer the features come from. Not needed for layers
  /// over your own data (`DataLayer`), which has no layers.
  final String sourceLayer;

  /// Restricts the layer to matching features. Null draws all of them.
  final Filter? filter;

  /// The layer is hidden below this zoom.
  final double minZoom;

  /// The layer is hidden at and above this zoom.
  final double maxZoom;

  /// Whether the layer draws anything on a tile shown from integer zoom
  /// [zoom] up to the next.
  bool isVisibleAt(int zoom) => minZoom < zoom + 1 && maxZoom > zoom;

  /// Everything the layer is made of: two layers of the same kind with
  /// equal values are equal.
  List<Object?> get _values => [id, sourceLayer, filter, minZoom, maxZoom];

  /// Whether the layer looks at the feature state of features, in its
  /// filter or in an expression of its values: tiles of a layer that does
  /// are built again when a state changes.
  bool get readsState => _values.any(
    (value) => switch (value) {
      final Filter filter => filter.readsState,
      final ZoomDouble number => number.expression?.readsState ?? false,
      final ZoomColor color => color.expression?.readsState ?? false,
      final Expression expression => expression.readsState,
      _ => false,
    },
  );

  @override
  bool operator ==(Object other) =>
      other is StyleLayer &&
      other.runtimeType == runtimeType &&
      deepEquals(other._values, _values);

  @override
  int get hashCode => Object.hash(runtimeType, id, sourceLayer);
}

/// Fills polygons with a flat color.
class FillStyle extends StyleLayer {
  /// Creates a polygon fill layer.
  const FillStyle({
    required super.id,
    super.sourceLayer,
    super.filter,
    super.minZoom,
    super.maxZoom,
    this.color = const ZoomColor(Color(0xFF000000)),
    this.opacity = const ZoomDouble(1),
    this.pattern,
  });

  /// The fill color. Not used when [pattern] is set.
  final ZoomColor color;

  /// The fill opacity, 0 to 1, multiplied with the color's own alpha.
  final ZoomDouble opacity;

  /// The name of an image in the style's sprite sheet to tile the polygons
  /// with (a forest or wetland texture) instead of filling them with
  /// [color]. Nothing is drawn while the image is missing.
  final String? pattern;

  @override
  List<Object?> get _values => [...super._values, color, opacity, pattern];
}

/// Strokes lines (and polygon outlines) with a width in logical pixels.
class LineStyle extends StyleLayer {
  /// Creates a line layer.
  const LineStyle({
    required super.id,
    super.sourceLayer,
    super.filter,
    super.minZoom,
    super.maxZoom,
    required this.color,
    this.width = const ZoomDouble(1),
    this.opacity = const ZoomDouble(1),
    this.gapWidth,
    this.cap = LineCap.butt,
    this.join = LineJoin.miter,
    this.dash,
    this.offset = const ZoomDouble(0),
    this.pattern,
    this.gradient,
    this.pointColors = false,
    this.trim,
  });

  /// The stroke color.
  final ZoomColor color;

  /// The stroke width in logical pixels.
  final ZoomDouble width;

  /// The stroke opacity, 0 to 1.
  final ZoomDouble opacity;

  /// Turns the line into a casing: two strokes of [width] drawn on either
  /// side of a gap this many logical pixels wide. Drawn as one stroke of
  /// `gapWidth + 2 * width` meant to sit under the line that fills the gap.
  final ZoomDouble? gapWidth;

  /// How line ends are drawn.
  final LineCap cap;

  /// How corners are drawn.
  final LineJoin join;

  /// Dash pattern as `[dash, gap]` lengths in multiples of the line width.
  /// Null draws a solid line.
  final List<double>? dash;

  /// Draws the line beside its geometry: this many logical pixels to the
  /// right of the way it runs, or to the left for a negative value. A lane
  /// beside the middle of a road, two routes on one street side by side.
  /// The corners are those of the line moved aside; on a turn sharper than
  /// about 140 degrees the moved line takes a short cut. Offsets of up to
  /// 127 pixels are drawn; a line moved further than the buffer of its
  /// tiles reaches (16 pixels for data of your own) is cut at tile edges.
  final ZoomDouble offset;

  /// The name of an image in the style's sprite sheet to draw the line with
  /// instead of [color]: a railway's sleepers, arrows along a one-way
  /// route. The image is as high as the line is wide, its top on the left
  /// of the line, and repeats along it at its own proportions. [dash] is
  /// left out. Nothing is drawn while the image is missing.
  final String? pattern;

  /// Colors along the line instead of [color]: `(progress, color)` pairs
  /// in ascending order, where progress is how far along the line, from 0
  /// at its start to 1 at its end, measured on the ground. Between two
  /// pairs the colors mix as MapLibre's `line-gradient` mixes them.
  ///
  /// Only lines whose whole length is known have a progress: lines of data
  /// of your own (`MapData`, `DataLayer`, `PolylineLayer`), as MapLibre
  /// allows `line-gradient` only on GeoJSON sources with `lineMetrics`.
  /// Lines of a tile server are cut at the edges of their tiles; they are
  /// drawn in [color]. Not used with a [pattern].
  final List<(double, Color)>? gradient;

  /// Draws a line of your own data in the colors given for its points
  /// (`MapFeature.line`'s `pointColors`): the speed or the height along a
  /// recorded track. The colors mix from one point to the next. Lines
  /// without colors of their points are drawn with [gradient] or [color].
  final bool pointColors;

  /// The part of the line that is not drawn, as a range of progress from
  /// `(start, end)`, both from 0 at the start of the line to 1 at its end:
  /// `(0, 0.4)` hides the first 40 % of a route, the part already
  /// travelled. Mapbox calls it `line-trim-offset`.
  ///
  /// A trim changes without the tiles being built again: a navigation app
  /// can move it every frame. Like [gradient] it needs lines whose whole
  /// length is known (data of your own); lines of a tile server are drawn
  /// whole. Up to eight trimmed line styles per map layer; further ones
  /// are drawn whole.
  final (double, double)? trim;

  /// Everything but the trim: two line styles with equal values here
  /// trim the same lines.
  List<Object?> get _lineValues => [
    ...super._values,
    color,
    width,
    opacity,
    gapWidth,
    cap,
    join,
    dash,
    offset,
    pattern,
    gradient,
    pointColors,
    trim != null,
  ];

  @override
  List<Object?> get _values => [..._lineValues, trim];
}

/// Draws a circle on every point (and on every corner of a line or a
/// polygon), with a radius in logical pixels. The circles lie on the
/// ground.
class CircleStyle extends StyleLayer {
  /// Creates a circle layer.
  const CircleStyle({
    required super.id,
    super.sourceLayer,
    super.filter,
    super.minZoom,
    super.maxZoom,
    this.radius = const ZoomDouble(5),
    this.color = const ZoomColor(Color(0xFF000000)),
    this.opacity = const ZoomDouble(1),
    this.strokeWidth = const ZoomDouble(0),
    this.strokeColor = const ZoomColor(Color(0xFF000000)),
    this.strokeOpacity = const ZoomDouble(1),
  });

  /// The radius in logical pixels, without the stroke.
  final ZoomDouble radius;

  /// The fill color.
  final ZoomColor color;

  /// The opacity of the fill, 0 to 1.
  final ZoomDouble opacity;

  /// The width of the outline around the circle in logical pixels. 0 draws
  /// none.
  final ZoomDouble strokeWidth;

  /// The color of the outline.
  final ZoomColor strokeColor;

  /// The opacity of the outline, 0 to 1.
  final ZoomDouble strokeOpacity;

  @override
  List<Object?> get _values => [
    ...super._values,
    radius,
    color,
    opacity,
    strokeWidth,
    strokeColor,
    strokeOpacity,
  ];
}

/// Extrudes polygons into 3D blocks, for buildings.
class ExtrusionStyle extends StyleLayer {
  /// Creates an extrusion layer.
  const ExtrusionStyle({
    required super.id,
    super.sourceLayer,
    super.filter,
    super.minZoom,
    super.maxZoom,
    required this.color,
    this.opacity = const ZoomDouble(1),
    this.heightProperty,
    this.baseProperty,
    this.defaultHeight = 8,
    this.colorProperty,
    this.height,
    this.base,
  });

  /// The block color.
  final ZoomColor color;

  /// Whether the blocks are drawn: 0 hides them, and any other value draws
  /// them solid. Blocks hide each other and what is behind them by depth,
  /// so they cannot be translucent.
  final ZoomDouble opacity;

  /// The feature property holding the height of the top in meters.
  final String? heightProperty;

  /// The feature property holding the height of the underside in meters
  /// (for building parts that start above the ground).
  final String? baseProperty;

  /// The height in meters used when a feature has no [heightProperty].
  final double defaultHeight;

  /// A feature property holding a CSS color (`#rrggbb` or a basic color name)
  /// that overrides [color] when present.
  final String? colorProperty;

  /// The height of the top in meters, worked out for each feature
  /// (`ZoomDouble.expression`): used instead of [heightProperty] and
  /// [defaultHeight] when set.
  ///
  /// ```dart
  /// height: ZoomDouble.expression(Expression.get('levels') * 3, fallback: 8)
  /// ```
  final ZoomDouble? height;

  /// The height of the underside in meters, worked out for each feature:
  /// used instead of [baseProperty] when set.
  final ZoomDouble? base;

  @override
  List<Object?> get _values => [
    ...super._values,
    color,
    opacity,
    heightProperty,
    baseProperty,
    defaultHeight,
    colorProperty,
    height,
    base,
  ];
}

/// Draws text labels for points or along lines.
class SymbolStyle extends StyleLayer {
  /// Creates a label layer.
  const SymbolStyle({
    required super.id,
    super.sourceLayer,
    super.filter,
    super.minZoom,
    super.maxZoom,
    this.textProperties = const [],
    this.text,
    this.placement = SymbolPlacement.point,
    this.size = const ZoomDouble(14),
    this.color = const ZoomColor(Color(0xFF333333)),
    this.haloColor = const ZoomColor(Color(0xFFFFFFFF)),
    this.haloWidth = const ZoomDouble(1.5),
    this.fontWeight = 400,
    this.italic = false,
    this.fontFamily,
    this.fontFamilyFallback,
    this.uppercase = false,
    this.letterSpacing = 0,
    this.maxWidthEms = 9,
    this.sortProperty,
    this.sortKey,
    this.sortDescending = false,
    this.padding = 3,
    this.dot = false,
    this.iconImage,
    this.icon,
    this.iconSize = const ZoomDouble(1),
    this.iconRotate = const ZoomDouble(0),
    this.iconOpacity = const ZoomDouble(1),
    this.iconRotationAlignment = SymbolAlignment.auto,
    this.iconPitchAlignment = SymbolAlignment.auto,
    this.iconTextFit = false,
    this.textOverIcon = false,
    this.upright = false,
    this.iconAnchor = SymbolAnchor.center,
    this.allowOverlap = false,
    this.ignorePlacement = false,
  });

  /// The feature properties to read the label text from; the first one a
  /// feature has is used. Typically `['name:en', 'name']`. May be empty for
  /// a layer that only draws icons, or that has a [text].
  final List<String> textProperties;

  /// The label text worked out for each feature, used instead of
  /// [textProperties] when set: a name and a number, a height with its
  /// unit. A feature whose text is empty or null gets no text.
  ///
  /// ```dart
  /// text: Expression.concat([
  ///   Expression.get('name'), ' (', Expression.get('ref'), ')',
  /// ])
  /// ```
  final Expression? text;

  /// The name of an image in the style's sprite sheet to draw with the
  /// label: a point of interest icon, a road shield, a one-way arrow.
  /// `{property}` in the name is replaced by the feature's value, as in
  /// `'{class}_11'`. Features whose image is missing get no icon.
  final String? iconImage;

  /// The name of the image worked out for each feature, used instead of
  /// [iconImage] when set:
  /// `Expression.match(Expression.get('class'), [('rail', 'railway')], 'bus')`.
  /// A feature whose name is null or empty gets no icon.
  final Expression? icon;

  /// How much larger than its natural size the icon is drawn.
  final ZoomDouble iconSize;

  /// How far the icon is turned clockwise, in degrees: on the screen, or
  /// from north on the map when [iconRotationAlignment] is
  /// [SymbolAlignment.map] (a marker that points the way a vehicle drives).
  /// A pin turns about its tip ([iconAnchor]). The text is not turned.
  final ZoomDouble iconRotate;

  /// The opacity of the icon, 0 to 1. The text keeps its own.
  final ZoomDouble iconOpacity;

  /// Whether icons on points turn with the map ([SymbolAlignment.map]:
  /// [iconRotate] is measured from north, and the icon keeps its direction
  /// on the map as the map turns) or keep their turn on the screen
  /// ([SymbolAlignment.viewport], and [SymbolAlignment.auto]). MapLibre's
  /// `icon-rotation-alignment`. Icons along lines follow their line.
  final SymbolAlignment iconRotationAlignment;

  /// Whether icons on points lie on the ground ([SymbolAlignment.map]),
  /// sized like the map at the middle of the view and seen in perspective
  /// as the map tilts, or stand upright facing the screen
  /// ([SymbolAlignment.viewport]). [SymbolAlignment.auto] follows
  /// [iconRotationAlignment]. MapLibre's `icon-pitch-alignment`. The text
  /// always faces the screen.
  final SymbolAlignment iconPitchAlignment;

  /// Stretches the icon behind the text instead of putting it above: a
  /// road shield around its number.
  final bool iconTextFit;

  /// Draws the text on the middle of the icon instead of under it, at the
  /// icon's own size: a shield image made for its number.
  final bool textOverIcon;

  /// With [SymbolPlacement.line]: places the labels along the line but lets
  /// them face the screen instead of following the line, like road shields.
  final bool upright;

  /// Which point of the icon sits on the place: its middle, or the middle
  /// of its lower edge for a pin.
  final SymbolAnchor iconAnchor;

  /// Shows every label of the layer, also where labels cover each other:
  /// for markers, which must not go missing. Labels of the layer that look
  /// the same are drawn from one picture, so there can be thousands.
  ///
  /// Such labels still keep the labels placed after them away (those of
  /// the layers under them, and the less important ones of their own
  /// layer), unless [ignorePlacement] is set.
  final bool allowOverlap;

  /// Leaves the room the labels of this layer take to the labels placed
  /// after them: those of the map layers under this one, and the less
  /// important ones of the same layer, which may then cover them.
  ///
  /// The map places the labels of all its layers together, from the top
  /// layer down, so an upper layer's labels and markers keep those of the
  /// layers under them away. Set this on the upper layer's style layers to
  /// let the names under them show anyway. Labels with it still give way to
  /// the labels placed before them, unless [allowOverlap] is set too.
  final bool ignorePlacement;

  /// Whether labels sit on points or follow lines.
  final SymbolPlacement placement;

  /// The font size in logical pixels.
  final ZoomDouble size;

  /// The text color.
  final ZoomColor color;

  /// The color of the outline that keeps text legible over the map.
  final ZoomColor haloColor;

  /// The outline width in logical pixels. 0 draws no outline.
  final ZoomDouble haloWidth;

  /// The font weight, 100 to 900.
  final int fontWeight;

  /// Whether the text is italic.
  final bool italic;

  /// The font family of this layer's text, as the app declares it in its
  /// `pubspec.yaml` (or a font of the system). Null uses the font of the
  /// style ([MapStyle.fontFamily]), or else that of the platform.
  final String? fontFamily;

  /// The font families tried, in order, for characters that [fontFamily]
  /// does not have. Null uses those of the style.
  final List<String>? fontFamilyFallback;

  /// Whether the text is converted to upper case.
  final bool uppercase;

  /// Extra spacing between letters, in ems.
  final double letterSpacing;

  /// The width in ems at which a point label wraps onto another line.
  final double maxWidthEms;

  /// A numeric feature property that ranks labels within this layer: lower
  /// values are placed first (see [sortDescending]), features without a
  /// value last.
  final String? sortProperty;

  /// The rank of a label within this layer worked out for each feature,
  /// used instead of [sortProperty] when set: lower values are placed
  /// first (see [sortDescending]). MapLibre calls it `symbol-sort-key`.
  final ZoomDouble? sortKey;

  /// Places higher [sortProperty] or [sortKey] values first instead of
  /// lower ones.
  final bool sortDescending;

  /// Extra clearance around the label when testing for collisions, in
  /// logical pixels.
  final double padding;

  /// Draws a small dot at the anchor with the text beside it, for places.
  final bool dot;

  @override
  List<Object?> get _values => [
    ...super._values,
    textProperties,
    text,
    iconImage,
    icon,
    iconSize,
    iconRotate,
    iconOpacity,
    iconRotationAlignment,
    iconPitchAlignment,
    iconTextFit,
    textOverIcon,
    upright,
    iconAnchor,
    allowOverlap,
    ignorePlacement,
    placement,
    size,
    color,
    haloColor,
    haloWidth,
    fontWeight,
    italic,
    fontFamily,
    fontFamilyFallback,
    uppercase,
    letterSpacing,
    maxWidthEms,
    sortProperty,
    sortKey,
    sortDescending,
    padding,
    dot,
  ];
}

/// Whether [a] and [b] are the same layers but for the values of their
/// trims (whether a line style has one is not a value): the tiles built
/// for one serve the other.
bool sameLayersButTrims(List<StyleLayer> a, List<StyleLayer> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i], y = b[i];
    if (x == y) continue;
    if (x is! LineStyle || y is! LineStyle) return false;
    if (!deepEquals(x._lineValues, y._lineValues)) return false;
  }
  return true;
}
