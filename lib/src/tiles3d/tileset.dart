import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show Node;

import '../geo/web_mercator.dart';
import 'ecef.dart';
import 'implicit_tiling.dart';

/// The bounding volume of a tile as the tileset states it, in ECEF meters
/// after the tile's transform.
sealed class TileVolume {
  const TileVolume();

  /// The center and radius of a sphere that holds the volume.
  (double x, double y, double z, double radius) get sphere;

  /// The volume of the implicit tile ([x], [y], [z]) at [level] below a
  /// root with this volume.
  TileVolume subdivide(int level, int x, int y, int z, {required bool octree});
}

/// An oriented box: a center and three half axes.
class BoxVolume extends TileVolume {
  /// Creates a box from its [center] and half [axes] (three vectors after
  /// one another), all in ECEF meters.
  const BoxVolume(this.center, this.axes);

  /// The center, `x, y, z`.
  final List<double> center;

  /// The half axes, `x, y, z` of each.
  final List<double> axes;

  @override
  (double, double, double, double) get sphere {
    var sum = 0.0;
    for (final a in axes) {
      sum += a * a;
    }
    return (center[0], center[1], center[2], math.sqrt(sum));
  }

  @override
  TileVolume subdivide(int level, int x, int y, int z, {required bool octree}) {
    if (level == 0) return this;
    final n = (1 << level).toDouble();
    // Where the child's center is along each half axis, from -1 to 1.
    final fx = -1 + (2 * x + 1) / n;
    final fy = -1 + (2 * y + 1) / n;
    final fz = octree ? -1 + (2 * z + 1) / n : 0.0;
    final zScale = octree ? 1 / n : 1.0;
    return BoxVolume(
      [
        for (var i = 0; i < 3; i++)
          center[i] + axes[i] * fx + axes[3 + i] * fy + axes[6 + i] * fz,
      ],
      [
        for (var i = 0; i < 3; i++) axes[i] / n,
        for (var i = 0; i < 3; i++) axes[3 + i] / n,
        for (var i = 0; i < 3; i++) axes[6 + i] * zScale,
      ],
    );
  }
}

/// A region of the globe: longitudes and latitudes in radians, heights in
/// meters above the ellipsoid.
class RegionVolume extends TileVolume {
  /// Creates a region.
  const RegionVolume(
    this.west,
    this.south,
    this.east,
    this.north,
    this.minHeight,
    this.maxHeight,
  );

  /// The edges in radians. [east] is above [west] also across the
  /// antimeridian.
  final double west, south, east, north;

  /// The lowest and highest point in meters.
  final double minHeight, maxHeight;

  @override
  (double, double, double, double) get sphere {
    final (x, y, z) = Wgs84.toEcef(
      (south + north) / 2,
      (west + east) / 2,
      (minHeight + maxHeight) / 2,
    );
    var radius = 0.0;
    for (final latitude in [south, north]) {
      for (final longitude in [west, east]) {
        for (final h in [minHeight, maxHeight]) {
          final (cx, cy, cz) = Wgs84.toEcef(latitude, longitude, h);
          final dx = cx - x, dy = cy - y, dz = cz - z;
          radius = math.max(radius, math.sqrt(dx * dx + dy * dy + dz * dz));
        }
      }
    }
    return (x, y, z, radius);
  }

  @override
  TileVolume subdivide(int level, int x, int y, int z, {required bool octree}) {
    if (level == 0) return this;
    final n = (1 << level).toDouble();
    final dLon = (east - west) / n, dLat = (north - south) / n;
    final dH = (maxHeight - minHeight) / n;
    return RegionVolume(
      west + x * dLon,
      south + y * dLat,
      west + (x + 1) * dLon,
      south + (y + 1) * dLat,
      octree ? minHeight + z * dH : minHeight,
      octree ? minHeight + (z + 1) * dH : maxHeight,
    );
  }
}

/// A sphere.
class SphereVolume extends TileVolume {
  /// Creates a sphere around ([x], [y], [z]).
  const SphereVolume(this.x, this.y, this.z, this.radius);

  /// The center.
  final double x, y, z;

  /// The radius.
  final double radius;

  @override
  (double, double, double, double) get sphere => (x, y, z, radius);

  // The specification has no implicit tiling of spheres.
  @override
  TileVolume subdivide(
    int level,
    int x,
    int y,
    int z, {
    required bool octree,
  }) => this;
}

/// What the tiles of one implicit tileset share.
class ImplicitTileset {
  /// Creates the shared description.
  ImplicitTileset({
    required this.tiling,
    required this.base,
    required this.contentTemplates,
    required this.rootVolume,
    required this.rootGeometricError,
    required this.transform,
    required this.additive,
  });

  /// The subdivision.
  final ImplicitTiling tiling;

  /// The URL of the tileset file, for the template URIs.
  final Uri base;

  /// The content URIs of a tile, with `{level}`, `{x}`, `{y}`, `{z}`.
  final List<String> contentTemplates;

  /// The bounding volume of the root tile.
  final TileVolume rootVolume;

  /// The geometric error of the root tile as the tileset states it; it
  /// halves with every level.
  final double rootGeometricError;

  /// The local-to-ECEF transform of all tiles.
  final Float64List transform;

  /// Whether children add to their parent.
  final bool additive;

  /// The address of the subtree file rooted at a tile.
  Uri subtreeUri(int level, int x, int y, int z) => _resolve(
    base,
    fillTileTemplate(tiling.subtreeUriTemplate, level, x, y, z),
  );

  /// The address of content number [content] of a tile.
  Uri contentUri(int content, int level, int x, int y, int z) => _resolve(
    base,
    fillTileTemplate(contentTemplates[content], level, x, y, z),
  );
}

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
  }) : level = 0,
       ix = 0,
       iy = 0,
       iz = 0,
       _statedError = (json['geometricError'] as num?)?.toDouble() ?? 0,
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
    final uris = <String>[];
    for (final content in contents) {
      if (content is! Map<String, Object?>) continue;
      final uri = content['uri'] ?? content['url'];
      if (uri is String && uri.isNotEmpty) uris.add(uri);
    }

    _readBoundingVolume(json['boundingVolume'] as Map<String, Object?>?);
    _readRequestVolume(json['viewerRequestVolume'] as Map<String, Object?>?);

    // An implicit root: its content URIs are templates, and which tiles
    // exist is written in subtree files.
    final extensions = json['extensions'];
    final tiling = ImplicitTiling.fromJson(
      json['implicitTiling'] ??
          (extensions is Map ? extensions['3DTILES_implicit_tiling'] : null),
    );
    final rootVolume = volume;
    if (tiling != null && rootVolume != null) {
      implicit = ImplicitTileset(
        tiling: tiling,
        base: base,
        contentTemplates: uris,
        rootVolume: rootVolume,
        rootGeometricError: _statedError,
        transform: transform,
        additive: additive,
      );
      isSubtreeRoot = true;
      return;
    }
    for (final uri in uris) {
      contentUris.add(_resolve(base, uri));
    }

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

  /// A tile of an implicit tileset, at ([ix], [iy], [iz]) of [level].
  Tile3D._implicit(
    Tile3D this.parent,
    ImplicitTileset set,
    this.level,
    this.ix,
    this.iy,
    this.iz,
  ) : _statedError = set.rootGeometricError / (1 << level),
      additive = set.additive,
      transform = set.transform {
    implicit = set;
    final tiling = set.tiling;
    volume = set.rootVolume.subdivide(
      level,
      ix,
      iy,
      iz,
      octree: tiling.isOctree,
    );
    final (x, y, z, r) = volume!.sphere;
    _setSphere(x, y, z, r);
  }

  /// The tile above, or null for the root.
  final Tile3D? parent;

  /// The implicit tileset this tile is part of, or null for a tile that the
  /// tileset lists itself.
  ImplicitTileset? implicit;

  /// The position of an implicit tile: its level below the implicit root,
  /// and its coordinates among the tiles of that level.
  final int level, ix, iy, iz;

  /// Whether a subtree file starts at this tile. Its children, and whether
  /// it has content, are only known once [applySubtree] has run.
  bool isSubtreeRoot = false;

  /// The loading state of the subtree file of a [isSubtreeRoot] tile.
  Tile3DState subtreeState = Tile3DState.unloaded;

  /// The bounding volume as the tileset states it.
  TileVolume? volume;

  /// The volume the camera must be inside for the tile to be shown
  /// (`viewerRequestVolume`), as a sphere: its center in normalized
  /// Mercator and meters above the ellipsoid, its radius in meters, and the
  /// scene units per meter there. Null for none.
  ({
    double mercatorX,
    double mercatorY,
    double height,
    double radius,
    double unitsPerMeter,
  })?
  requestVolume;

  /// The address of the subtree file of a [isSubtreeRoot] tile.
  Uri get subtreeUri => implicit!.subtreeUri(level, ix, iy, iz);

  /// Fills in the part of the tree that [subtree], the subtree file rooted
  /// at this tile, describes: the tiles that exist, their content, and the
  /// tiles below at which further subtrees start.
  void applySubtree(Subtree subtree) {
    final set = implicit!;
    final tiling = set.tiling;
    final octree = tiling.isOctree;

    void fill(Tile3D tile, int relative, int rx, int ry, int rz) {
      final morton = mortonIndex(rx, ry, rz, octree);
      for (var c = 0; c < set.contentTemplates.length; c++) {
        if (subtree.contentAvailable(c, relative, morton)) {
          tile.contentUris.add(
            set.contentUri(c, tile.level, tile.ix, tile.iy, tile.iz),
          );
        }
      }
      if (tile.level + 1 >= tiling.availableLevels) return;
      final atBottom = relative == tiling.subtreeLevels - 1;
      for (var i = 0; i < tiling.branching; i++) {
        final dx = i & 1, dy = (i >> 1) & 1, dz = octree ? (i >> 2) & 1 : 0;
        final cx = rx * 2 + dx, cy = ry * 2 + dy, cz = rz * 2 + dz;
        final childMorton = mortonIndex(cx, cy, cz, octree);
        final exists = atBottom
            ? subtree.childSubtreeAvailable(childMorton)
            : subtree.tileAvailable(relative + 1, childMorton);
        if (!exists) continue;
        final child = Tile3D._implicit(
          tile,
          set,
          tile.level + 1,
          tile.ix * 2 + dx,
          tile.iy * 2 + dy,
          tile.iz * 2 + dz,
        );
        tile.children.add(child);
        if (atBottom) {
          child.isSubtreeRoot = true;
        } else {
          fill(child, relative + 1, cx, cy, cz);
        }
      }
    }

    children.clear();
    contentUris.clear();
    fill(this, 0, 0, 0, 0);
    subtreeState = Tile3DState.ready;
  }

  /// The tiles that refine this one.
  final List<Tile3D> children = [];

  // The geometric error as the tileset states it, in its own units.
  final double _statedError;

  /// The error in meters of showing this tile instead of its children: the
  /// stated error, enlarged like the tile itself.
  late final double geometricError = _statedError * Mat4d.maxScale(transform);

  /// Whether children are drawn in addition to this tile (`ADD`) rather
  /// than instead of it (`REPLACE`).
  final bool additive;

  /// The tile's local-to-ECEF transform, including all ancestors.
  final Float64List transform;

  /// What to download for this tile: models, or another tileset.
  final List<Uri> contentUris = [];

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

  /// Which set of cutouts the tile's models were last trimmed with.
  int cutVersion = -1;

  /// Download failures so far.
  int failures = 0;

  /// When a failed tile may be tried again (seconds on the layer's clock).
  double retryAt = 0;

  /// Whether the content is a nested tileset rather than models.
  bool get hasExternalTileset =>
      contentUris.length == 1 && contentUris.first.path.endsWith('.json');

  /// Whether there is anything to download.
  bool get hasContent => contentUris.isNotEmpty;

  static List<double>? _numbers(Object? value, int count) {
    if (value is! List || value.length < count) return null;
    return [for (final v in value) (v as num).toDouble()];
  }

  /// Reads a bounding volume object, applying the tile's transform where
  /// the specification says so.
  TileVolume? _parseVolume(Map<String, Object?>? json) {
    final box = _numbers(json?['box'], 12);
    final sphere = _numbers(json?['sphere'], 4);
    final region = _numbers(json?['region'], 6);
    if (box != null) {
      final (x, y, z) = Mat4d.transformPoint(transform, box[0], box[1], box[2]);
      final axes = <double>[];
      for (var axis = 0; axis < 3; axis++) {
        final (ax, ay, az) = Mat4d.transformVector(
          transform,
          box[3 + axis * 3],
          box[4 + axis * 3],
          box[5 + axis * 3],
        );
        axes
          ..add(ax)
          ..add(ay)
          ..add(az);
      }
      return BoxVolume([x, y, z], axes);
    }
    if (sphere != null) {
      final (x, y, z) = Mat4d.transformPoint(
        transform,
        sphere[0],
        sphere[1],
        sphere[2],
      );
      return SphereVolume(x, y, z, sphere[3] * Mat4d.maxScale(transform));
    }
    if (region != null) {
      // West, south, east, north in radians, then minimum and maximum
      // height. Regions are not affected by tile transforms.
      var east = region[2];
      if (east < region[0]) east += 2 * math.pi;
      return RegionVolume(
        region[0],
        region[1],
        east,
        region[3],
        region[4],
        region[5],
      );
    }
    return null;
  }

  void _readBoundingVolume(Map<String, Object?>? json) {
    final parsed = _parseVolume(json);
    if (parsed != null) {
      volume = parsed;
      final (x, y, z, r) = parsed.sphere;
      _setSphere(x, y, z, r);
      return;
    }
    final p = parent;
    if (p != null) {
      volume = p.volume;
      _setSphere(p.centerX, p.centerY, p.centerZ, p.radius);
    }
  }

  void _readRequestVolume(Map<String, Object?>? json) {
    final sphere = _parseVolume(json)?.sphere;
    if (sphere == null) return;
    final (lat, lon, h) = Wgs84.toGeodetic(sphere.$1, sphere.$2, sphere.$3);
    requestVolume = (
      mercatorX: WebMercator.xFromLng(lon * 180 / math.pi),
      mercatorY: WebMercator.yFromLat(
        (lat * 180 / math.pi).clamp(
          -WebMercator.maxLatitude,
          WebMercator.maxLatitude,
        ),
      ),
      height: h,
      radius: sphere.$4,
      unitsPerMeter: 1 / math.max(math.cos(lat), 0.01),
    );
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
