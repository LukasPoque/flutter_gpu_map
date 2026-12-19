import 'package:flutter/foundation.dart';

import 'lat_lng.dart';

/// The four places on the map where the corners of a picture go: for an
/// `ImageOverlayLayer`.
///
/// Any four places that make a convex shape will do, so a scanned map or a
/// floor plan can be turned, stretched and skewed to fit the map. The
/// picture is mapped onto them with a perspective transform: straight lines
/// of the picture stay straight on the map, as they would on a photograph
/// of a sheet lying on the ground.
///
/// ```dart
/// const ImageCorners(
///   topLeft: LatLng(52.5230, 13.3590),
///   topRight: LatLng(52.5290, 13.3880),
///   bottomRight: LatLng(52.5120, 13.3900),
///   bottomLeft: LatLng(52.5095, 13.3700),
/// )
/// ```
///
/// The order is that of the `coordinates` of an `image` source in a
/// MapLibre style: top left, top right, bottom right, bottom left.
@immutable
class ImageCorners {
  /// Puts the corners of the picture on four places.
  const ImageCorners({
    required LatLng topLeft,
    required LatLng topRight,
    required LatLng bottomRight,
    required LatLng bottomLeft,
  }) : _topLeft = topLeft,
       _topRight = topRight,
       _bottomRight = bottomRight,
       _bottomLeft = bottomLeft,
       _bounds = null;

  /// Puts the picture, north up, on the rectangle of [bounds]: its top left
  /// corner on the north-west corner of the bounds.
  const ImageCorners.bounds(LatLngBounds bounds)
    : _bounds = bounds,
      _topLeft = null,
      _topRight = null,
      _bottomRight = null,
      _bottomLeft = null;

  final LatLng? _topLeft, _topRight, _bottomRight, _bottomLeft;
  final LatLngBounds? _bounds;

  /// Where the top left corner of the picture goes.
  LatLng get topLeft => _topLeft ?? LatLng(_bounds!.north, _bounds.west);

  /// Where the top right corner of the picture goes.
  LatLng get topRight => _topRight ?? LatLng(_bounds!.north, _bounds.east);

  /// Where the bottom right corner of the picture goes.
  LatLng get bottomRight =>
      _bottomRight ?? LatLng(_bounds!.south, _bounds.east);

  /// Where the bottom left corner of the picture goes.
  LatLng get bottomLeft => _bottomLeft ?? LatLng(_bounds!.south, _bounds.west);

  /// The four places from the top left corner clockwise: [topLeft],
  /// [topRight], [bottomRight], [bottomLeft].
  List<LatLng> toList() => [topLeft, topRight, bottomRight, bottomLeft];

  /// The smallest bounds that hold the four places, for
  /// `MapController.fitBounds`.
  LatLngBounds get bounds => _bounds ?? LatLngBounds.fromPoints(toList());

  @override
  bool operator ==(Object other) =>
      other is ImageCorners &&
      other.topLeft == topLeft &&
      other.topRight == topRight &&
      other.bottomRight == bottomRight &&
      other.bottomLeft == bottomLeft;

  @override
  int get hashCode => Object.hash(topLeft, topRight, bottomRight, bottomLeft);

  @override
  String toString() =>
      'ImageCorners($topLeft, $topRight, $bottomRight, $bottomLeft)';
}
