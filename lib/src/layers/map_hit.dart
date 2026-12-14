import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import 'map_layer.dart';

/// What lies under a point of the screen on a layer of the map: the answer
/// of `MapController.hitTest`.
@immutable
class MapHit {
  /// Creates a hit.
  const MapHit({
    required this.layer,
    required this.position,
    required this.altitude,
    required this.distance,
  });

  /// The layer that was hit.
  final MapLayer layer;

  /// The place that was hit.
  final LatLng position;

  /// The height of the hit above the map's zero level, in meters: for a
  /// model of a 3D Tiles layer, its height above the ellipsoid.
  final double altitude;

  /// How far the hit is from the camera, in meters.
  final double distance;

  @override
  String toString() =>
      'MapHit(${position.latitude.toStringAsFixed(6)}, '
      '${position.longitude.toStringAsFixed(6)}, '
      '${altitude.toStringAsFixed(1)} m)';
}
