import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../geometry/feature_query.dart' show pointInPolygon;
import 'ecef.dart';
import 'surface.dart';
import 'tileset.dart';

/// How low the layers below another layer must lie inside one of its
/// cutouts not to stick out of that layer: the height of its lowest model,
/// cell by cell.
@immutable
class MapCutoutFloor {
  /// Creates a floor over a grid of [columns] by [rows] cells of [cell]
  /// Mercator meters, whose corner with the lowest east and north is
  /// ([east], [north]) Mercator meters from the place ([mercatorX],
  /// [mercatorY]) in normalized Mercator. [heights] holds the floor of each
  /// cell in scene units, row by row from the south, NaN for none; [lowest]
  /// is the lowest of them.
  const MapCutoutFloor({
    required this.mercatorX,
    required this.mercatorY,
    required this.east,
    required this.north,
    required this.cell,
    required this.columns,
    required this.rows,
    required this.heights,
    required this.lowest,
  });

  /// The place the grid is laid out around, in normalized Mercator.
  final double mercatorX, mercatorY;

  /// The south-west corner of the grid, in Mercator meters from that place.
  final double east, north;

  /// The size of a cell in Mercator meters.
  final double cell;

  /// The number of cells towards the east and towards the north.
  final int columns, rows;

  /// The floor of each cell in scene units.
  final Float32List heights;

  /// The lowest floor of all.
  final double lowest;

  /// The floor at a place in normalized Mercator, in scene units.
  double at(double x, double y) {
    var dx = x - mercatorX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    return floorAt(
      heights,
      columns,
      rows,
      ((dx * WebMercator.worldSize - east) / cell).floor(),
      ((-(y - mercatorY) * WebMercator.worldSize - north) / cell).floor(),
      lowest,
    );
  }
}

/// An area of the ground that a layer claims for itself: where a detailed
/// 3D model stands, the coarser model of the layers below must not show.
///
/// With a [floor] the layers below are pressed down under it, so that they
/// neither stick out of the upper layer nor leave a hole to look into
/// beside it. Without one they are cut away.
@immutable
class MapCutout {
  /// Creates a cutout from the corners of its outline, in normalized
  /// Mercator (`x, y` pairs). [holes] are places inside the outline that
  /// are left as they are, each given like the outline.
  MapCutout(this.outline, {this.holes = const [], this.floor})
    : assert(outline.length >= 6 && outline.length.isEven),
      minX = _extreme(outline, 0, math.min),
      maxX = _extreme(outline, 0, math.max),
      minY = _extreme(outline, 1, math.min),
      maxY = _extreme(outline, 1, math.max);

  /// A cutout with the given geographic corners.
  factory MapCutout.fromLatLng(List<LatLng> corners, {MapCutoutFloor? floor}) =>
      MapCutout(
        _joined(
          Float64List.fromList([
            for (final corner in corners) ...[
              WebMercator.xFromLng(corner.longitude),
              WebMercator.yFromLat(corner.latitude),
            ],
          ]),
        ),
        floor: floor,
      );

  /// [outline] with every corner in the copy of the world where it is
  /// nearest to the corner before, so that an outline across the antimeridian
  /// is one piece.
  static Float64List _joined(Float64List outline) {
    for (var i = 2; i < outline.length; i += 2) {
      outline[i] += (outline[i - 2] - outline[i]).roundToDouble();
    }
    return outline;
  }

  /// The footprint of a tileset whose root has [volume]: the ground under
  /// its bounding box, region or sphere. [scale] shrinks (below 1) or grows
  /// the footprint around its middle, since bounding volumes are generous.
  factory MapCutout.ofVolume(TileVolume volume, {double scale = 1}) {
    final corners = <(double, double)>[];
    void add(double x, double y, double z) {
      final (lat, lon, _) = Wgs84.toGeodetic(x, y, z);
      corners.add((lat, lon));
    }

    switch (volume) {
      case RegionVolume():
        corners
          ..add((volume.south, volume.west))
          ..add((volume.south, volume.east))
          ..add((volume.north, volume.east))
          ..add((volume.north, volume.west));
      case BoxVolume():
        // The two half axes that lie flattest span the footprint.
        final c = volume.center;
        final length = math.sqrt(c[0] * c[0] + c[1] * c[1] + c[2] * c[2]);
        final up = [c[0] / length, c[1] / length, c[2] / length];
        final axes = [0, 1, 2]
          ..sort(
            (a, b) =>
                _steepness(volume, a, up).compareTo(_steepness(volume, b, up)),
          );
        final u = axes[0] * 3, v = axes[1] * 3;
        for (final (su, sv) in const [(-1, -1), (1, -1), (1, 1), (-1, 1)]) {
          add(
            c[0] + volume.axes[u] * su + volume.axes[v] * sv,
            c[1] + volume.axes[u + 1] * su + volume.axes[v + 1] * sv,
            c[2] + volume.axes[u + 2] * su + volume.axes[v + 2] * sv,
          );
        }
      case SphereVolume():
        final (lat, lon, _) = Wgs84.toGeodetic(volume.x, volume.y, volume.z);
        final dLat = volume.radius / Wgs84.a;
        final dLon = dLat / math.max(math.cos(lat), 0.01);
        for (var i = 0; i < 16; i++) {
          final angle = i * math.pi / 8;
          corners.add((
            lat + math.sin(angle) * dLat,
            lon + math.cos(angle) * dLon,
          ));
        }
    }
    final outline = Float64List(corners.length * 2);
    for (var i = 0; i < corners.length; i++) {
      final (lat, lon) = corners[i];
      outline[i * 2] = WebMercator.xFromLng(lon * 180 / math.pi);
      outline[i * 2 + 1] = WebMercator.yFromLat(lat * 180 / math.pi);
    }
    // The edges of a region are in one piece already, and it may be wider
    // than half the world.
    if (volume is! RegionVolume) _joined(outline);
    var cx = 0.0, cy = 0.0;
    for (var i = 0; i < corners.length; i++) {
      cx += outline[i * 2] / corners.length;
      cy += outline[i * 2 + 1] / corners.length;
    }
    if (scale != 1) {
      for (var i = 0; i < corners.length; i++) {
        outline[i * 2] = cx + (outline[i * 2] - cx) * scale;
        outline[i * 2 + 1] = cy + (outline[i * 2 + 1] - cy) * scale;
      }
    }
    return MapCutout(outline);
  }

  /// How far half axis [axis] of [box] points away from level ground.
  static double _steepness(BoxVolume box, int axis, List<double> up) {
    final x = box.axes[axis * 3], y = box.axes[axis * 3 + 1];
    final z = box.axes[axis * 3 + 2];
    final length = math.sqrt(x * x + y * y + z * z);
    if (length == 0) return 1;
    return ((x * up[0] + y * up[1] + z * up[2]) / length).abs();
  }

  static double _extreme(
    Float64List outline,
    int offset,
    double Function(double, double) pick,
  ) {
    var value = outline[offset];
    for (var i = offset + 2; i < outline.length; i += 2) {
      value = pick(value, outline[i]);
    }
    return value;
  }

  /// The corners of the outline in normalized Mercator, `x, y` each.
  final Float64List outline;

  /// The outlines of the places inside [outline] that are not cut out.
  final List<Float64List> holes;

  /// How low the layers below have to lie inside the cutout, or null to
  /// cut them away there.
  final MapCutoutFloor? floor;

  /// The bounds of the outline.
  final double minX, maxX, minY, maxY;

  /// [x] in the copy of the world in which it is nearest to the middle of
  /// the cutout.
  double _near(double x) => x + ((minX + maxX) / 2 - x).roundToDouble();

  /// Whether the point ([x], [y]) in normalized Mercator is inside.
  bool contains(double x, double y) {
    x = _near(x);
    if (x < minX || x > maxX || y < minY || y > maxY) return false;
    if (!pointInPolygon(outline, x, y)) return false;
    for (final hole in holes) {
      if (pointInPolygon(hole, x, y)) return false;
    }
    return true;
  }

  /// Whether a circle around ([x], [y]) of [radius] (all in normalized
  /// Mercator) may touch the cutout.
  bool mayTouch(double x, double y, double radius) {
    x = _near(x);
    return x + radius >= minX &&
        x - radius <= maxX &&
        y + radius >= minY &&
        y - radius <= maxY;
  }

  /// The [outline] and the [holes] in scene units around the place ([x], [y])
  /// in normalized Mercator: `x` east and `z` north of it, also across the
  /// antimeridian.
  ({Float64List outline, List<Float64List> holes}) around(double x, double y) {
    x = _near(x);
    Float64List local(Float64List ring) => Float64List.fromList([
      for (var i = 0; i < ring.length; i += 2) ...[
        (ring[i] - x) * WebMercator.worldSize,
        -(ring[i + 1] - y) * WebMercator.worldSize,
      ],
    ]);
    return (outline: local(outline), holes: [for (final h in holes) local(h)]);
  }
}

/// Whether [a] and [b] are the same areas with the same floors.
bool sameCutouts(List<MapCutout> a, List<MapCutout> b) {
  bool isSameFloor(MapCutoutFloor? a, MapCutoutFloor? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.mercatorX != b.mercatorX ||
        a.mercatorY != b.mercatorY ||
        a.east != b.east ||
        a.north != b.north ||
        a.cell != b.cell ||
        a.columns != b.columns ||
        a.heights.length != b.heights.length) {
      return false;
    }
    for (var i = 0; i < a.heights.length; i++) {
      final one = a.heights[i], other = b.heights[i];
      // Cells without a floor hold NaN.
      if (one != other && !(one.isNaN && other.isNaN)) return false;
    }
    return true;
  }

  bool isSame(MapCutout a, MapCutout b) =>
      identical(a, b) ||
      listEquals(a.outline, b.outline) &&
          a.holes.length == b.holes.length &&
          a.holes.indexed.every(
            (hole) => listEquals(hole.$2, b.holes[hole.$1]),
          ) &&
          isSameFloor(a.floor, b.floor);

  return identical(a, b) ||
      a.length == b.length &&
          a.indexed.every((each) => isSame(each.$2, b[each.$1]));
}
