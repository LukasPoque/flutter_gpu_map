import 'dart:math' as math;

import 'lat_lng.dart';

/// Spherical Web Mercator (EPSG:3857) helpers.
///
/// The map works in two related spaces:
///
/// * **Normalized Mercator**: the whole world is the unit square, `x` growing
///   east from 0 at 180°W and `y` growing **south** from 0 at ~85.05°N. This
///   is the tile grid's space (tile `z/x/y` covers `[x, x+1] / 2^z`).
/// * **Mercator meters**: normalized coordinates times [worldSize]. One unit
///   is one meter on the ground only at the equator; elsewhere a ground meter
///   is `1 / cos(latitude)` units (see [metersPerUnit]).
abstract final class WebMercator {
  /// The WGS 84 semi-major axis, the sphere radius Web Mercator uses.
  static const double earthRadius = 6378137.0;

  /// The side of the projected world square in Mercator meters.
  static const double worldSize = 2 * math.pi * earthRadius;

  /// The latitude at which the projected world becomes square.
  static const double maxLatitude = 85.05112877980659;

  /// The on-screen size of one tile at its native zoom, in logical pixels.
  /// Zoom levels follow the vector-tile convention (MapLibre, Mapbox GL):
  /// at zoom 0 the world is 512 logical pixels wide.
  static const double tileSize = 512.0;

  /// Normalized x for a longitude in degrees.
  static double xFromLng(double lng) => (lng + 180.0) / 360.0;

  /// Normalized y for a latitude in degrees. Clamped to [maxLatitude].
  static double yFromLat(double lat) {
    final clamped = lat.clamp(-maxLatitude, maxLatitude);
    final s = math.sin(clamped * math.pi / 180.0);
    return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
  }

  /// Longitude in degrees for a normalized x.
  static double lngFromX(double x) => x * 360.0 - 180.0;

  /// Latitude in degrees for a normalized y.
  static double latFromY(double y) {
    final n = math.pi * (1 - 2 * y);
    return 180.0 / math.pi * math.atan(_sinh(n));
  }

  static double _sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;

  /// Projects [latLng] to normalized Mercator.
  static ({double x, double y}) project(LatLng latLng) =>
      (x: xFromLng(latLng.longitude), y: yFromLat(latLng.latitude));

  /// The geographic coordinate at normalized Mercator ([x], [y]).
  static LatLng unproject(double x, double y) =>
      LatLng(latFromY(y), lngFromX(x));

  /// Mercator meters per logical pixel at [zoom] (at the equator this is
  /// also ground meters per pixel).
  static double unitsPerPixel(double zoom) =>
      worldSize / (tileSize * math.pow(2.0, zoom));

  /// Ground meters covered by one Mercator meter at [latitude]. Multiply a
  /// Mercator length by this to get meters; divide a height in meters by it
  /// to get scene units.
  static double metersPerUnit(double latitude) =>
      math.cos(latitude * math.pi / 180.0);

  /// Ground meters per logical pixel at [latitude] and [zoom].
  static double metersPerPixel(double latitude, double zoom) =>
      unitsPerPixel(zoom) * metersPerUnit(latitude);

  /// The side of a tile at zoom [z] in Mercator meters.
  static double tileSizeUnits(int z) => worldSize / (1 << z);
}
