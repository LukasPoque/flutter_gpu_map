import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:vector_math/vector_math.dart' show Matrix4;

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';
import 'map_camera.dart';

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
  MapViewport(this.camera, this.size, {this.terrain})
    : centerElevation = terrain?.centerElevation ?? 0 {
    final c = WebMercator.project(camera.center.wrapped);
    centerX = c.x;
    centerY = c.y;
    unitsPerPixel = WebMercator.unitsPerPixel(camera.zoom);
    final height = math.max(size.height, 1.0);
    // Distance at which one scene unit at the center spans 1/unitsPerPixel
    // logical pixels.
    _distancePixels = height / 2 / math.tan(fieldOfView / 2);
    distance = _distancePixels * unitsPerPixel;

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

  /// The camera pose.
  final MapCamera camera;

  /// The widget size in logical pixels.
  final Size size;

  /// The heights of the ground, or null on a flat map.
  final ViewportTerrain? terrain;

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

  /// How far the map is drawn, in scene units from the eye: to the top edge
  /// of the screen, but no further than [horizonDistance].
  double get farDistance {
    final p = camera.pitch.clamp(0.0, 89.0) * math.pi / 180;
    final topAngle = p + fieldOfView / 2;
    if (topAngle >= math.pi / 2 - 0.01) return horizonDistance;
    final toTop = (eyeY - centerElevation) / math.cos(topAngle);
    return math.min(toTop * 1.05 + distance * 0.1, horizonDistance);
  }

  /// The distance from the eye at which a steeply tilted view ends. The map
  /// fades out between [fadeDistance] and here.
  double get horizonDistance => distance * 9;

  /// The distance from the eye at which the map starts to fade into the
  /// horizon.
  double get fadeDistance => distance * 5;

  /// Whether a sphere in scene space can be seen.
  bool isSphereVisible(double x, double y, double z, double radius) {
    final vx = x - eyeX, vy = y - eyeY, vz = z - eyeZ;
    final depth = vx * viewX + vy * viewY + vz * viewZ;
    if (depth < -radius) return false;
    final a = size.width / 2 / _distancePixels;
    final b = size.height / 2 / _distancePixels;
    final across = (vx * rightX + vz * rightZ).abs();
    if ((across - a * depth) / math.sqrt(1 + a * a) > radius) return false;
    final along = (vx * upX + vy * upY + vz * upZ).abs();
    if ((along - b * depth) / math.sqrt(1 + b * b) > radius) return false;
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
    final xc = (point.dx - size.width / 2) / _distancePixels;
    final yc = -(point.dy - size.height / 2) / _distancePixels;
    final dx = viewX + rightX * xc + upX * yc;
    final dy = viewY + upY * yc;
    final dz = viewZ + rightZ * xc + upZ * yc;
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

  /// The screen position of scene point ([x], [y], [z]), or null if it is
  /// behind the camera.
  Offset? sceneToScreen(double x, double y, double z) {
    final vx = x - eyeX, vy = y - eyeY, vz = z - eyeZ;
    final depth = vx * viewX + vy * viewY + vz * viewZ;
    if (depth <= 1e-9) return null;
    final xc = (vx * rightX + vz * rightZ) / depth;
    final yc = (vx * upX + vy * upY + vz * upZ) / depth;
    return Offset(
      size.width / 2 + xc * _distancePixels,
      size.height / 2 - yc * _distancePixels,
    );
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
    return Matrix4.translationValues(
        s.x,
        ground + altitude * unitsPerMeter,
        s.z,
      )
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
        final xc = (corner.dx - size.width / 2) / _distancePixels;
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
    final a = size.width / 2 / _distancePixels;
    final b = size.height / 2 / _distancePixels;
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
      if (xc < -a * depth) left++;
      if (xc > a * depth) right++;
      if (yc > b * depth) above++;
      if (yc < -b * depth) below++;
    }
    return behind < 8 && left < 8 && right < 8 && above < 8 && below < 8;
  }

  /// The tiles needed to draw this view from a source with tiles between
  /// [minZoom] and [maxZoom], nearest first.
  ///
  /// Tiles far from the camera in a tilted view come from lower zoom levels,
  /// since they cover fewer pixels. [maxTiles] bounds the result.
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
    if (result.length > maxTiles) result.length = maxTiles;
    return result;
  }
}
