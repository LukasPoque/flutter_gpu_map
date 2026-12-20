import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter/painting.dart' show EdgeInsets;

import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';

/// What `GpuMap.cameraBounds` keeps inside its area.
enum CameraBoundsMode {
  /// The whole view: the widget as it shows the map when it looks straight
  /// down, turned with the bearing, also the part that the padding covers.
  /// No place outside the area shows, and the zoom rises where the area is
  /// smaller than the view. A tilted view can reach past the area in the
  /// distance.
  view,

  /// Only the center of the camera: the edges of the view can show the map
  /// outside the area.
  center,
}

/// Where the camera center is drawn on a widget of [size]: the middle of
/// what [padding] leaves free, kept on the widget when the padding is
/// wider than it.
Offset middleOf(Size size, EdgeInsets padding) => Offset(
  (padding.left + (size.width - padding.horizontal) / 2).clamp(0.0, size.width),
  (padding.top + (size.height - padding.vertical) / 2).clamp(0.0, size.height),
);

/// How far a widget reaches from the camera center when it looks straight
/// down, turned with the bearing: in logical pixels to the west, east,
/// north and south. All four are 0 or more.
class ViewReach {
  /// The reach of a widget of [size] with [padding] at [bearing] degrees.
  factory ViewReach(Size size, EdgeInsets padding, double bearing) {
    final center = middleOf(size, padding);
    final b = bearing * math.pi / 180;
    final sinB = math.sin(b), cosB = math.cos(b);
    var west = 0.0, east = 0.0, north = 0.0, south = 0.0;
    for (final (cornerX, cornerY) in [
      (0.0, 0.0),
      (size.width, 0.0),
      (0.0, size.height),
      (size.width, size.height),
    ]) {
      // From the center on screen: right and down.
      final right = cornerX - center.dx, down = cornerY - center.dy;
      // On the map: east and south. Up on screen is the bearing.
      final x = right * cosB - down * sinB;
      final y = right * sinB + down * cosB;
      west = math.max(west, -x);
      east = math.max(east, x);
      north = math.max(north, -y);
      south = math.max(south, y);
    }
    return ViewReach._(west, east, north, south);
  }

  const ViewReach._(this.west, this.east, this.north, this.south);

  /// Logical pixels from the camera center to the edge of the view, in each
  /// direction of the compass.
  final double west, east, north, south;
}

/// An area for the camera in normalized Mercator, with the longitudes of
/// an area across the antimeridian unwrapped: [east] is then beyond 1.
class CameraArea {
  /// The area of [bounds]. Its west edge east of its east edge (170 to
  /// -170), or its east edge past 180 (170 to 190), go across the
  /// antimeridian; an area of 360 degrees or more is all around the world
  /// and keeps the longitude free.
  factory CameraArea(LatLngBounds bounds) {
    var west = WebMercator.xFromLng(bounds.west);
    var east = WebMercator.xFromLng(bounds.east);
    final turns = west.floorToDouble();
    west -= turns;
    east -= turns;
    final around = east - west >= 1;
    while (east < west) {
      east += 1;
    }
    return CameraArea._(
      west,
      east,
      WebMercator.yFromLat(bounds.north),
      WebMercator.yFromLat(bounds.south),
      around,
    );
  }

  const CameraArea._(
    this.west,
    this.east,
    this.north,
    this.south,
    this.allAround,
  );

  /// The edges in normalized Mercator: x grows east, y grows south.
  final double west, east, north, south;

  /// Whether the area goes all around the world, so that it keeps no
  /// longitude out.
  final bool allAround;

  /// The lowest zoom at which a view of [reach] fits into the area;
  /// infinite for an area without width or height.
  double fitZoom(ViewReach reach) {
    double fit(double pixels, double span) {
      if (pixels <= 0) return double.negativeInfinity;
      if (span <= 0) return double.infinity;
      return math.log(pixels / (span * WebMercator.tileSize)) / math.ln2;
    }

    final across = allAround
        ? double.negativeInfinity
        : fit(reach.west + reach.east, east - west);
    return math.max(across, fit(reach.north + reach.south, south - north));
  }

  /// The camera center ([x], [y] in normalized Mercator, [x] in `[0, 1)`)
  /// moved as little as it takes for a view of [reach] at [zoom] to lie in
  /// the area. Where the view does not fit, the middle of the view is put
  /// on the middle of the area. The x it returns may lie beyond 1, in the
  /// copy of the world east of the first.
  ({double x, double y}) keep(
    double x,
    double y,
    double zoom,
    ViewReach reach,
  ) {
    final perPixel = 1 / (WebMercator.tileSize * math.pow(2.0, zoom));
    double inside(double value, double low, double high) =>
        low <= high ? value.clamp(low, high) : (low + high) / 2;

    var keptX = x;
    if (!allAround) {
      // The copy of the center that lies nearest to the area.
      double away(double value) => value < west
          ? west - value
          : value > east
          ? value - east
          : 0;
      for (final other in [x + 1, x - 1]) {
        if (away(other) < away(keptX)) keptX = other;
      }
      keptX = inside(
        keptX,
        west + reach.west * perPixel,
        east - reach.east * perPixel,
      );
    }
    final keptY = inside(
      y,
      north + reach.north * perPixel,
      south - reach.south * perPixel,
    );
    return (x: keptX, y: keptY);
  }
}
