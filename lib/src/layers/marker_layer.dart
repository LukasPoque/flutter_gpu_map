import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/widgets.dart';

import '../data/clustering.dart';
import '../data/map_data.dart';
import '../data/map_feature.dart';
import '../geo/lat_lng.dart';
import '../style/filter.dart';
import '../style/map_style.dart';
import '../style/sprite_sheet.dart';
import '../style/style_layer.dart';
import '../style/zoom_value.dart';
import '../camera/map_controller.dart';
import 'map_hit.dart';
import 'map_layer.dart';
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
  });

  /// Where the marker is.
  final LatLng position;

  /// How it looks.
  final MarkerIcon icon;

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
  /// names `icon`, `anchor`, `label` and `sort` are used by the layer.
  final Map<String, Object?> properties;

  @override
  bool operator ==(Object other) =>
      other is MapPin &&
      other.position == position &&
      other.icon == icon &&
      other.label == label &&
      other.data == data &&
      other.draggable == draggable &&
      mapEquals(other.properties, properties);

  @override
  int get hashCode => Object.hash(position, icon, label, draggable);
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
    return MapLayerDrag(
      update: (finger) {
        final position = at(finger);
        if (position != null) onMarkerDrag?.call(marker, position);
      },
      end: (finger) {
        final position = at(finger);
        if (position != null) onMarkerDragEnd?.call(marker, position);
      },
      preview: (finger) => _DraggedPin(marker.icon, finger + grip),
    );
  }

  @override
  MapData get mapData => data;

  static final _shapes = _MarkerCache();

  (MapData, MapStyle) get _built => _shapes.of(this);

  /// The markers as map data: the feature of each has its place in
  /// [markers] as its id.
  MapData get data => _built.$1;

  @override
  MapStyle get effectiveStyle => _built.$2;

  /// The marker a feature of [data] stands for, or null for a cluster.
  MapPin? markerOf(MapFeature feature) {
    final id = feature.id;
    return id is int && id >= 0 && id < markers.length ? markers[id] : null;
  }
}

/// What was made of the markers of the last few [MarkerLayer]s.
class _MarkerCache {
  final _known = <(List<MapPin>, List<Object?>, MapData, MapStyle)>[];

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
    for (var i = _known.length - 1; i >= 0; i--) {
      final (markers, itsLook, data, style) = _known[i];
      if (listEquals(itsLook, look) &&
          (identical(markers, layer.markers) ||
              listEquals(markers, layer.markers))) {
        return (data, style);
      }
    }
    final built = _build(layer);
    _known.add((List.unmodifiable(layer.markers), look, built.$1, built.$2));
    if (_known.length > 6) _known.removeAt(0);
    return built;
  }

  // The properties of a marker's feature that the layer's style reads.
  static const _reserved = {'icon', 'anchor', 'label', 'sort'};

  static (MapData, MapStyle) _build(MarkerLayer layer) {
    final icons = <MarkerIcon>[];
    final features = <MapFeature>[];
    for (var i = 0; i < layer.markers.length; i++) {
      final marker = layer.markers[i];
      var icon = icons.indexOf(marker.icon);
      if (icon < 0) {
        icon = icons.length;
        icons.add(marker.icon);
      }
      features.add(
        MapFeature.point(
          marker.position,
          properties: {
            for (final entry in marker.properties.entries)
              if (!_reserved.contains(entry.key)) entry.key: entry.value,
            'icon': 'marker-$icon',
            'anchor': marker.icon.anchor.name,
            'label': ?marker.label,
            // Markers further south are drawn later, in front.
            'sort': -marker.position.latitude,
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
    SymbolStyle singles(SymbolAnchor anchor) => SymbolStyle(
      id: 'markers-${anchor.name}',
      filter: Filter.eq('anchor', anchor.name),
      textProperties: const ['label'],
      iconImage: '{icon}',
      iconAnchor: anchor,
      allowOverlap: true,
      ignorePlacement: layer.ignorePlacement,
      sortProperty: 'sort',
      size: ZoomDouble(layer.labelSize),
      fontWeight: 600,
      color: ZoomColor(layer.labelColor),
      haloColor: ZoomColor(layer.labelHaloColor),
      fontFamily: layer.fontFamily,
    );
    final data = MapData(features, cluster: layer.cluster);
    final style = MapStyle(
      name: 'markers',
      source: data.source,
      background: const ui.Color(0x00000000),
      images: images,
      layers: [
        singles(SymbolAnchor.center),
        singles(SymbolAnchor.bottom),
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
/// with its anchor at [anchor].
class _DraggedPin extends StatelessWidget {
  const _DraggedPin(this.icon, this.anchor);

  final MarkerIcon icon;
  final ui.Offset anchor;

  @override
  Widget build(BuildContext context) {
    final painter = icon._painter;
    final size = painter.size;
    final bottom = icon.anchor == SymbolAnchor.bottom;
    return Positioned(
      left: anchor.dx - size.width / 2,
      top: anchor.dy - (bottom ? size.height : size.height / 2),
      child: IgnorePointer(
        child: CustomPaint(size: size, painter: _IconPainter(painter)),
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
