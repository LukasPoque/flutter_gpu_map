import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/lat_lng.dart';

/// For every point of the line [points] how far along it the point is,
/// from 0 at the first to 1 at the last, measured on the ground: by the
/// great-circle distances between neighbors. Null for a line without
/// length.
Float64List? lineProgressOf(List<LatLng> points) {
  if (points.length < 2) return null;
  final out = Float64List(points.length);
  var total = 0.0;
  for (var i = 1; i < points.length; i++) {
    total += points[i - 1].distanceTo(points[i]);
    out[i] = total;
  }
  if (!(total > 0)) return null;
  for (var i = 1; i < out.length; i++) {
    out[i] /= total;
  }
  out[out.length - 1] = 1;
  return out;
}

/// The longest step between two points of a line that follows great
/// circles, in degrees of arc: short enough that the straight pieces
/// between them on the flat map stay within some 30 meters of the true
/// way, even far north.
const double greatCircleStep = 0.25;

/// The line through [points] that follows the shortest way on the globe
/// from each point to the next (a great circle), as points no more than
/// [greatCircleStep] apart, and where each of [points] is among them.
///
/// Longitudes run on past ±180 where the way crosses the antimeridian, so
/// that the line has no jump: from Tokyo to San Francisco they go from
/// 140 to 238. Two points on opposite sides of the Earth have no shortest
/// way; between them the line stays straight.
({List<LatLng> points, List<int> original}) greatCircleLine(
  List<LatLng> points,
) {
  if (points.isEmpty) return (points: const [], original: const []);
  const radians = math.pi / 180;
  final out = <LatLng>[points.first];
  final original = <int>[0];
  // The longitude of [lng] as near to the last one as a whole turn allows.
  double near(double lng) {
    final last = out.last.longitude;
    return lng + 360 * ((last - lng) / 360).roundToDouble();
  }

  for (var i = 1; i < points.length; i++) {
    final from = out.last, to = points[i];
    final lat0 = from.latitude * radians, lng0 = from.longitude * radians;
    final lat1 = to.latitude * radians, lng1 = to.longitude * radians;
    final ax = math.cos(lat0) * math.cos(lng0);
    final ay = math.cos(lat0) * math.sin(lng0);
    final az = math.sin(lat0);
    final bx = math.cos(lat1) * math.cos(lng1);
    final by = math.cos(lat1) * math.sin(lng1);
    final bz = math.sin(lat1);
    final cx = ay * bz - az * by,
        cy = az * bx - ax * bz,
        cz = ax * by - ay * bx;
    final angle = math.atan2(
      math.sqrt(cx * cx + cy * cy + cz * cz),
      ax * bx + ay * by + az * bz,
    );
    final steps = angle < 1e-12 || angle > math.pi - 1e-9
        ? 1
        : math.max(1, (angle / radians / greatCircleStep).ceil());
    final sine = math.sin(angle);
    for (var k = 1; k < steps; k++) {
      final t = k / steps;
      final u = math.sin((1 - t) * angle) / sine,
          v = math.sin(t * angle) / sine;
      final x = u * ax + v * bx, y = u * ay + v * by, z = u * az + v * bz;
      out.add(
        LatLng(
          math.asin(z.clamp(-1.0, 1.0)) / radians,
          near(math.atan2(y, x) / radians),
        ),
      );
    }
    out.add(LatLng(to.latitude, near(to.longitude)));
    original.add(out.length - 1);
  }
  return (points: out, original: original);
}
