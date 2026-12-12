import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';

/// Where the map is looking: a point on the ground, how close, and from
/// which direction.
///
/// Zoom follows the vector-tile convention (MapLibre, Mapbox GL): the world
/// is 512 logical pixels wide at zoom 0 and doubles with every level. That is
/// one level less than raster-tile maps such as `flutter_map` show for the
/// same scale.
@immutable
class MapCamera {
  /// Creates a camera looking at [center].
  const MapCamera({
    required this.center,
    this.zoom = 12,
    this.bearing = 0,
    this.pitch = 0,
  });

  /// The geographic point at the center of the view.
  final LatLng center;

  /// The zoom level at the center of the view.
  final double zoom;

  /// The compass direction that is up on screen, in degrees clockwise from
  /// north. 0 keeps north up; 90 puts east up.
  final double bearing;

  /// The tilt in degrees: 0 looks straight down, larger values look toward
  /// the horizon.
  final double pitch;

  /// A copy of this camera with some fields replaced.
  MapCamera copyWith({
    LatLng? center,
    double? zoom,
    double? bearing,
    double? pitch,
  }) => MapCamera(
    center: center ?? this.center,
    zoom: zoom ?? this.zoom,
    bearing: bearing ?? this.bearing,
    pitch: pitch ?? this.pitch,
  );

  /// Interpolates between two cameras, turning the shorter way around.
  static MapCamera lerp(MapCamera a, MapCamera b, double t) {
    var turn = (b.bearing - a.bearing) % 360;
    if (turn > 180) turn -= 360;
    return MapCamera(
      center: LatLng(
        lerpDouble(a.center.latitude, b.center.latitude, t)!,
        lerpDouble(a.center.longitude, b.center.longitude, t)!,
      ),
      zoom: lerpDouble(a.zoom, b.zoom, t)!,
      bearing: a.bearing + turn * t,
      pitch: lerpDouble(a.pitch, b.pitch, t)!,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MapCamera &&
      other.center == center &&
      other.zoom == zoom &&
      other.bearing == bearing &&
      other.pitch == pitch;

  @override
  int get hashCode => Object.hash(center, zoom, bearing, pitch);

  @override
  String toString() =>
      'MapCamera($center, zoom: ${zoom.toStringAsFixed(2)}, '
      'bearing: ${bearing.toStringAsFixed(1)}, '
      'pitch: ${pitch.toStringAsFixed(1)})';
}
