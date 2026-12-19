import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:vector_math/vector_math.dart' show Matrix4;

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import 'map_camera.dart';
import 'map_globe.dart';

/// A tile to draw, possibly in a repeated copy of the world.
class CoveredTile {
  /// Creates a covered tile.
  const CoveredTile(this.id, this.wrap, this.distance);

  /// The tile's address inside the world.
  final TileId id;

  /// Which copy of the world the tile is drawn in: 0 is the one the camera
  /// center lies in, -1 the copy to its west, 1 the copy to its east.
  final int wrap;

  /// Distance from the camera to the tile in scene units, for prioritizing.
  final double distance;

  @override
  bool operator ==(Object other) =>
      other is CoveredTile && other.id == id && other.wrap == wrap;

  @override
  int get hashCode => Object.hash(id, wrap);

  @override
  String toString() => wrap == 0 ? '$id' : '$id@$wrap';
}

/// What a [MapViewport] needs to know about the heights of the ground, in
/// scene units (Mercator meters).
abstract interface class ViewportTerrain {
  /// The height of the ground the camera looks at.
  double get centerElevation;

  /// The lowest ground in view, at most 0.
  double get minHeight;

  /// The highest ground in view, at least 0.
  double get maxHeight;

  /// The height of the ground at a point in normalized Mercator.
  double sceneHeightAt(double mercatorX, double mercatorY);
}

/// A ground whose heights change while the map is drawn, as the surface of
/// a 3D model does while it streams in.
abstract interface class ChangingGround {
  /// Another number whenever heights of the ground may have changed.
  int get groundChange;
}

/// A ground the camera of a map can stand on: terrain, or a 3D model of the
/// world.
abstract interface class MapGroundSurface implements ViewportTerrain {
  /// Moves [centerElevation] toward the ground under the middle of the view
  /// ([centerX], [centerY] in normalized Mercator). Called before every
  /// frame. Returns whether the height is still moving.
  bool advance(double deltaSeconds, double centerX, double centerY);
}

/// The geometry of one camera pose over one widget size: converts between
/// screen, map and scene coordinates and decides which tiles are in view.
///
/// **Scene space** is what the renderer draws in: Mercator meters relative to
/// the camera's center point, `+x` east, `+y` up, `+z` north. Keeping the
/// center at the origin keeps coordinates small enough for 32-bit floats at
/// any zoom.
class MapViewport {
  /// Creates the viewport of [camera] over a widget of [size] logical pixels.
  /// On a map with terrain, [terrain] supplies the heights of the ground.
  ///
  /// With [MapProjection.globe] (the default) the map is a globe when
  /// zoomed out; see [globe]. [hazeStart] and [hazeEnd] say where a view
  /// that reaches the horizon fades and ends ([fadeDistance],
  /// [horizonDistance]), as multiples of [distance].
  ///
  /// [padding] is the part of the widget that the app covers (a sheet, a
  /// panel): the camera center is drawn in the middle of what is left
  /// ([centerOnScreen]) instead of in the middle of the widget.
  MapViewport(
    this.camera,
    this.size, {
    this.terrain,
    MapProjection projection = MapProjection.globe,
    this.hazeStart = 5,
    this.hazeEnd = 9,
    this.padding = EdgeInsets.zero,
  }) : centerElevation = terrain?.centerElevation ?? 0,
       globe = MapGlobe.of(camera, projection),
       centerOnScreen = _middleOf(size, padding) {
    final c = WebMercator.project(camera.center.wrapped);
    centerX = c.x;
    centerY = c.y;
    unitsPerPixel = WebMercator.unitsPerPixel(camera.zoom);
    final height = math.max(size.height, 1.0);
    // Distance at which one scene unit at the center spans 1/unitsPerPixel
    // logical pixels.
    _distancePixels = height / 2 / math.tan(fieldOfView / 2);
    distance = _distancePixels * unitsPerPixel;
    _cx = centerOnScreen.dx;
    _cy = centerOnScreen.dy;
    // The edges of the picture, as tangents of their angle from the line of
    // sight: the same on both sides when the center is in the middle.
    _tanLeft = -_cx / _distancePixels;
    _tanRight = (size.width - _cx) / _distancePixels;
    _tanUp = _cy / _distancePixels;
    _tanDown = -(size.height - _cy) / _distancePixels;

    final b = camera.bearing * math.pi / 180;
    final p = camera.pitch.clamp(0.0, 89.0) * math.pi / 180;
    final sinB = math.sin(b), cosB = math.cos(b);
    final sinP = math.sin(p), cosP = math.cos(p);
    // Ground-plane forward (the bearing direction) and right.
    _fx = sinB;
    _fz = cosB;
    rightX = cosB;
    rightZ = -sinB;
    eyeX = -_fx * distance * sinP;
    eyeY = centerElevation + distance * cosP;
    eyeZ = -_fz * distance * sinP;
    viewX = _fx * sinP;
    viewY = -cosP;
    viewZ = _fz * sinP;
    upX = _fx * cosP;
    upY = sinP;
    upZ = _fz * cosP;
  }

  /// The vertical field of view in radians (about 36.9°, as in MapLibre).
  static const double fieldOfView = 0.6435011087932844;

  // The middle of what [padding] leaves free, kept on the widget when the
  // padding is wider than it.
  static Offset _middleOf(Size size, EdgeInsets padding) => Offset(
    (padding.left + (size.width - padding.horizontal) / 2).clamp(
      0.0,
      size.width,
    ),
    (padding.top + (size.height - padding.vertical) / 2).clamp(
      0.0,
      size.height,
    ),
  );

  /// The part of the widget that the app covers, in logical pixels.
  final EdgeInsets padding;

  /// Where the camera center is drawn: the middle of the widget, or of
  /// what [padding] leaves free.
  final Offset centerOnScreen;

  late final double _cx, _cy;
  late final double _tanLeft, _tanRight, _tanUp, _tanDown;

  /// The edges of the picture as tangents of their angles from the line of
  /// sight, along the camera's right and up directions: left and down are
  /// negative. Symmetric without [padding].
  ({double left, double right, double down, double up}) get frustum =>
      (left: _tanLeft, right: _tanRight, down: _tanDown, up: _tanUp);

  /// The camera pose.
  final MapCamera camera;

  /// The widget size in logical pixels.
  final Size size;

  /// The heights of the ground, or null on a flat map.
  final ViewportTerrain? terrain;

  /// How the map is bent onto a globe in this view; flat when zoomed in.
  /// Scene positions stay those of the flat map everywhere in this class:
  /// [sceneToScreen] and [screenToScene] do the bending, and anything drawn
  /// with a material of its own has to do it too (see [MapGlobe.bend]).
  final MapGlobe globe;

  /// The height of the point the camera looks at and turns around, in scene
  /// units: the terrain under the camera center, 0 on a flat map.
  final double centerElevation;

  /// The camera center in normalized Mercator.
  late final double centerX, centerY;

  /// Scene units per logical pixel at the center of the view.
  late final double unitsPerPixel;

  /// Distance from the eye to the center point, in scene units.
  late final double distance;
  late final double _distancePixels;
  late final double _fx, _fz;

  /// The eye position in scene space.
  late final double eyeX, eyeY, eyeZ;

  /// The unit view direction in scene space.
  late final double viewX, viewY, viewZ;

  /// The camera's unit up vector in scene space.
  late final double upX, upY, upZ;

  /// The camera's unit right vector in scene space (always horizontal).
  late final double rightX, rightZ;

  /// How far the map is drawn, in scene units from the eye: to the ground
  /// at the top edge of the screen, but no further than [horizonDistance].
  late final double farDistance = () {
    final flat = _flatFarDistance;
    if (globe.isFlat) return flat;
    // The whole near side of the globe: nothing of it lies beyond the
    // plane through its middle.
    final round = distance + globe.radius;
    return round > flat ? flat + (round - flat) * globe.mix : flat;
  }();

  double get _flatFarDistance {
    // The corner of the picture that meets level ground furthest away. With
    // padding the camera center is not in the middle of the widget, and a
    // bottom corner can lie further than the top edge.
    var toTop = 0.0;
    for (final corner in [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ]) {
      final xc = (corner.dx - _cx) / _distancePixels;
      final yc = -(corner.dy - _cy) / _distancePixels;
      final dx = viewX + rightX * xc + upX * yc;
      final dy = viewY + upY * yc;
      final dz = viewZ + rightZ * xc + upZ * yc;
      final length = math.sqrt(dx * dx + dy * dy + dz * dz);
      // Within a hundredth of a radian of the horizon, or above it.
      if (dy >= -0.01 * length) return horizonDistance;
      final reach = (centerElevation - eyeY) / dy * length;
      if (reach > toTop) toTop = reach;
    }
    if (terrain != null && globe.isFlat) {
      // Ground that lies lower than the ground in the middle of the view is
      // met further along the line of sight: from a summit, the valley
      // behind it. Look where the upper part of the screen ends on the
      // ground. (Ground of unknown height counts as sea level, which is
      // far: the map then asks for it and finds out.)
      for (final v in const [0.0, 0.12, 0.25]) {
        for (final u in const [0.0, 0.25, 0.5, 0.75, 1.0]) {
          final ground = screenToScene(Offset(size.width * u, size.height * v));
          if (ground == null) return horizonDistance;
          // Level ground and ground above it end the view where they
          // always did.
          if (ground.y > centerElevation - unitsPerPixel) continue;
          final reach = distanceTo(ground.x, ground.y, ground.z);
          if (reach > toTop) toTop = reach;
        }
      }
    }
    return math.min(toTop * 1.05 + distance * 0.1, horizonDistance);
  }

  /// How far the line of sight is above the ground at the eye and just in
  /// front of it, in scene units; negative when the eye is in the ground.
  /// Infinite on a map without terrain, and on the globe.
  double get eyeClearance {
    if (terrain == null || !globe.isFlat) return double.infinity;
    var least = double.infinity;
    // At the eye, and where the picture begins: the near plane lies a
    // fiftieth of the way to the center, with its corners a little lower.
    for (final t in const [0.0, 0.05, 0.1]) {
      final along = distance * t;
      final above =
          eyeY +
          viewY * along -
          sceneHeightAt(eyeX + viewX * along, eyeZ + viewZ * along);
      if (above < least) least = above;
    }
    return least;
  }

  /// Where the map starts to fade toward the horizon and where it ends,
  /// as multiples of [distance]: the haze of the map's sky.
  final double hazeStart, hazeEnd;

  /// The distance from the eye at which a steeply tilted view ends. The map
  /// fades out between [fadeDistance] and here.
  double get horizonDistance => distance * hazeEnd;

  /// The distance from the eye at which the map starts to fade into the
  /// horizon.
  double get fadeDistance => distance * hazeStart;

  /// Whether a sphere in scene space can be seen.
  bool isSphereVisible(double x, double y, double z, double radius) {
    final vx = x - eyeX, vy = y - eyeY, vz = z - eyeZ;
    final depth = vx * viewX + vy * viewY + vz * viewZ;
    if (depth < -radius) return false;
    // How far the center lies outside each edge plane of the view.
    double outside(double offset, double tangent) =>
        (offset - tangent * depth) / math.sqrt(1 + tangent * tangent);
    final across = vx * rightX + vz * rightZ;
    if (outside(across, _tanRight) > radius) return false;
    if (-outside(across, _tanLeft) > radius) return false;
    final along = vx * upX + vy * upY + vz * upZ;
    if (outside(along, _tanUp) > radius) return false;
    if (-outside(along, _tanDown) > radius) return false;
    return true;
  }

  /// The distance of scene point ([x], [y], [z]) from the eye.
  double distanceTo(double x, double y, double z) {
    final vx = x - eyeX, vy = y - eyeY, vz = z - eyeZ;
    return math.sqrt(vx * vx + vy * vy + vz * vz);
  }

  /// The distance of scene point ([x], [y], [z]) along the view direction.
  double depthOf(double x, double y, double z) =>
      (x - eyeX) * viewX + (y - eyeY) * viewY + (z - eyeZ) * viewZ;

  /// The height of the ground at scene position ([x], [z]), in scene units.
  /// 0 on a flat map.
  double sceneHeightAt(double x, double z) =>
      terrain?.sceneHeightAt(
        centerX + x / WebMercator.worldSize,
        centerY - z / WebMercator.worldSize,
      ) ??
      0;

  /// Whether terrain between the eye and scene point ([x], [y], [z]) hides
  /// the point. Always false on a flat map.
  bool isHiddenByTerrain(double x, double y, double z) {
    if (terrain == null) return false;
    // A point on the ground must not count as hidden by its own slope.
    final slack = unitsPerPixel * 6;
    const steps = 16;
    for (var i = 1; i < steps; i++) {
      final t = i / steps;
      final ground = sceneHeightAt(
        eyeX + (x - eyeX) * t,
        eyeZ + (z - eyeZ) * t,
      );
      if (ground > eyeY + (y - eyeY) * t + slack) return true;
    }
    return false;
  }

  /// The scene-space ground position under screen point [point], or null if
  /// the point is above the horizon.
  ///
  /// On a map with terrain this is where the ray through the pixel meets the
  /// terrain. Pass [planeY] to intersect the horizontal plane at that height
  /// instead.
  ({double x, double y, double z})? screenToScene(
    Offset point, {
    double? planeY,
  }) {
    final xc = (point.dx - _cx) / _distancePixels;
    final yc = -(point.dy - _cy) / _distancePixels;
    final dx = viewX + rightX * xc + upX * yc;
    final dy = viewY + upY * yc;
    final dz = viewZ + rightZ * xc + upZ * yc;
    if (!globe.isFlat) return _globeHit(point, dx, dy, dz);
    if (dy >= -1e-6) return null;
    var y = planeY ?? centerElevation;
    var t = (y - eyeY) / dy;
    if (planeY == null && terrain != null) {
      // Slide along the ray until the plane it is cut with is at the height
      // of the ground it hits. A few steps settle it on any walkable slope.
      for (var i = 0; i < 6; i++) {
        final ground = sceneHeightAt(eyeX + dx * t, eyeZ + dz * t);
        if ((ground - y).abs() < 0.01) break;
        y = ground;
        t = (y - eyeY) / dy;
      }
    }
    if (t <= 0) return null;
    return (x: eyeX + dx * t, y: y, z: eyeZ + dz * t);
  }

  /// The ray from the eye through screen point [point], in scene space:
  /// where it starts and the direction it goes, of no particular length.
  /// It is the line of sight on the flat map only (see [globe]).
  ({double x, double y, double z, double dx, double dy, double dz}) rayThrough(
    Offset point,
  ) {
    final xc = (point.dx - _cx) / _distancePixels;
    final yc = -(point.dy - _cy) / _distancePixels;
    return (
      x: eyeX,
      y: eyeY,
      z: eyeZ,
      dx: viewX + rightX * xc + upX * yc,
      dy: viewY + upY * yc,
      dz: viewZ + rightZ * xc + upZ * yc,
    );
  }

  /// The place of the scene position ([x], [z]) on the map.
  LatLng sceneToLatLng(double x, double z) => WebMercator.unproject(
    centerX + x / WebMercator.worldSize,
    centerY - z / WebMercator.worldSize,
  );

  /// The flat scene position under screen point [point] on a map that is
  /// (partly) a globe; ([dx], [dy], [dz]) is the ray through the point.
  ({double x, double y, double z})? _globeHit(
    Offset point,
    double dx,
    double dy,
    double dz,
  ) {
    final sphere = globe.hit(eyeX, eyeY, eyeZ, dx, dy, dz);
    if (globe.mix >= 1) {
      return sphere == null ? null : (x: sphere.x, y: 0, z: sphere.z);
    }
    // Between flat and round the ground is neither a plane nor a sphere:
    // start where the ray meets one of them and walk to the place that is
    // drawn under the point.
    double mx, mz;
    if (dy < -1e-6) {
      final t = -eyeY / dy;
      mx = eyeX + dx * t;
      mz = eyeZ + dz * t;
    } else if (sphere != null) {
      mx = sphere.x;
      mz = sphere.z;
    } else {
      return null;
    }
    final step = unitsPerPixel * 2;
    for (var i = 0; i < 12; i++) {
      final at = _drawn(mx, 0, mz);
      final east = _drawn(mx + step, 0, mz), north = _drawn(mx, 0, mz + step);
      if (at == null || east == null || north == null) break;
      final fx = at.dx - point.dx, fy = at.dy - point.dy;
      if (fx * fx + fy * fy < 0.04) break;
      // How the point on screen moves with the place on the map.
      final a = (east.dx - at.dx) / step, b = (north.dx - at.dx) / step;
      final c = (east.dy - at.dy) / step, d = (north.dy - at.dy) / step;
      final det = a * d - b * c;
      if (det.abs() < 1e-18) break;
      mx -= (d * fx - b * fy) / det;
      mz -= (a * fy - c * fx) / det;
      if (!mx.isFinite || !mz.isFinite) return null;
    }
    return (x: mx, y: 0, z: mz);
  }

  /// Where the flat scene point ([x], [y], [z]) is drawn on screen: bent
  /// onto the globe first. Null behind the camera.
  Offset? _drawn(double x, double y, double z) {
    final (bx, by, bz) = globe.bend(x, y, z);
    final vx = bx - eyeX, vy = by - eyeY, vz = bz - eyeZ;
    final depth = vx * viewX + vy * viewY + vz * viewZ;
    if (depth <= 1e-9) return null;
    final xc = (vx * rightX + vz * rightZ) / depth;
    final yc = (vx * upX + vy * upY + vz * upZ) / depth;
    return Offset(_cx + xc * _distancePixels, _cy - yc * _distancePixels);
  }

  /// The screen position of scene point ([x], [y], [z]), or null if it is
  /// behind the camera or on the far side of the globe.
  Offset? sceneToScreen(double x, double y, double z) {
    if (!globe.isFlat) {
      if (globe.isHidden(x, z, eyeX, eyeY, eyeZ)) return null;
      return _drawn(x, y, z);
    }
    final vx = x - eyeX, vy = y - eyeY, vz = z - eyeZ;
    final depth = vx * viewX + vy * viewY + vz * viewZ;
    if (depth <= 1e-9) return null;
    final xc = (vx * rightX + vz * rightZ) / depth;
    final yc = (vx * upX + vy * upY + vz * upZ) / depth;
    return Offset(_cx + xc * _distancePixels, _cy - yc * _distancePixels);
  }

  /// The geographic coordinate under screen point [point], or null if the
  /// point is above the horizon.
  LatLng? screenToLatLng(Offset point) {
    final s = screenToScene(point);
    if (s == null) return null;
    return WebMercator.unproject(
      centerX + s.x / WebMercator.worldSize,
      centerY - s.z / WebMercator.worldSize,
    );
  }

  /// Scene-space ground position of [latLng], in the copy of the world
  /// nearest to the camera center.
  ({double x, double z}) latLngToScene(LatLng latLng) {
    final p = WebMercator.project(latLng.wrapped);
    var dx = p.x - centerX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    return (
      x: dx * WebMercator.worldSize,
      z: -(p.y - centerY) * WebMercator.worldSize,
    );
  }

  /// The scene transform that puts a model built in meters, with `+y` up,
  /// at [position]: [altitude] meters above the ground, turned [heading]
  /// degrees clockwise and enlarged [scale] times.
  ///
  /// Scene units are Mercator meters, which are shorter than ground meters
  /// away from the equator; the transform compensates for that, so a 10 m
  /// model is as tall as a 10 m building on the map. On a map with terrain
  /// the ground is the terrain at [position]. Set it on a node in every
  /// `MapLayerRenderer.frame`, because the scene's origin follows the
  /// camera.
  Matrix4 transformAt(
    LatLng position, {
    double altitude = 0,
    double heading = 0,
    double scale = 1,
  }) {
    final s = latLngToScene(position);
    final unitsPerMeter = 1 / WebMercator.metersPerUnit(position.latitude);
    final ground = sceneHeightAt(s.x, s.z);
    // Where that is drawn: on the globe when the map is one. The model
    // stays upright as on the flat map, which does not show at the zooms
    // where the map is round.
    final (x, y, z) = globe.bend(s.x, ground + altitude * unitsPerMeter, s.z);
    return Matrix4.translationValues(x, y, z)
      ..rotateY(heading * math.pi / 180)
      ..scaleByDouble(
        scale * unitsPerMeter,
        scale * unitsPerMeter,
        scale * unitsPerMeter,
        1,
      );
  }

  /// The screen position of [latLng] at [altitude] meters above the ground,
  /// or null if it is behind the camera.
  Offset? latLngToScreen(LatLng latLng, {double altitude = 0}) {
    final s = latLngToScene(latLng);
    final y =
        sceneHeightAt(s.x, s.z) +
        altitude / WebMercator.metersPerUnit(latLng.latitude);
    return sceneToScreen(s.x, y, s.z);
  }

  /// The geographic bounds of the visible ground (the horizon is cut off at
  /// [farDistance]).
  LatLngBounds get visibleBounds {
    if (!globe.isFlat) return _globeBounds();
    final corners = [
      Offset.zero,
      Offset(size.width, 0),
      Offset(size.width, size.height),
      Offset(0, size.height),
    ];
    final points = <LatLng>[];
    for (final corner in corners) {
      var s = screenToScene(corner);
      if (s == null || _groundDistance(s.x, s.z) > farDistance) {
        // Above the horizon or beyond the fade: clamp along the same ray
        // direction on the ground.
        final xc = (corner.dx - _cx) / _distancePixels;
        final dirX = _fx + rightX * xc, dirZ = _fz + rightZ * xc;
        final length = math.sqrt(dirX * dirX + dirZ * dirZ);
        s = (
          x: eyeX + dirX / length * farDistance,
          y: centerElevation,
          z: eyeZ + dirZ / length * farDistance,
        );
      }
      points.add(
        WebMercator.unproject(
          centerX + s.x / WebMercator.worldSize,
          (centerY - s.z / WebMercator.worldSize).clamp(0.0, 1.0),
        ),
      );
    }
    return LatLngBounds.fromPoints(points);
  }

  /// The ground under the screen rectangle [area], as scene positions
  /// ([x], [z]) going around it. Edges that reach above the horizon or
  /// beyond [farDistance] end where the map ends. Empty when nothing of
  /// the area shows ground.
  List<({double x, double z})> groundUnder(Rect area) {
    final points = <({double x, double z})>[];
    // The corners, and on the globe also the middles of the edges, which
    // bend.
    final steps = globe.isFlat ? 1 : 4;
    final ring = <Offset>[
      for (var i = 0; i < steps; i++)
        Offset.lerp(area.topLeft, area.topRight, i / steps)!,
      for (var i = 0; i < steps; i++)
        Offset.lerp(area.topRight, area.bottomRight, i / steps)!,
      for (var i = 0; i < steps; i++)
        Offset.lerp(area.bottomRight, area.bottomLeft, i / steps)!,
      for (var i = 0; i < steps; i++)
        Offset.lerp(area.bottomLeft, area.topLeft, i / steps)!,
    ];
    for (final point in ring) {
      var s = screenToScene(point);
      if (globe.isFlat &&
          (s == null || _groundDistance(s.x, s.z) > farDistance)) {
        // Above the horizon or beyond the fade: where the map ends along
        // the same direction.
        final xc = (point.dx - _cx) / _distancePixels;
        final dirX = _fx + rightX * xc, dirZ = _fz + rightZ * xc;
        final length = math.sqrt(dirX * dirX + dirZ * dirZ);
        s = (
          x: eyeX + dirX / length * farDistance,
          y: centerElevation,
          z: eyeZ + dirZ / length * farDistance,
        );
      }
      if (s != null) points.add((x: s.x, z: s.z));
    }
    return points.length < 3 ? const [] : points;
  }

  /// What of the globe is in view: the places under the edges of the
  /// screen, or, when the screen reaches past the globe, everything up to
  /// its horizon.
  LatLngBounds _globeBounds() {
    final points = <LatLng>[];
    var whole = true;
    for (var i = 0; i < 8; i++) {
      // The corners and the middles of the edges.
      final p = screenToLatLng(
        Offset(
          const [0.0, 0.5, 1.0, 1.0, 1.0, 0.5, 0.0, 0.0][i] * size.width,
          const [0.0, 0.0, 0.0, 0.5, 1.0, 1.0, 1.0, 0.5][i] * size.height,
        ),
      );
      if (p == null) {
        whole = false;
        break;
      }
      points.add(p);
    }
    if (whole) return LatLngBounds.fromPoints([...points, camera.center]);
    final height =
        math.sqrt(
          eyeX * eyeX +
              (eyeY + globe.radius) * (eyeY + globe.radius) +
              eyeZ * eyeZ,
        ) -
        globe.radius;
    final reach = globe.horizonAngle(height) * 180 / math.pi;
    final center = camera.center.wrapped;
    final wide = reach / math.max(globe.cosLatitude, 0.05);
    return LatLngBounds(
      southwest: LatLng(
        (center.latitude - reach).clamp(
          -WebMercator.maxLatitude,
          WebMercator.maxLatitude,
        ),
        wide >= 180 ? -180 : center.longitude - wide,
      ),
      northeast: LatLng(
        (center.latitude + reach).clamp(
          -WebMercator.maxLatitude,
          WebMercator.maxLatitude,
        ),
        wide >= 180 ? 180 : center.longitude + wide,
      ),
    );
  }

  double _groundDistance(double x, double z) {
    final dx = x - eyeX, dz = z - eyeZ, dy = eyeY - centerElevation;
    return math.sqrt(dx * dx + dz * dz + dy * dy);
  }

  /// Whether a ground rectangle (scene units) holding things up to [height]
  /// above the ground can be seen. The ground is anywhere between the lowest
  /// and the highest terrain in view.
  bool _isVisible(
    double minX,
    double minZ,
    double maxX,
    double maxZ,
    double height,
  ) {
    final low = terrain?.minHeight ?? 0.0;
    final high = (terrain?.maxHeight ?? 0.0) + height;
    var behind = 0, left = 0, right = 0, above = 0, below = 0;
    for (var i = 0; i < 8; i++) {
      final x = (i & 1) == 0 ? minX : maxX;
      final z = (i & 2) == 0 ? minZ : maxZ;
      final y = (i & 4) == 0 ? low : high;
      final vx = x - eyeX, vy = y - eyeY, vz = z - eyeZ;
      final depth = vx * viewX + vy * viewY + vz * viewZ;
      final xc = vx * rightX + vz * rightZ;
      final yc = vx * upX + vy * upY + vz * upZ;
      if (depth <= 0) behind++;
      if (xc < _tanLeft * depth) left++;
      if (xc > _tanRight * depth) right++;
      if (yc > _tanUp * depth) above++;
      if (yc < _tanDown * depth) below++;
    }
    return behind < 8 && left < 8 && right < 8 && above < 8 && below < 8;
  }

  /// The tiles needed to draw this view from a source with tiles between
  /// [minZoom] and [maxZoom], nearest first.
  ///
  /// Tiles far from the camera in a tilted view come from lower zoom levels,
  /// since they cover fewer pixels. [maxTiles] bounds the result: the
  /// nearest tiles are kept. A view that reaches further than usual (a
  /// [hazeEnd] above 9) has room for as many more, up to four times.
  ///
  /// Zoom levels count 512 pixel tiles. [zoomOffset] is added to the camera
  /// zoom to pick tiles of another size: 1 for 256 pixel tiles, and another
  /// 0.5 to switch levels halfway between two zooms instead of at the next
  /// whole one.
  List<CoveredTile> coverTiles({
    required int minZoom,
    required int maxZoom,
    int maxTiles = 96,
    double featureHeight = 0,
    double zoomOffset = 0,
  }) {
    if (!globe.isFlat) {
      return _coverGlobe(
        minZoom: minZoom,
        maxZoom: maxZoom,
        maxTiles: maxTiles,
        zoomOffset: zoomOffset,
      );
    }
    final zoom = camera.zoom + zoomOffset;
    final idealZoom = zoom.floor().clamp(minZoom, maxZoom);
    final result = <CoveredTile>[];
    final far = farDistance;
    final worldSize = WebMercator.worldSize;

    void visit(int z, int x, int y, int wrap) {
      final n = 1 << z;
      final span = worldSize / n;
      final minX = ((x / n) + wrap - centerX) * worldSize;
      final maxZ = -((y / n) - centerY) * worldSize;
      final maxX = minX + span;
      final minZ = maxZ - span;
      if (!_isVisible(minX, minZ, maxX, maxZ, featureHeight)) return;

      // Closest ground point of the tile to the eye.
      final cx = eyeX.clamp(minX, maxX);
      final cz = eyeZ.clamp(minZ, maxZ);
      final dist = _groundDistance(cx, cz);
      if (dist > far) return;

      // A tile this far away shows log2(dist / distance) fewer zoom levels of
      // detail. Half a level of slack keeps the whole view at one zoom while
      // looking straight down.
      final falloff = math.max(0.0, math.log(dist / distance) / math.ln2 - 0.6);
      final wanted = (zoom - falloff).floor().clamp(minZoom, idealZoom);
      if (z >= wanted) {
        result.add(CoveredTile(TileId(z, x, y), wrap, dist));
        return;
      }
      visit(z + 1, x * 2, y * 2, wrap);
      visit(z + 1, x * 2 + 1, y * 2, wrap);
      visit(z + 1, x * 2, y * 2 + 1, wrap);
      visit(z + 1, x * 2 + 1, y * 2 + 1, wrap);
    }

    // World copies that can be in view: enough to span the visible ground.
    final reach = far / worldSize;
    final firstWrap = (centerX - reach).floor();
    final lastWrap = (centerX + reach).floor();
    for (var wrap = firstWrap; wrap <= lastWrap; wrap++) {
      if (wrap < -3 || wrap > 3) continue;
      visit(0, 0, 0, wrap);
    }
    result.sort((a, b) => a.distance.compareTo(b.distance));
    final limit = (maxTiles * (hazeEnd / 9).clamp(1.0, 4.0)).round();
    if (result.length > limit) result.length = limit;
    return result;
  }

  /// [coverTiles] for a map that is (partly) a globe: the tiles on the side
  /// of the globe that faces the camera, as far as they are on screen.
  List<CoveredTile> _coverGlobe({
    required int minZoom,
    required int maxZoom,
    required int maxTiles,
    required double zoomOffset,
  }) {
    final zoom = camera.zoom + zoomOffset;
    final idealZoom = zoom.floor().clamp(minZoom, maxZoom);
    final result = <CoveredTile>[];
    const worldSize = WebMercator.worldSize;
    // Half a turn east or west of the middle: beyond it the flat map only
    // repeats what the globe shows once.
    const half = worldSize / 2;

    void visit(int z, int x, int y, int wrap) {
      final n = 1 << z;
      final span = worldSize / n;
      final left = ((x / n) + wrap - centerX) * worldSize;
      final top = -((y / n) - centerY) * worldSize;
      final minX = math.max(left, -half), maxX = math.min(left + span, half);
      if (minX >= maxX) return;
      final minZ = top - span;

      // Look at a grid of places in the tile: is any on the near side, and
      // are they not all off the same edge of the screen?
      final steps = z <= 2 ? 6 : 3;
      var seen = false;
      var nearest = double.infinity;
      var behind = 0, west = 0, east = 0, above = 0, below = 0, count = 0;
      for (var j = 0; j <= steps; j++) {
        for (var i = 0; i <= steps; i++) {
          final px = minX + (maxX - minX) * i / steps;
          final pz = minZ + span * j / steps;
          if (globe.isHidden(px, pz, eyeX, eyeY, eyeZ)) continue;
          seen = true;
          final (bx, by, bz) = globe.bend(px, 0, pz);
          final vx = bx - eyeX, vy = by - eyeY, vz = bz - eyeZ;
          final depth = vx * viewX + vy * viewY + vz * viewZ;
          final xc = vx * rightX + vz * rightZ;
          final yc = vx * upX + vy * upY + vz * upZ;
          count++;
          if (depth <= 0) behind++;
          if (xc < _tanLeft * depth) west++;
          if (xc > _tanRight * depth) east++;
          if (yc > _tanUp * depth) above++;
          if (yc < _tanDown * depth) below++;
          final d = math.sqrt(vx * vx + vy * vy + vz * vz);
          if (d < nearest) nearest = d;
        }
      }
      if (!seen) return;
      if (behind == count ||
          west == count ||
          east == count ||
          above == count ||
          below == count) {
        return;
      }

      final falloff = math.max(
        0.0,
        math.log(nearest / distance) / math.ln2 - 0.6,
      );
      // Towards the poles the flat map's tiles cover less and less of the
      // globe: coarser ones do. What counts is the edge of the tile nearest
      // to the equator, where it is largest.
      final south = globe.mercatorY + minZ, north = south + span;
      final nearest0 = south > 0
          ? south
          : north < 0
          ? -north
          : 0.0;
      final e = math.exp(nearest0 / WebMercator.earthRadius);
      final shrink = globe.mix * math.log((e + 1 / e) / 2) / math.ln2;
      final wanted = (zoom - falloff - math.min(shrink, 3)).floor().clamp(
        minZoom,
        idealZoom,
      );
      if (z >= wanted) {
        result.add(CoveredTile(TileId(z, x, y), wrap, nearest));
        return;
      }
      visit(z + 1, x * 2, y * 2, wrap);
      visit(z + 1, x * 2 + 1, y * 2, wrap);
      visit(z + 1, x * 2, y * 2 + 1, wrap);
      visit(z + 1, x * 2 + 1, y * 2 + 1, wrap);
    }

    for (var wrap = -1; wrap <= 1; wrap++) {
      visit(0, 0, 0, wrap);
    }
    result.sort((a, b) => a.distance.compareTo(b.distance));
    if (result.length > maxTiles) result.length = maxTiles;
    return result;
  }
}
