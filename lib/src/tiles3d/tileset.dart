import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show Node;

import '../geo/web_mercator.dart';
import 'ecef.dart';

/// How far a tile's content is along the way to the screen.
enum Tile3DState {
  /// Nothing requested yet.
  unloaded,

  /// A request is in flight.
  loading,

  /// Content is in the scene, or the tile has none.
  ready,

  /// The request failed; retried later.
  failed,
}

/// One node of a 3D Tiles tileset tree.
class Tile3D {
  /// Parses a tile and its children from tileset JSON.
  ///
  /// [base] is the URL of the tileset file, [parentTransform] the product of
  /// the transforms above this tile, [parentAdditive] the refinement
  /// inherited from the parent.
  Tile3D.fromJson(
    Map<String, Object?> json,
    Uri base, {
    required Float64List parentTransform,
    required bool parentAdditive,
    this.parent,
  }) : geometricError = (json['geometricError'] as num?)?.toDouble() ?? 0,
       additive = switch (json['refine']) {
         'ADD' || 'add' => true,
         'REPLACE' || 'replace' => false,
         _ => parentAdditive,
       },
       transform = json['transform'] == null
           ? parentTransform
           : Mat4d.multiply(
               parentTransform,
               Mat4d.fromList(json['transform'] as List<Object?>?),
             ) {
    // Content: `content` (1.0, 1.1) or `contents` (1.1), each with `uri`
    // (or `url` in early tilesets).
    final contents = <Object?>[
      ?json['content'],
      ...?(json['contents'] as List<Object?>?),
    ];
    for (final content in contents) {
      if (content is! Map<String, Object?>) continue;
      final uri = content['uri'] ?? content['url'];
      if (uri is String && uri.isNotEmpty) contentUris.add(_resolve(base, uri));
    }
    isImplicit = json['implicitTiling'] != null;

    _readBoundingVolume(json['boundingVolume'] as Map<String, Object?>?);

    final childList = json['children'];
    if (childList is List) {
      for (final child in childList) {
        if (child is Map<String, Object?>) {
          children.add(
            Tile3D.fromJson(
              child,
              base,
              parentTransform: transform,
              parentAdditive: additive,
              parent: this,
            ),
          );
        }
      }
    }
  }

  /// The tile above, or null for the root.
  final Tile3D? parent;

  /// The tiles that refine this one.
  final List<Tile3D> children = [];

  /// The error in meters of showing this tile instead of its children.
  final double geometricError;

  /// Whether children are drawn in addition to this tile (`ADD`) rather
  /// than instead of it (`REPLACE`).
  final bool additive;

  /// The tile's local-to-ECEF transform, including all ancestors.
  final Float64List transform;

  /// What to download for this tile: models, or another tileset.
  final List<Uri> contentUris = [];

  /// Whether the tile uses implicit tiling (3D Tiles 1.1), which this
  /// package does not read yet.
  bool isImplicit = false;

  /// The center of the bounding sphere in ECEF meters.
  double centerX = 0, centerY = 0, centerZ = 0;

  /// The radius of the bounding sphere in meters.
  double radius = 0;

  /// The geodetic position of the bounding sphere's center.
  double latitude = 0, longitude = 0, height = 0;

  /// The center's position in normalized Web Mercator.
  double mercatorX = 0.5, mercatorY = 0.5;

  /// Scene units per meter at the tile (the Mercator stretch).
  double unitsPerMeter = 1;

  // Runtime state, owned by the renderer.

  /// The loading state of [contentUris].
  Tile3DState state = Tile3DState.unloaded;

  /// The scene node holding the loaded models, positioned at the tile's
  /// bounding-sphere center.
  Node? node;

  /// The last frame this tile was drawn or wanted.
  int lastUsedFrame = 0;

  /// Download failures so far.
  int failures = 0;

  /// When a failed tile may be tried again (seconds on the layer's clock).
  double retryAt = 0;

  /// Whether the content is a nested tileset rather than models.
  bool get hasExternalTileset =>
      contentUris.length == 1 && contentUris.first.path.endsWith('.json');

  /// Whether there is anything to download.
  bool get hasContent => contentUris.isNotEmpty;

  void _readBoundingVolume(Map<String, Object?>? volume) {
    List<double>? numbers(Object? value, int count) {
      if (value is! List || value.length < count) return null;
      return [for (final v in value) (v as num).toDouble()];
    }

    final box = numbers(volume?['box'], 12);
    final sphere = numbers(volume?['sphere'], 4);
    final region = numbers(volume?['region'], 6);
    if (box != null) {
      final (x, y, z) = Mat4d.transformPoint(transform, box[0], box[1], box[2]);
      var sum = 0.0;
      for (var axis = 0; axis < 3; axis++) {
        final (ax, ay, az) = Mat4d.transformVector(
          transform,
          box[3 + axis * 3],
          box[4 + axis * 3],
          box[5 + axis * 3],
        );
        sum += ax * ax + ay * ay + az * az;
      }
      _setSphere(x, y, z, math.sqrt(sum));
    } else if (sphere != null) {
      final (x, y, z) = Mat4d.transformPoint(
        transform,
        sphere[0],
        sphere[1],
        sphere[2],
      );
      _setSphere(x, y, z, sphere[3] * Mat4d.maxScale(transform));
    } else if (region != null) {
      // West, south, east, north in radians, then minimum and maximum
      // height. Regions are not affected by tile transforms.
      final west = region[0], south = region[1];
      var east = region[2];
      final north = region[3];
      if (east < west) east += 2 * math.pi;
      final (x, y, z) = Wgs84.toEcef(
        (south + north) / 2,
        (west + east) / 2,
        (region[4] + region[5]) / 2,
      );
      var radius = 0.0;
      for (final latitude in [south, north]) {
        for (final longitude in [west, east]) {
          for (final h in [region[4], region[5]]) {
            final (cx, cy, cz) = Wgs84.toEcef(latitude, longitude, h);
            final dx = cx - x, dy = cy - y, dz = cz - z;
            radius = math.max(radius, math.sqrt(dx * dx + dy * dy + dz * dz));
          }
        }
      }
      _setSphere(x, y, z, radius);
    } else {
      final p = parent;
      if (p != null) {
        _setSphere(p.centerX, p.centerY, p.centerZ, p.radius);
      }
    }
  }

  void _setSphere(double x, double y, double z, double r) {
    centerX = x;
    centerY = y;
    centerZ = z;
    radius = r;
    final (lat, lon, h) = Wgs84.toGeodetic(x, y, z);
    latitude = lat;
    longitude = lon;
    height = h;
    final degrees = lat * 180 / math.pi;
    mercatorX = WebMercator.xFromLng(lon * 180 / math.pi);
    mercatorY = WebMercator.yFromLat(
      degrees.clamp(-WebMercator.maxLatitude, WebMercator.maxLatitude),
    );
    unitsPerMeter = 1 / math.max(math.cos(lat), 0.01);
  }

  /// The matrix that takes ECEF meters to this tile's local scene frame:
  /// origin at the bounding-sphere center, `x` east, `y` up, `z` north,
  /// stretched to Mercator scene units.
  Float64List get ecefToLocalScene {
    final sinLat = math.sin(latitude), cosLat = math.cos(latitude);
    final sinLon = math.sin(longitude), cosLon = math.cos(longitude);
    // East, north and up unit vectors in ECEF.
    final ex = -sinLon, ey = cosLon, ez = 0.0;
    final nx = -sinLat * cosLon, ny = -sinLat * sinLon, nz = cosLat;
    final ux = cosLat * cosLon, uy = cosLat * sinLon, uz = sinLat;
    final k = unitsPerMeter;
    // Rows are east, up, north: scene x, y, z.
    final rotation = Float64List(16)
      ..[0] = ex * k
      ..[4] = ey * k
      ..[8] = ez * k
      ..[1] = ux * k
      ..[5] = uy * k
      ..[9] = uz * k
      ..[2] = nx * k
      ..[6] = ny * k
      ..[10] = nz * k
      ..[15] = 1;
    return Mat4d.multiply(
      rotation,
      Mat4d.translation(-centerX, -centerY, -centerZ),
    );
  }
}

/// Resolves [reference] against [base], keeping the query parameters of
/// [base] (an API key or session token) unless the reference sets its own.
Uri _resolve(Uri base, String reference) {
  final resolved = base.resolve(reference);
  if (!base.hasQuery) return resolved;
  return resolved.replace(
    queryParameters: {
      ...base.queryParametersAll,
      ...resolved.queryParametersAll,
    },
  );
}

/// Parses the root tile of a tileset JSON document at [base].
///
/// [parentTransform] and [parentAdditive] place a nested tileset under the
/// tile that refers to it.
Tile3D? parseTileset(
  Map<String, Object?> json,
  Uri base, {
  Float64List? parentTransform,
  bool parentAdditive = false,
  Tile3D? parent,
}) {
  final root = json['root'];
  if (root is! Map<String, Object?>) return null;
  return Tile3D.fromJson(
    root,
    base,
    parentTransform: parentTransform ?? Mat4d.identity(),
    parentAdditive: parentAdditive,
    parent: parent,
  );
}
