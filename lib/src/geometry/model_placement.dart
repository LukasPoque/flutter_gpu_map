import 'dart:math' as math;

import 'package:vector_math/vector_math_64.dart' as v64;

import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';

/// Where a 3D model stands in one view of the map, and how it is turned
/// and sized: the transform from the model's own coordinates to the scene.
///
/// The model's coordinates are those of glTF: meters, `+y` up, the front of
/// the model at `+z` and its left at `+x`. That is a right-handed space and
/// the scene of the map is not, so the transform mirrors.
class ModelPlacement {
  ModelPlacement._({
    required this.matrix,
    required this.x,
    required this.y,
    required this.z,
    required this.unitsPerMeter,
    required v64.Matrix3? unbend,
    required double drawnX,
    required double drawnY,
    required double drawnZ,
  }) : _unbend = unbend,
       _bx = drawnX,
       _by = drawnY,
       _bz = drawnZ;

  /// From the model's coordinates to the scene, as it is drawn: on the
  /// globe too.
  final v64.Matrix4 matrix;

  /// Where the origin of the model is on the flat map, in scene units.
  final double x, y, z;

  /// Scene units per meter of the model, with its scale and the size it
  /// is kept at on the screen.
  final double unitsPerMeter;

  // While the map is (partly) a globe: the inverse of the bend around the
  // origin, and where the origin is drawn.
  final v64.Matrix3? _unbend;
  final double _bx, _by, _bz;

  /// Where the origin of the model is drawn, in scene units.
  (double, double, double) get drawnOrigin => (_bx, _by, _bz);

  /// The place on the flat map that the drawn scene point ([px], [py],
  /// [pz]) of the model stands for. The same point on the flat map.
  (double, double, double) flatOf(double px, double py, double pz) {
    final unbend = _unbend;
    if (unbend == null) return (px, py, pz);
    final d = unbend.transformed(v64.Vector3(px - _bx, py - _by, pz - _bz));
    return (x + d.x, y + d.y, z + d.z);
  }
}

/// The turn of a model: [heading] degrees clockwise from north, its front
/// raised by [pitch] degrees and leaning [roll] degrees to its right, from
/// the model's coordinates (front at `+z`, left at `+x`) to the scene (`x`
/// east, `y` up, `z` north).
v64.Matrix3 modelOrientation({
  double heading = 0,
  double pitch = 0,
  double roll = 0,
}) {
  const radians = math.pi / 180;
  // The front faces north (+z); mirrored, the right side is east. Then, in
  // the model's own axes: the roll about its front, the pitch about its
  // right side, the heading about the vertical.
  return v64.Matrix3.rotationY(heading * radians)
    ..multiply(v64.Matrix3.rotationX(-pitch * radians))
    ..multiply(v64.Matrix3.rotationZ(-roll * radians))
    ..multiply(v64.Matrix3.identity()..setEntry(0, 0, -1));
}

/// Where a model stands in [viewport]: the origin of the model at
/// [position], [altitude] meters above the ground (or above sea level with
/// [aboveSea]), turned as [modelOrientation] says, [scale] times its size.
///
/// [size] is the longest side of the model's box in meters: with
/// [minPixelSize], a model smaller than that on the screen is drawn
/// larger. [exaggeration] is that of the terrain: heights are drawn that
/// many times taller, the model keeps its shape.
///
/// On the globe the model is bent with the map around its origin: moved
/// to where its place is drawn and turned to the local up. Returns null
/// when the place is on the far side of the globe, or on the flat map
/// further from the eye than the map is drawn
/// ([MapViewport.farDistance]): toward the horizon the map ends there.
ModelPlacement? placeModel(
  MapViewport viewport, {
  required LatLng position,
  double altitude = 0,
  bool aboveSea = false,
  double heading = 0,
  double pitch = 0,
  double roll = 0,
  double scale = 1,
  double? minPixelSize,
  double size = 0,
  double exaggeration = 1,
}) {
  final s = viewport.latLngToScene(position);
  // The map ends short of the poles; so does its stretch.
  final unitsPerMeter =
      1 /
      WebMercator.metersPerUnit(
        position.latitude.clamp(
          -WebMercator.maxLatitude,
          WebMercator.maxLatitude,
        ),
      );
  final ground = aboveSea ? 0.0 : viewport.sceneHeightAt(s.x, s.z);
  final y = ground + altitude * exaggeration * unitsPerMeter;
  final globe = viewport.globe;

  double bx = s.x, by = y, bz = s.z;
  v64.Matrix3? bend;
  if (!globe.isFlat) {
    if (globe.isHidden(s.x, s.z, viewport.eyeX, viewport.eyeY, viewport.eyeZ)) {
      return null;
    }
    (bx, by, bz) = globe.bend(s.x, y, s.z);
    bend = _bendAround(viewport, s.x, y, s.z);
  } else if (viewport.distanceTo(bx, by, bz) > viewport.farDistance) {
    return null;
  }

  var units = unitsPerMeter * scale;
  final least = minPixelSize ?? 0;
  if (least > 0 && size > 0) {
    final depth = viewport.depthOf(bx, by, bz);
    if (depth > 0) {
      // How large the bend draws things here, in all three directions.
      final stretch = bend == null
          ? 1.0
          : math.pow(bend.determinant().abs(), 1 / 3).toDouble();
      final unitsPerPixel = depth * viewport.unitsPerPixel / viewport.distance;
      final pixels = size * units * stretch / unitsPerPixel;
      if (pixels < least) units *= least / pixels;
    }
  }

  final linear = modelOrientation(heading: heading, pitch: pitch, roll: roll)
    ..scale(units);
  if (bend != null) linear.setFrom(bend.multiplied(linear));
  final matrix = v64.Matrix4.identity()
    ..setRotation(linear)
    ..setTranslationRaw(bx, by, bz);
  v64.Matrix3? unbend;
  if (bend != null) {
    unbend = v64.Matrix3.copy(bend);
    if (unbend.invert() == 0) unbend = null;
  }
  return ModelPlacement._(
    matrix: matrix,
    x: s.x,
    y: y,
    z: s.z,
    unitsPerMeter: units,
    unbend: unbend,
    drawnX: bx,
    drawnY: by,
    drawnZ: bz,
  );
}

/// How the globe's bend moves the flat scene around ([x], [y], [z]): its
/// derivative, found with central differences.
v64.Matrix3 _bendAround(MapViewport viewport, double x, double y, double z) {
  final globe = viewport.globe;
  const step = 10.0;
  v64.Vector3 along(double dx, double dy, double dz) {
    final (ax, ay, az) = globe.bend(x + dx, y + dy, z + dz);
    final (bx, by, bz) = globe.bend(x - dx, y - dy, z - dz);
    return v64.Vector3(ax - bx, ay - by, az - bz)..scale(1 / (2 * step));
  }

  return v64.Matrix3.columns(
    along(step, 0, 0),
    along(0, step, 0),
    along(0, 0, step),
  );
}
