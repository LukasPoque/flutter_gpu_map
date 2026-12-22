import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal, listEquals, mapEquals;
import 'package:flutter/widgets.dart';

import '../data/clustering.dart';
import '../data/map_data.dart';
import '../data/map_feature.dart';
import '../geo/lat_lng.dart';
import '../render/marker_renderer.dart';
import '../render/vector_tile_renderer.dart';
import '../style/expression.dart';
import '../style/filter.dart';
import '../style/map_style.dart';
import '../style/sprite_sheet.dart';
import '../style/style_layer.dart';
import '../style/zoom_value.dart';
import '../camera/map_controller.dart';
import '../widgets/widget_picture.dart';
import 'map_hit.dart';
import 'map_layer.dart';
import 'shape_memo.dart';
import 'vector_tile_layer.dart';

/// How a marker of a [MarkerLayer] looks.
@immutable
class MarkerIcon {
  /// A pin that stands with its tip on the place, [size] logical pixels
  /// high.
  const MarkerIcon.pin({
    this.color = const ui.Color(0xFFD32F2F),
    this.size = 36,
  }) : image = null,
       borderColor = const ui.Color(0xFFFFFFFF),
       borderWidth = 0,
       anchor = SymbolAnchor.bottom,
       _kind = 0;

  /// A dot on the place, [size] logical pixels across with its border.
  const MarkerIcon.dot({
    this.color = const ui.Color(0xFF1E88E5),
    this.size = 16,
    this.borderColor = const ui.Color(0xFFFFFFFF),
    this.borderWidth = 2.5,
  }) : image = null,
       anchor = SymbolAnchor.center,
       _kind = 1;

  /// A picture of your own, drawn [size] logical pixels wide. [anchor] is
  /// the point of it that sits on the place.
  const MarkerIcon.image(
    ui.Image this.image, {
    required this.size,
    this.anchor = SymbolAnchor.center,
  }) : color = const ui.Color(0x00000000),
       borderColor = const ui.Color(0x00000000),
       borderWidth = 0,
       _kind = 2;

  final int _kind;

  /// The color of a pin or a dot.
  final ui.Color color;

  /// The height of a pin, the diameter of a dot, the width of a picture,
  /// in logical pixels.
  final double size;

  /// The color of the border of a dot.
  final ui.Color borderColor;

  /// The width of the border of a dot.
  final double borderWidth;

  /// The picture of an icon made from one.
  final ui.Image? image;

  /// The point of the icon that sits on the place.
  final SymbolAnchor anchor;

  /// Makes an icon of [widget]: draws it once, off screen, and gives an
  /// icon of that picture ([MarkerIcon.image]) to keep and use in as many
  /// markers as you like. Make it once, not in every build: icons compare
  /// by their picture, and a new picture is a new icon. Call it outside of
  /// a build: after the first frame, or when the data arrives.
  ///
  /// ```dart
  /// final badge = await MarkerIcon.fromWidget(
  ///   Material(
  ///     // The text style of the app's theme: see below.
  ///     type: MaterialType.transparency,
  ///     child: DecoratedBox(
  ///       decoration: BoxDecoration(
  ///         color: Colors.teal,
  ///         borderRadius: BorderRadius.circular(12),
  ///       ),
  ///       child: const Padding(
  ///         padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
  ///         child: Text('12 seats'),
  ///       ),
  ///     ),
  ///   ),
  ///   context: context,
  /// );
  /// ```
  ///
  /// The widget gets the theme, the text direction, the media query, the
  /// localizations and the asset bundle of [context]. It is [size] large
  /// (logical pixels), or as large as it makes itself, within [maxSize].
  /// The picture has [pixelRatio] pixels per logical pixel, by default
  /// those of the screen of [context], so that it is as sharp as the rest
  /// of the map. [anchor] is the point of it that sits on the place.
  ///
  /// The widget is drawn in a tree of its own, outside the app's
  /// `Material`: under a `MaterialApp` a `Text` there has Flutter's
  /// fallback style (large, red, with a yellow double underline), and
  /// Material widgets miss their `Material`. Put such a widget in
  /// `Material(type: MaterialType.transparency)`, which gives it the text
  /// style of the theme, or give its text a style of its own. Widgets that
  /// find their parts by a `GlobalKey` (Material's `Ink`, in chips and list
  /// tiles) or need an `Overlay` (`Tooltip`) cannot be drawn: they throw.
  ///
  /// Images in the widget (`Image.asset`, `Image.network`), and
  /// localizations that load asynchronously, are waited for, frame after
  /// frame, for at most [imageTimeout]; the icon then shows what has
  /// arrived. To be sure, load images first with `precacheImage`. Fonts are
  /// not waited for: a font the app loads at run time (with a `FontLoader`,
  /// or a package that downloads fonts) must be loaded before. Animations
  /// show their first frame.
  ///
  /// Throws an [ArgumentError] for a [size] or [pixelRatio] that is not
  /// positive, a [StateError] when [context] is not mounted, its
  /// localizations did not load within [imageTimeout], or the widget takes
  /// no room, and a [FlutterError] when the widget fails to build, lay out
  /// or paint. Call [dispose] when no layer shows the icon any more.
  static Future<MarkerIcon> fromWidget(
    Widget widget, {
    required BuildContext context,
    Size? size,
    double? pixelRatio,
    SymbolAnchor anchor = SymbolAnchor.center,
    Size maxSize = const Size(256, 256),
    Duration imageTimeout = const Duration(seconds: 3),
  }) async {
    final picture = await pictureOfWidget(
      widget,
      context: context,
      size: size,
      pixelRatio: pixelRatio,
      maxSize: maxSize,
      wait: imageTimeout,
    );
    // The size of the whole picture, to the last pixel, so that it is
    // drawn at its own pixels.
    return MarkerIcon.image(
      picture.image,
      size: picture.image.width / picture.pixelRatio,
      anchor: anchor,
    );
  }

  /// Releases the picture of an icon made with [fromWidget] (or of
  /// [MarkerIcon.image]), once no layer shows the icon any more. Pins and
  /// dots have none.
  void dispose() => image?.dispose();

  /// Paints the icon at its size in logical pixels, for the pictures the
  /// map makes of its markers.
  @internal
  SpritePainter get painter => _painter;

  SpritePainter get _painter => switch (_kind) {
    0 => SpritePainter(ui.Size((size * 0.72).ceilToDouble(), size), _pin),
    1 => SpritePainter(ui.Size.square(size), _dot),
    _ => SpritePainter(
      ui.Size(size, size * image!.height / image!.width),
      (canvas, at) => canvas.drawImageRect(
        image!,
        ui.Rect.fromLTWH(
          0,
          0,
          image!.width.toDouble(),
          image!.height.toDouble(),
        ),
        ui.Offset.zero & at,
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      ),
    ),
  };

  void _pin(ui.Canvas canvas, ui.Size at) {
    final w = at.width, h = at.height;
    final r = w / 2 - 1.5;
    final cx = w / 2, cy = r + 1.5;
    final shape = ui.Path()
      ..moveTo(cx, h - 0.5)
      ..cubicTo(cx - r * 0.3, h - r * 0.9, cx - r, cy + r * 0.95, cx - r, cy)
      ..arcToPoint(ui.Offset(cx + r, cy), radius: ui.Radius.circular(r))
      ..cubicTo(cx + r, cy + r * 0.95, cx + r * 0.3, h - r * 0.9, cx, h - 0.5)
      ..close();
    canvas
      ..drawPath(shape, ui.Paint()..color = color)
      ..drawPath(
        shape,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = ui.Color.lerp(color, const ui.Color(0xFF000000), 0.3)!,
      )
      ..drawCircle(
        ui.Offset(cx, cy),
        r * 0.4,
        ui.Paint()..color = const ui.Color(0xFFFFFFFF),
      );
  }

  void _dot(ui.Canvas canvas, ui.Size at) {
    final center = at.center(ui.Offset.zero);
    final radius = at.shortestSide / 2;
    canvas
      ..drawCircle(center, radius, ui.Paint()..color = borderColor)
      ..drawCircle(center, radius - borderWidth, ui.Paint()..color = color);
  }

  @override
  bool operator ==(Object other) =>
      other is MarkerIcon &&
      other._kind == _kind &&
      other.color == color &&
      other.size == size &&
      other.borderColor == borderColor &&
      other.borderWidth == borderWidth &&
      other.anchor == anchor &&
      identical(other.image, image);

  @override
  int get hashCode => Object.hash(_kind, color, size, borderWidth, anchor);
}

/// A marker of a [MarkerLayer].
@immutable
class MapPin {
  /// Creates a marker at [position].
  const MapPin({
    required this.position,
    this.icon = const MarkerIcon.pin(),
    this.label,
    this.data,
    this.draggable = false,
    this.properties = const {},
    this.rotation,
    this.flat = false,
    this.zIndex = 0,
    this.opacity = 1,
    this.id,
  }) : assert(opacity >= 0 && opacity <= 1);

  /// Where the marker is.
  final LatLng position;

  /// How it looks.
  final MarkerIcon icon;

  /// Which way the icon points, in degrees clockwise from north: the
  /// heading of a vehicle. The icon then turns with the map, so on the
  /// screen it is turned by `rotation - bearing`. A pin turns about its
  /// tip. Null (the default) keeps the icon upright on the screen.
  final double? rotation;

  /// Whether the icon lies flat on the ground instead of standing upright
  /// facing the screen: it is seen in perspective as the map tilts, and
  /// turned by [rotation] (or pointing north). The [label] still faces the
  /// screen.
  final bool flat;

  /// The draw order: markers with a higher value are drawn over those with
  /// a lower one. Among markers of one value those further south are in
  /// front. In a layer with clusters it orders the markers of one kind
  /// only: each kind (upright, turned with the map or lying flat; a pin or
  /// a dot) is a symbol layer of its own, and the layers keep their order.
  final int zIndex;

  /// How opaque the marker and its label are, from 0 to 1. A marker of
  /// opacity 0 is left out: it is not drawn or hit, keeps no label away
  /// and, with clusters, is not counted in them.
  final double opacity;

  /// What the marker stays when the list of markers is built again: a
  /// marker of a [MarkerLayer] without clusters that keeps its id glides
  /// from its old place to its new one. Markers without an id are matched
  /// by their place in the list. Ids must differ within a layer.
  final Object? id;

  /// A text under the marker.
  final String? label;

  /// Anything of your own that goes with the marker: you get the marker
  /// back when it is tapped.
  final Object? data;

  /// Whether the user can drag the marker to another place. See
  /// `MarkerLayer.onMarkerDragEnd`.
  final bool draggable;

  /// Properties of the marker's feature: numbers here make the totals of
  /// the clusters the marker falls into (see `MapClustering.totals`), and
  /// a tap on the marker finds them in `MapFeatureHit.properties`. The
  /// names `icon`, `anchor`, `label`, `sort`, `rotation`, `turn` and
  /// `opacity` are used by the layer.
  final Map<String, Object?> properties;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapPin &&
          other.position == position &&
          other.icon == icon &&
          other.label == label &&
          other.data == data &&
          other.draggable == draggable &&
          other.rotation == rotation &&
          other.flat == flat &&
          other.zIndex == zIndex &&
          other.opacity == opacity &&
          other.id == id &&
          mapEquals(other.properties, properties);

  @override
  int get hashCode => Object.hash(
    position,
    icon,
    label,
    draggable,
    rotation,
    flat,
    zIndex,
    opacity,
    id,
  );

  @override
  String toString() =>
      'MapPin(${position.latitude}, ${position.longitude}'
      '${label == null ? '' : ', $label'}'
      '${rotation == null ? '' : ', rotation: $rotation'}'
      '${flat ? ', flat' : ''})';
}

/// Draws markers on the map, as many as you have: they are drawn on the
/// GPU, and markers that come close together can be gathered into
/// clusters that show how many they are.
///
/// ```dart
/// MarkerLayer(
///   markers: [
///     for (final shop in shops)
///       MapPin(position: shop.position, label: shop.name, data: shop),
///   ],
///   cluster: const MapClustering(),
/// )
/// ```
///
/// Every marker shows, also where markers cover each other, and keeps the
/// labels of the layers under it away (see [ignorePlacement]). For a few
/// markers that are widgets of their own (with animations, with gestures)
/// use `MapMarker` in `GpuMap.children` instead.
///
/// Without [cluster] the markers are drawn as one set that is updated in
/// place: build the layer again with markers that moved (vehicles, every
/// second) and only what changed is sent to the GPU. A marker that moved
/// glides to its new place in [glideDuration], and a marker that turned
/// ([MapPin.rotation]) turns the short way. Markers are told apart by
/// [MapPin.id], else by their place in the list.
class MarkerLayer extends VectorTileLayer {
  /// Creates a layer of [markers].
  const MarkerLayer({
    required this.markers,
    this.cluster,
    this.clusterColor = const ui.Color(0xFF1565C0),
    this.clusterTextColor = const ui.Color(0xFFFFFFFF),
    this.labelColor = const ui.Color(0xFF263238),
    this.labelHaloColor = const ui.Color(0xFFFFFFFF),
    this.labelSize = 12,
    this.fontFamily,
    this.ignorePlacement = false,
    this.glideDuration = const Duration(milliseconds: 300),
    this.onMarkerTap,
    this.onClusterTap,
    this.onMarkerDragStart,
    this.onMarkerDrag,
    this.onMarkerDragEnd,
    super.maxCachedTiles,
    super.onTap,
    super.onHover,
    super.cursor,
  });

  /// The markers.
  final List<MapPin> markers;

  /// How markers are gathered into clusters; null (the default) shows
  /// every marker at every zoom.
  final MapClustering? cluster;

  /// How long a marker takes to glide to a new place, and to turn to a new
  /// [MapPin.rotation], when the layer is built again with it there.
  /// [Duration.zero] moves markers at once; so does the platform's request
  /// for less motion, and a move further than the view is wide. Only for a
  /// layer without [cluster].
  final Duration glideDuration;

  /// The color of a cluster.
  final ui.Color clusterColor;

  /// The color of the number on a cluster.
  final ui.Color clusterTextColor;

  /// The color of the texts under the markers.
  final ui.Color labelColor;

  /// The color of the outline of those texts.
  final ui.Color labelHaloColor;

  /// The font size of those texts in logical pixels.
  final double labelSize;

  /// The font family of the texts; null uses the font of the platform.
  final String? fontFamily;

  /// Lets the labels of the layers under this one show where the markers
  /// and clusters are, under them. By default a marker keeps those labels
  /// away, as markers do in MapLibre: the map places the labels of all its
  /// layers together, from the top layer down.
  final bool ignorePlacement;

  /// Called when the user taps a marker.
  final void Function(MapPin marker)? onMarkerTap;

  /// Called when the user taps a cluster, with its place and
  /// `MapFeatureHit.pointCount`, and the totals of [MapClustering.totals]
  /// in `MapFeatureHit.properties`. Left out, the map zooms in on the
  /// cluster until it falls apart.
  final void Function(MapFeatureHit cluster)? onClusterTap;

  /// Called when the user starts to drag a marker that is
  /// [MapPin.draggable]. The map does not pan while a marker is dragged.
  final void Function(MapPin marker)? onMarkerDragStart;

  /// Called as a dragged marker moves, with the place under its anchor.
  final void Function(MapPin marker, LatLng position)? onMarkerDrag;

  /// Called when the user drops a dragged marker, with its new place.
  ///
  /// While the finger moves, a picture of the marker follows it and the
  /// marker itself stays where it was: give the layer the marker at its
  /// new place to move it.
  ///
  /// ```dart
  /// onMarkerDragEnd: (marker, position) => setState(() {
  ///   pins[pins.indexOf(marker)] = MapPin(position: position, draggable: true);
  /// }),
  /// ```
  final void Function(MapPin marker, LatLng position)? onMarkerDragEnd;

  @override
  bool get handlesTaps =>
      onTap != null ||
      onMarkerTap != null ||
      onClusterTap != null ||
      cluster != null;

  @override
  void handleTap(MapHit hit, MapController controller) {
    if (hit is! MapFeatureHit) return;
    onTap?.call(hit);
    final clusterId = hit.clusterId;
    if (clusterId != null) {
      final onClusterTap = this.onClusterTap;
      if (onClusterTap != null) {
        onClusterTap(hit);
      } else {
        controller.animateTo(
          center: hit.position,
          zoom: data.clusterExpansionZoom(clusterId),
        );
      }
      return;
    }
    final feature = hit.feature;
    final marker = feature == null ? null : markerOf(feature);
    if (marker != null) onMarkerTap?.call(marker);
  }

  @override
  bool get handlesDrags =>
      onMarkerDragStart != null ||
      onMarkerDrag != null ||
      onMarkerDragEnd != null;

  @override
  MapLayerDrag? dragFor(MapHit hit, MapController controller, ui.Offset point) {
    if (hit is! MapFeatureHit || hit.clusterId != null) return null;
    final feature = hit.feature;
    final marker = feature == null ? null : markerOf(feature);
    if (marker == null || !marker.draggable) return null;
    final anchor = controller.latLngToScreen(marker.position);
    if (anchor == null) return null;
    // The finger holds the marker where it took it.
    final grip = anchor - point;
    LatLng? at(ui.Offset finger) => controller.screenToLatLng(finger + grip);
    onMarkerDragStart?.call(marker);
    // The angle of the icon on the screen, for its picture under the
    // finger.
    final turn = marker.rotation == null
        ? 0.0
        : marker.rotation! - controller.camera.bearing;
    return MapLayerDrag(
      update: (finger) {
        final position = at(finger);
        if (position != null) onMarkerDrag?.call(marker, position);
      },
      end: (finger) {
        final position = at(finger);
        if (position == null) return;
        // Put down where the finger let go: it does not glide there.
        dropped[marker] = true;
        onMarkerDragEnd?.call(marker, position);
      },
      preview: (finger) => _DraggedPin(marker.icon, finger + grip, turn),
    );
  }

  /// Markers that were just dropped after a drag: put where they were
  /// dropped without gliding there.
  @internal
  static final dropped = Expando<bool>('dropped markers');

  @override
  MapLayerRenderer createRenderer() =>
      cluster == null ? MarkerRenderer(this) : VectorTileRenderer(this);

  @override
  MapData get mapData => data;

  static final _shapes = _MarkerCache();

  (MapData, MapStyle) get _built => _shapes.of(this);

  /// The markers as map data: the feature of each has its place in
  /// [markers] as its id.
  MapData get data => _built.$1;

  @override
  MapStyle get effectiveStyle => _built.$2;

  /// The marker a feature of [data] (or of a hit on the layer) stands for,
  /// or null for a cluster.
  MapPin? markerOf(MapFeature feature) {
    // Without clusters: the marker drawn where the hit is, also while the
    // layer waits to draw a new list.
    final drawn = drawnPins[feature];
    if (drawn != null) return drawn;
    final id = feature.id;
    return id is int && id >= 0 && id < markers.length ? markers[id] : null;
  }

  /// The pins of the features of hits on markers drawn without clusters.
  @internal
  static final drawnPins = Expando<MapPin>('drawn markers');
}

/// What was made of the markers of the last few [MarkerLayer]s.
class _MarkerCache {
  final _known = ShapeMemo<MadeOfShapes<MapPin>>(recent: 6);

  (MapData, MapStyle) of(MarkerLayer layer) {
    final look = [
      layer.cluster,
      layer.clusterColor,
      layer.clusterTextColor,
      layer.labelColor,
      layer.labelHaloColor,
      layer.labelSize,
      layer.fontFamily,
      layer.ignorePlacement,
    ];
    final known = _known.find(
      layer,
      (entry) =>
          listEquals(entry.look as List<Object?>, look) &&
          listEquals(entry.shapes, layer.markers),
    );
    if (known != null) return (known.data, known.style);
    final built = _build(layer);
    _known.add(
      MadeOfShapes(layer.markers, look, built.$1, built.$2),
      layer: layer,
      style: built.$2,
    );
    return built;
  }

  // The properties of a marker's feature that the layer's style reads.
  static const _reserved = {
    'icon',
    'anchor',
    'label',
    'sort',
    'rotation',
    'turn',
    'opacity',
  };

  /// How a marker stands: upright, upright and turned with the map, or
  /// flat on the ground.
  static String _turnOf(MapPin marker) => marker.flat
      ? 'flat'
      : marker.rotation == null
      ? 'none'
      : 'map';

  static (MapData, MapStyle) _build(MarkerLayer layer) {
    final icons = <MarkerIcon>[];
    final features = <MapFeature>[];
    // The kinds of markers there are, for a style layer each.
    final kinds = <(SymbolAnchor, String)>{};
    var translucent = false;
    for (var i = 0; i < layer.markers.length; i++) {
      final marker = layer.markers[i];
      // Not drawn, not hit, keeps no label away, and not counted in a
      // cluster, as without clusters.
      if (marker.opacity <= 0) continue;
      var icon = icons.indexOf(marker.icon);
      if (icon < 0) {
        icon = icons.length;
        icons.add(marker.icon);
      }
      final turn = _turnOf(marker);
      kinds.add((marker.icon.anchor, turn));
      if (marker.opacity < 1) translucent = true;
      features.add(
        MapFeature.point(
          marker.position,
          properties: {
            for (final entry in marker.properties.entries)
              if (!_reserved.contains(entry.key)) entry.key: entry.value,
            'icon': 'marker-$icon',
            'anchor': marker.icon.anchor.name,
            'label': ?marker.label,
            'turn': turn,
            'rotation': ?marker.rotation,
            if (marker.opacity < 1) 'opacity': marker.opacity,
            // Higher z orders are drawn later, in front, and of one z
            // order the markers further south. Labels sort within
            // ±9 000 000.
            'sort':
                marker.zIndex.clamp(-40000, 40000) * 200 -
                marker.position.latitude,
          },
          id: i,
        ),
      );
    }

    SpritePainter bubble(double size) =>
        SpritePainter(ui.Size.square(size), (canvas, at) {
          final center = at.center(ui.Offset.zero);
          canvas
            ..drawCircle(
              center,
              size / 2,
              ui.Paint()..color = layer.clusterColor.withValues(alpha: 0.3),
            )
            ..drawCircle(
              center,
              size / 2 - 5,
              ui.Paint()..color = layer.clusterColor,
            );
        });
    final images = SpriteSheet.paint({
      for (var i = 0; i < icons.length; i++) 'marker-$i': icons[i]._painter,
      'cluster-1': bubble(36),
      'cluster-2': bubble(44),
      'cluster-3': bubble(54),
    });

    SymbolStyle clusters(String id, Filter count) => SymbolStyle(
      id: id,
      filter: Filter.all([const Filter.has('point_count'), count]),
      textProperties: const ['point_count_abbreviated'],
      iconImage: id,
      textOverIcon: true,
      allowOverlap: true,
      ignorePlacement: layer.ignorePlacement,
      size: const ZoomDouble(13),
      fontWeight: 700,
      color: ZoomColor(layer.clusterTextColor),
      haloWidth: const ZoomDouble(0),
      fontFamily: layer.fontFamily,
    );
    // A translucent marker has a translucent label too.
    const opacity = Expression.coalesce([Expression.get('opacity'), 1]);
    ZoomColor faded(ui.Color color) => !translucent
        ? ZoomColor(color)
        : ZoomColor.expression(
            Expression('rgba', [
              (color.r * 255).round(),
              (color.g * 255).round(),
              (color.b * 255).round(),
              opacity * color.a,
            ]),
            fallback: color,
          );
    SymbolStyle singles(SymbolAnchor anchor, String turn) => SymbolStyle(
      id: turn == 'none'
          ? 'markers-${anchor.name}'
          : 'markers-${anchor.name}-$turn',
      filter: Filter.all([
        Filter.eq('anchor', anchor.name),
        Filter.eq('turn', turn),
      ]),
      textProperties: const ['label'],
      iconImage: '{icon}',
      iconAnchor: anchor,
      iconRotate: turn == 'none'
          ? const ZoomDouble(0)
          : const ZoomDouble.expression(Expression.get('rotation')),
      iconRotationAlignment: turn == 'none'
          ? SymbolAlignment.viewport
          : SymbolAlignment.map,
      iconPitchAlignment: turn == 'flat'
          ? SymbolAlignment.map
          : SymbolAlignment.viewport,
      iconOpacity: translucent
          ? const ZoomDouble.expression(opacity, fallback: 1)
          : const ZoomDouble(1),
      allowOverlap: true,
      ignorePlacement: layer.ignorePlacement,
      sortProperty: 'sort',
      size: ZoomDouble(layer.labelSize),
      fontWeight: 600,
      color: faded(layer.labelColor),
      haloColor: faded(layer.labelHaloColor),
      fontFamily: layer.fontFamily,
    );
    final data = MapData(features, cluster: layer.cluster);
    final style = MapStyle(
      name: 'markers',
      source: data.source,
      background: const ui.Color(0x00000000),
      images: images,
      layers: [
        // The first is drawn on top: markers that lie on the ground under
        // those that stand.
        for (final turn in const ['none', 'map', 'flat'])
          for (final anchor in SymbolAnchor.values)
            if (turn == 'none' || kinds.contains((anchor, turn)))
              singles(anchor, turn),
        clusters('cluster-1', const Filter.lt('point_count', 10)),
        clusters(
          'cluster-2',
          const Filter.all([
            Filter.gte('point_count', 10),
            Filter.lt('point_count', 100),
          ]),
        ),
        clusters('cluster-3', const Filter.gte('point_count', 100)),
      ],
    );
    return (data, style);
  }
}

/// The picture of a marker that follows the finger while it is dragged,
/// with its anchor at [anchor], turned clockwise by [turn] degrees about
/// it.
class _DraggedPin extends StatelessWidget {
  const _DraggedPin(this.icon, this.anchor, [this.turn = 0]);

  final MarkerIcon icon;
  final ui.Offset anchor;
  final double turn;

  @override
  Widget build(BuildContext context) {
    final painter = icon._painter;
    final size = painter.size;
    final bottom = icon.anchor == SymbolAnchor.bottom;
    return Positioned(
      left: anchor.dx - size.width / 2,
      top: anchor.dy - (bottom ? size.height : size.height / 2),
      child: IgnorePointer(
        child: Transform.rotate(
          angle: turn * math.pi / 180,
          alignment: bottom ? Alignment.bottomCenter : Alignment.center,
          child: CustomPaint(size: size, painter: _IconPainter(painter)),
        ),
      ),
    );
  }
}

class _IconPainter extends CustomPainter {
  _IconPainter(this.icon);

  final SpritePainter icon;

  @override
  void paint(ui.Canvas canvas, ui.Size size) => icon.paint(canvas, size);

  @override
  bool shouldRepaint(_IconPainter oldDelegate) =>
      !identical(oldDelegate.icon, icon);
}
