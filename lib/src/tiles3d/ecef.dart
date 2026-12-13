import 'dart:math' as math;
import 'dart:typed_data';

/// WGS 84 ellipsoid constants and conversions between geodetic coordinates
/// and Earth-centered, Earth-fixed (ECEF) meters, the coordinate system of
/// 3D Tiles.
abstract final class Wgs84 {
  /// The semi-major axis in meters.
  static const double a = 6378137.0;

  /// The flattening.
  static const double f = 1 / 298.257223563;

  /// The first eccentricity squared.
  static const double e2 = f * (2 - f);

  /// The semi-minor axis in meters.
  static const double b = a * (1 - f);

  /// ECEF coordinates of a point at [latitude] and [longitude] (radians)
  /// and [height] meters above the ellipsoid.
  static (double x, double y, double z) toEcef(
    double latitude,
    double longitude,
    double height,
  ) {
    final sinLat = math.sin(latitude), cosLat = math.cos(latitude);
    final n = a / math.sqrt(1 - e2 * sinLat * sinLat);
    return (
      (n + height) * cosLat * math.cos(longitude),
      (n + height) * cosLat * math.sin(longitude),
      (n * (1 - e2) + height) * sinLat,
    );
  }

  /// Latitude and longitude in radians and height in meters of the ECEF
  /// point ([x], [y], [z]).
  static (double latitude, double longitude, double height) toGeodetic(
    double x,
    double y,
    double z,
  ) {
    final longitude = math.atan2(y, x);
    final p = math.sqrt(x * x + y * y);
    if (p < 1e-9) {
      // On the polar axis.
      return (z >= 0 ? math.pi / 2 : -math.pi / 2, longitude, z.abs() - b);
    }
    // Bowring's method: one pass is accurate to well under a millimeter
    // near the surface; a second covers high altitudes.
    final ep2 = (a * a - b * b) / (b * b);
    var theta = math.atan2(z * a, p * b);
    var latitude = 0.0;
    for (var i = 0; i < 2; i++) {
      final s = math.sin(theta), c = math.cos(theta);
      latitude = math.atan2(z + ep2 * b * s * s * s, p - e2 * a * c * c * c);
      theta = math.atan2(b * math.sin(latitude), a * math.cos(latitude));
    }
    final sinLat = math.sin(latitude);
    final n = a / math.sqrt(1 - e2 * sinLat * sinLat);
    final cosLat = math.cos(latitude);
    final height = cosLat.abs() > 1e-6
        ? p / cosLat - n
        : z.abs() / sinLat.abs() - n * (1 - e2);
    return (latitude, longitude, height);
  }
}

/// Minimal double-precision 4x4 matrices, column-major like glTF and 3D
/// Tiles. ECEF coordinates are millions of meters, far beyond what 32-bit
/// matrices hold exactly, so tile transforms are composed here and only the
/// final, camera-relative result is handed to the renderer.
abstract final class Mat4d {
  /// The matrix that takes local coordinates at a place on the globe (x
  /// east, y north, z up, in meters) to ECEF: [latitude] and [longitude] in
  /// radians, [height] in meters. The local frame is first enlarged by
  /// [scale] and turned clockwise by [heading] radians.
  static Float64List eastNorthUp(
    double latitude,
    double longitude,
    double height, {
    double heading = 0,
    double scale = 1,
  }) {
    final (x, y, z) = Wgs84.toEcef(latitude, longitude, height);
    final sinLat = math.sin(latitude), cosLat = math.cos(latitude);
    final sinLon = math.sin(longitude), cosLon = math.cos(longitude);
    final east = [-sinLon, cosLon, 0.0];
    final north = [-sinLat * cosLon, -sinLat * sinLon, cosLat];
    final up = [cosLat * cosLon, cosLat * sinLon, sinLat];
    // Turning clockwise takes local x toward the south and y toward the east.
    final c = math.cos(heading) * scale, s = math.sin(heading) * scale;
    return Float64List(16)
      ..[0] = east[0] * c - north[0] * s
      ..[1] = east[1] * c - north[1] * s
      ..[2] = east[2] * c - north[2] * s
      ..[4] = east[0] * s + north[0] * c
      ..[5] = east[1] * s + north[1] * c
      ..[6] = east[2] * s + north[2] * c
      ..[8] = up[0] * scale
      ..[9] = up[1] * scale
      ..[10] = up[2] * scale
      ..[12] = x
      ..[13] = y
      ..[14] = z
      ..[15] = 1;
  }

  /// The identity matrix.
  static Float64List identity() => Float64List(16)
    ..[0] = 1
    ..[5] = 1
    ..[10] = 1
    ..[15] = 1;

  /// [values] as a matrix; identity when null or malformed.
  static Float64List fromList(List<Object?>? values) {
    if (values == null || values.length != 16) return identity();
    final m = Float64List(16);
    for (var i = 0; i < 16; i++) {
      m[i] = (values[i] as num).toDouble();
    }
    return m;
  }

  /// `a * b`.
  static Float64List multiply(Float64List a, Float64List b) {
    final m = Float64List(16);
    for (var column = 0; column < 4; column++) {
      for (var row = 0; row < 4; row++) {
        var sum = 0.0;
        for (var k = 0; k < 4; k++) {
          sum += a[k * 4 + row] * b[column * 4 + k];
        }
        m[column * 4 + row] = sum;
      }
    }
    return m;
  }

  /// A translation by ([x], [y], [z]).
  static Float64List translation(double x, double y, double z) => identity()
    ..[12] = x
    ..[13] = y
    ..[14] = z;

  /// The point ([x], [y], [z]) transformed by [m].
  static (double, double, double) transformPoint(
    Float64List m,
    double x,
    double y,
    double z,
  ) => (
    m[0] * x + m[4] * y + m[8] * z + m[12],
    m[1] * x + m[5] * y + m[9] * z + m[13],
    m[2] * x + m[6] * y + m[10] * z + m[14],
  );

  /// The direction ([x], [y], [z]) transformed by [m], ignoring translation.
  static (double, double, double) transformVector(
    Float64List m,
    double x,
    double y,
    double z,
  ) => (
    m[0] * x + m[4] * y + m[8] * z,
    m[1] * x + m[5] * y + m[9] * z,
    m[2] * x + m[6] * y + m[10] * z,
  );

  /// The largest factor by which [m] stretches a direction along its axes.
  static double maxScale(Float64List m) {
    double length(int c) =>
        math.sqrt(m[c] * m[c] + m[c + 1] * m[c + 1] + m[c + 2] * m[c + 2]);
    return math.max(length(0), math.max(length(4), length(8)));
  }
}
