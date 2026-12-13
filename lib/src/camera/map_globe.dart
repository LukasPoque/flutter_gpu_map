import 'dart:math' as math;

import '../geo/web_mercator.dart';
import 'map_camera.dart';

/// The shape of the map.
enum MapProjection {
  /// A globe when zoomed out, changing smoothly into the flat map while
  /// zooming in: from [MapGlobe.globeZoom] down the map is a sphere, from
  /// [MapGlobe.flatZoom] up it is flat.
  globe,

  /// The flat Web Mercator map at every zoom.
  mercator,
}

/// How the flat map is bent onto a globe for one camera.
///
/// The scene stays what it is on the flat map: Mercator meters around the
/// point the camera looks at, `x` east, `y` up, `z` north. [bend] takes a
/// point of that flat scene to where it is drawn. The globe touches the flat
/// map at the camera's center, so nothing moves there, and the further out
/// a point lies, the further it curves away.
///
/// The same arithmetic runs in the vertex shaders of the map's materials;
/// what is here places everything that is not drawn by them (markers,
/// labels, taps) and chooses the tiles.
class MapGlobe {
  /// Creates the bending for a view with [mix] between flat (0) and globe
  /// (1), centered at [latitude] in degrees.
  MapGlobe({required this.mix, required double latitude})
    : sinLatitude = math.sin(_clamp(latitude) * math.pi / 180),
      cosLatitude = math.cos(_clamp(latitude) * math.pi / 180),
      mercatorY =
          (0.5 - WebMercator.yFromLat(_clamp(latitude))) *
          WebMercator.worldSize,
      // Close up the globe is as large as the flat map says the Earth is
      // there (which is too large away from the equator); as a whole it has
      // one size wherever it is turned to.
      radius =
          WebMercator.earthRadius *
          ((1 - mix) / math.cos(_clamp(latitude) * math.pi / 180) + mix);

  /// The bending for [camera] under [projection].
  factory MapGlobe.of(MapCamera camera, MapProjection projection) {
    if (projection == MapProjection.mercator || camera.zoom >= flatZoom) {
      return flat;
    }
    final t = ((flatZoom - camera.zoom) / (flatZoom - globeZoom)).clamp(
      0.0,
      1.0,
    );
    return MapGlobe(
      // Eased at both ends.
      mix: t * t * (3 - 2 * t),
      latitude: camera.center.latitude,
    );
  }

  /// No bending: the flat map.
  static final MapGlobe flat = MapGlobe(mix: 0, latitude: 0);

  /// From this zoom up the map is flat.
  static const double flatZoom = 6.5;

  /// From this zoom down the map is a globe.
  static const double globeZoom = 5;

  static double _clamp(double latitude) =>
      latitude.clamp(-WebMercator.maxLatitude, WebMercator.maxLatitude);

  /// How much of a globe the map is: 0 flat, 1 a sphere.
  final double mix;

  /// The radius of the globe in scene units.
  final double radius;

  /// Sine and cosine of the latitude the camera looks at.
  final double sinLatitude, cosLatitude;

  /// How far north of the equator the camera's center is on the flat map,
  /// in Mercator meters.
  final double mercatorY;

  /// Whether the map is flat.
  bool get isFlat => mix <= 0;

  /// The direction from the middle of the globe to the place at flat scene
  /// position ([x], [z]): east, up and north of the camera's center.
  (double, double, double) direction(double x, double z) {
    final (east, up, north, _) = _direction(x, z);
    return (east, up, north);
  }

  /// [direction], and the cosine of the latitude there.
  (double, double, double, double) _direction(double x, double z) {
    final longitude = x / WebMercator.earthRadius;
    final e = math.exp((mercatorY + z) / WebMercator.earthRadius);
    final sinLat = (e - 1 / e) / (e + 1 / e), cosLat = 2 / (e + 1 / e);
    final toward = cosLat * math.cos(longitude);
    return (
      cosLat * math.sin(longitude),
      sinLat * sinLatitude + toward * cosLatitude,
      sinLat * cosLatitude - toward * sinLatitude,
      cosLat,
    );
  }

  /// Where the flat scene point ([x], [y], [z]) is on the sphere, whatever
  /// [mix] is.
  (double, double, double) onSphere(double x, double y, double z) {
    final (east, up, north, cosLat) = _direction(x, z);
    // Heights are stretched like the flat map at their latitude; on the
    // globe they are as large as everything else.
    final r = radius + y * cosLat * radius / WebMercator.earthRadius;
    return (r * east, r * up - radius, r * north);
  }

  /// Where the flat scene point ([x], [y], [z]) is drawn.
  (double, double, double) bend(double x, double y, double z) {
    if (isFlat) return (x, y, z);
    final (sx, sy, sz) = onSphere(x, y, z);
    if (mix >= 1) return (sx, sy, sz);
    return (x + (sx - x) * mix, y + (sy - y) * mix, z + (sz - z) * mix);
  }

  /// Whether the ground at flat scene position ([x], [z]) is turned away
  /// from an eye at ([eyeX], [eyeY], [eyeZ]): on the far side of the globe.
  /// Always false while the map is not yet round enough to have one.
  bool isHidden(double x, double z, double eyeX, double eyeY, double eyeZ) {
    if (mix < 0.7) return false;
    // Half a turn away the flat map repeats; the globe does not.
    if (x.abs() > math.pi * WebMercator.earthRadius) return true;
    final (east, up, north) = direction(x, z);
    final px = radius * east, py = radius * up - radius, pz = radius * north;
    return east * (eyeX - px) + up * (eyeY - py) + north * (eyeZ - pz) <= 0;
  }

  /// The flat scene position of the place on the sphere in direction
  /// ([east], [up], [north]) from its middle.
  ({double x, double z}) flatten(double east, double up, double north) {
    final sinLat = (up * sinLatitude + north * cosLatitude).clamp(
      -0.9999999,
      0.9999999,
    );
    final toward = up * cosLatitude - north * sinLatitude;
    final longitude = math.atan2(east, toward);
    final y =
        WebMercator.earthRadius * 0.5 * math.log((1 + sinLat) / (1 - sinLat));
    return (x: longitude * WebMercator.earthRadius, z: y - mercatorY);
  }

  /// Where the ray from ([eyeX], [eyeY], [eyeZ]) along ([dx], [dy], [dz])
  /// first meets the sphere, as a flat scene position; null when it misses.
  ({double x, double z})? hit(
    double eyeX,
    double eyeY,
    double eyeZ,
    double dx,
    double dy,
    double dz,
  ) {
    // The sphere's middle is straight below the camera's center.
    final ox = eyeX, oy = eyeY + radius, oz = eyeZ;
    final a = dx * dx + dy * dy + dz * dz;
    final b = 2 * (ox * dx + oy * dy + oz * dz);
    final c = ox * ox + oy * oy + oz * oz - radius * radius;
    final discriminant = b * b - 4 * a * c;
    if (discriminant < 0) return null;
    final t = (-b - math.sqrt(discriminant)) / (2 * a);
    if (t <= 0) return null;
    return flatten(
      (ox + dx * t) / radius,
      (oy + dy * t) / radius,
      (oz + dz * t) / radius,
    );
  }

  /// How far around the globe the ground can be seen from [height] above
  /// it, as an angle from the point under the eye, in radians.
  double horizonAngle(double height) =>
      math.acos((radius / (radius + math.max(height, 0))).clamp(-1.0, 1.0));
}
