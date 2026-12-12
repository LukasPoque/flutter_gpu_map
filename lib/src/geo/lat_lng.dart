import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A geographic coordinate in degrees (WGS 84).
@immutable
class LatLng {
  /// Creates a coordinate from a [latitude] and [longitude] in degrees.
  const LatLng(this.latitude, this.longitude);

  /// Degrees north of the equator, in `[-90, 90]`.
  final double latitude;

  /// Degrees east of the prime meridian. Not normalized; see [wrapped].
  final double longitude;

  /// This coordinate with its longitude wrapped into `[-180, 180)`.
  LatLng get wrapped {
    if (longitude >= -180 && longitude < 180) return this;
    var lng = (longitude + 180) % 360;
    if (lng < 0) lng += 360;
    return LatLng(latitude, lng - 180);
  }

  /// Great-circle distance to [other] in meters (haversine, spherical Earth).
  double distanceTo(LatLng other) {
    const r = 6371008.8;
    final p1 = latitude * math.pi / 180;
    final p2 = other.latitude * math.pi / 180;
    final dp = p2 - p1;
    final dl = (other.longitude - longitude) * math.pi / 180;
    final a =
        math.sin(dp / 2) * math.sin(dp / 2) +
        math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  @override
  bool operator ==(Object other) =>
      other is LatLng &&
      other.latitude == latitude &&
      other.longitude == longitude;

  @override
  int get hashCode => Object.hash(latitude, longitude);

  @override
  String toString() =>
      'LatLng(${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)})';
}

/// A latitude/longitude aligned rectangle.
@immutable
class LatLngBounds {
  /// Creates bounds from its [southwest] and [northeast] corners.
  const LatLngBounds({required this.southwest, required this.northeast});

  /// The smallest bounds containing every point in [points].
  factory LatLngBounds.fromPoints(Iterable<LatLng> points) {
    var south = double.infinity, west = double.infinity;
    var north = -double.infinity, east = -double.infinity;
    for (final p in points) {
      south = math.min(south, p.latitude);
      north = math.max(north, p.latitude);
      west = math.min(west, p.longitude);
      east = math.max(east, p.longitude);
    }
    if (south == double.infinity) {
      throw ArgumentError.value(points, 'points', 'must not be empty');
    }
    return LatLngBounds(
      southwest: LatLng(south, west),
      northeast: LatLng(north, east),
    );
  }

  /// The corner with the smallest latitude and longitude.
  final LatLng southwest;

  /// The corner with the largest latitude and longitude.
  final LatLng northeast;

  /// The southern edge, in degrees.
  double get south => southwest.latitude;

  /// The western edge, in degrees.
  double get west => southwest.longitude;

  /// The northern edge, in degrees.
  double get north => northeast.latitude;

  /// The eastern edge, in degrees.
  double get east => northeast.longitude;

  /// The midpoint of the bounds.
  LatLng get center => LatLng((south + north) / 2, (west + east) / 2);

  /// Whether [point] lies inside or on the edge of these bounds.
  bool contains(LatLng point) =>
      point.latitude >= south &&
      point.latitude <= north &&
      point.longitude >= west &&
      point.longitude <= east;

  @override
  bool operator ==(Object other) =>
      other is LatLngBounds &&
      other.southwest == southwest &&
      other.northeast == northeast;

  @override
  int get hashCode => Object.hash(southwest, northeast);

  @override
  String toString() => 'LatLngBounds($southwest, $northeast)';
}
