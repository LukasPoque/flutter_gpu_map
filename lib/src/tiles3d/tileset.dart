import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show Node;

import '../geo/web_mercator.dart';
import 'ecef.dart';
import 'implicit_tiling.dart';
import 'tile_uri.dart';

/// The bounding volume of a tile as the tileset states it, in ECEF meters
/// after the tile's transform.
sealed class TileVolume {
  const TileVolume();

  /// The center and radius of a sphere that holds the volume.
  (double x, double y, double z, double radius) get sphere;

  /// The volume of the implicit tile ([x], [y], [z]) at [level] below a
  /// root with this volume.
  TileVolume subdivide(int level, int x, int y, int z, {required bool octree});

  /// How far the ECEF point ([x], [y], [z]) is from the volume, in meters; 0
  /// inside it.
  double distanceTo(double x, double y, double z);

  /// Whether something of the volume is straight above or below the place at
  /// [latitude] and [longitude] (radians), within a meter.
  ///
  /// A box is flat and the Earth is not: no single height of a wide tile is
  /// inside its box at every place of it.
  bool isAt(double latitude, double longitude);

  // The line up at a place, from below the deepest sea to above the highest
  // mountain: where it starts and the way to its end.
  static (List<double> from, List<double> way) _lineAt(
    double latitude,
    double longitude,
  ) {
    final (ax, ay, az) = Wgs84.toEcef(latitude, longitude, -12000);
    final (bx, by, bz) = Wgs84.toEcef(latitude, longitude, 10000);
    return ([ax, ay, az], [bx - ax, by - ay, bz - az]);
  }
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
  double distanceTo(double x, double y, double z) {
    final dx = x - center[0], dy = y - center[1], dz = z - center[2];
    var sum = 0.0;
    for (var axis = 0; axis < 9; axis += 3) {
      final ax = axes[axis], ay = axes[axis + 1], az = axes[axis + 2];
      final length = math.sqrt(ax * ax + ay * ay + az * az);
      // A box without thickness this way: the distance along it is unknown.
      if (length == 0) continue;
      final beyond = (dx * ax + dy * ay + dz * az).abs() / length - length;
      if (beyond > 0) sum += beyond * beyond;
    }
    return math.sqrt(sum);
  }

  @override
  bool isAt(double latitude, double longitude) {
    final (from, way) = TileVolume._lineAt(latitude, longitude);
    // The part of the line that is between both sides of the box, for one
    // pair of sides after the other.
    var enter = 0.0, leave = 1.0;
    for (var axis = 0; axis < 9; axis += 3) {
      var length = 0.0, start = 0.0, along = 0.0;
      for (var i = 0; i < 3; i++) {
        final a = axes[axis + i];
        length += a * a;
        start += a * (from[i] - center[i]);
        along += a * way[i];
      }
      length = math.sqrt(length);
      // A box without thickness this way: where it ends is unknown.
      if (length == 0) continue;
      start /= length;
      along /= length;
      final reach = length + 1;
      if (along.abs() < 1e-9) {
        if (start.abs() > reach) return false;
        continue;
      }
      final a = (-reach - start) / along, b = (reach - start) / along;
      enter = math.max(enter, math.min(a, b));
      leave = math.min(leave, math.max(a, b));
    }
    return enter <= leave;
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
  double distanceTo(double x, double y, double z) {
    final (lat, lon, h) = Wgs84.toGeodetic(x, y, z);
    // The longitude nearest to the region, around the globe either way.
    var longitude = lon;
    while (longitude < west) {
      longitude += 2 * math.pi;
    }
    if (longitude > east) {
      final before = west - (longitude - 2 * math.pi);
      longitude = before < longitude - east ? west : east;
    }
    final (nx, ny, nz) = Wgs84.toEcef(
      lat.clamp(south, north),
      longitude,
      h.clamp(minHeight, maxHeight),
    );
    final dx = x - nx, dy = y - ny, dz = z - nz;
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }

  @override
  bool isAt(double latitude, double longitude) {
    // A meter, in radians.
    const margin = 1 / Wgs84.a;
    if (latitude < south - margin || latitude > north + margin) return false;
    final aside = margin / math.max(math.cos(latitude), 0.01);
    // The first place of this longitude that is not west of the region.
    const turn = 2 * math.pi;
    final beyond = (longitude - west + aside) % turn;
    return beyond <= east - west + 2 * aside;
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

  @override
  double distanceTo(double x, double y, double z) {
    final dx = x - this.x, dy = y - this.y, dz = z - this.z;
    return math.max(math.sqrt(dx * dx + dy * dy + dz * dz) - radius, 0);
  }

  @override
  bool isAt(double latitude, double longitude) {
    final (from, way) = TileVolume._lineAt(latitude, longitude);
    final [dx, dy, dz] = way;
    final fx = x - from[0], fy = y - from[1], fz = z - from[2];
    final nearest =
        ((fx * dx + fy * dy + fz * dz) / (dx * dx + dy * dy + dz * dz)).clamp(
          0.0,
          1.0,
        );
    return distanceTo(
          from[0] + dx * nearest,
          from[1] + dy * nearest,
          from[2] + dz * nearest,
        ) <=
        1;
  }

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
  Uri subtreeUri(int level, int x, int y, int z) => resolveTileUri(
    base,
    fillTileTemplate(tiling.subtreeUriTemplate, level, x, y, z),
  );

  /// The address of content number [content] of a tile.
  Uri contentUri(int content, int level, int x, int y, int z) => resolveTileUri(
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
       depth = parent == null ? 0 : parent.depth + 1,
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
      contentUris.add(resolveTileUri(base, uri));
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
  ) : depth = parent.depth + 1,
      _statedError = set.rootGeometricError / (1 << level),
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

  /// How many tiles are above this one, nested tilesets included.
  final int depth;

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

  /// Scene units per meter at the tile (the Mercator stretch): what
  /// heights are multiplied with, here as everywhere on the map.
  double unitsPerMeter = 1;

  /// Scene units per meter towards the east and towards the north at the
  /// tile. Web Mercator takes the Earth for a sphere, so on the real,
  /// flattened one the two differ from each other and from
  /// [unitsPerMeter], by up to 0.7 %: enough to pull neighboring tiles
  /// apart when it is left out.
  double eastUnitsPerMeter = 1, northUnitsPerMeter = 1;

  /// The radius in meters above which a tile is drawn [isProjected].
  static const double projectedRadius = 2500;

  /// Whether the tile is too large to be put on the map as one stiff piece:
  /// the map is flat and stretched towards the poles, the tile is a piece of
  /// a round Earth. Each corner of its models is put where the map has that
  /// place instead.
  bool get isProjected => radius > projectedRadius;

  /// Where the point ([x], [y], [z]) of this tile's local scene frame (see
  /// [ecefToLocalScene]) is on the map, in the same frame: `x` east and `z`
  /// north of the tile's middle as the map has them, `y` its height.
  (double, double, double) projectLocal(double x, double y, double z) =>
      projection.project(x, y, z);

  /// [projectLocal] without the tile, for another isolate.
  LocalProjection get projection => LocalProjection._(this);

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

  /// About how much memory the models of the tile take on the GPU.
  int gpuBytes = 0;

  /// Whether the tile stays loaded however long it has not been drawn.
  bool pinned = false;

  /// Whether the glTF models of the tile have z up instead of y: what its
  /// tileset says (`asset.gltfUpAxis`), or else the one that refers to it.
  bool get gltfIsZUp => _gltfIsZUp ?? parent?.gltfIsZUp ?? false;
  bool? _gltfIsZUp;

  /// Whether the server has no content for the tile, or none that can be
  /// read: the tile counts as [Tile3DState.ready], with nothing to show.
  bool isMissing = false;

  /// Whether the tile is missing and has no tiles below that could show
  /// something instead.
  bool get isEmptyLeaf => isMissing && children.isEmpty;

  /// Whose data the tile's models show (their `asset.copyright`).
  List<String> copyrights = const [];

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
    final cosLat = math.max(math.cos(lat), 0.01);
    unitsPerMeter = 1 / cosLat;
    // The radii of the ellipsoid's curvature across and along the
    // meridian, at the height of the tile: how many meters a step in
    // longitude or latitude is.
    final s = 1 - Wgs84.e2 * math.sin(lat) * math.sin(lat);
    final above = h.clamp(-10000.0, 100000.0);
    final across = Wgs84.a / math.sqrt(s) + above;
    final along = Wgs84.a * (1 - Wgs84.e2) / (s * math.sqrt(s)) + above;
    eastUnitsPerMeter = WebMercator.earthRadius / (across * cosLat);
    northUnitsPerMeter = WebMercator.earthRadius / (along * cosLat);
  }

  /// The matrix that takes a model of this tile to its local scene frame; see
  /// [TileFrame.modelToLocalScene]. [toLocal] is [ecefToLocalScene] when the
  /// caller has it already.
  Float64List modelToLocalScene({
    Float64List? toLocal,
    List<double>? rtcCenter,
    Float64List? instance,
    List<double>? gltfOffset,
    bool mirrored = true,
  }) => TileFrame(this, toLocal: toLocal).modelToLocalScene(
    rtcCenter: rtcCenter,
    instance: instance,
    gltfOffset: gltfOffset,
    mirrored: mirrored,
  );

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
    final kEast = eastUnitsPerMeter, kNorth = northUnitsPerMeter;
    // Rows are east, up, north: scene x, y, z.
    final rotation = Float64List(16)
      ..[0] = ex * kEast
      ..[4] = ey * kEast
      ..[8] = ez * kEast
      ..[1] = ux * k
      ..[5] = uy * k
      ..[9] = uz * k
      ..[2] = nx * kNorth
      ..[6] = ny * kNorth
      ..[10] = nz * kNorth
      ..[15] = 1;
    return Mat4d.multiply(
      rotation,
      Mat4d.translation(-centerX, -centerY, -centerZ),
    );
  }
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
  final asset = json['asset'];
  final upAxis = asset is Map ? asset['gltfUpAxis'] : null;
  return Tile3D.fromJson(
    root,
    base,
    parentTransform: parentTransform ?? Mat4d.identity(),
    parentAdditive: parentAdditive,
    parent: parent,
  ).._gltfIsZUp = upAxis == null ? null : '$upAxis'.toUpperCase() == 'Z';
}

/// How the content of a tile gets to its local scene frame. Numbers only, so
/// it can go to another isolate.
class TileFrame {
  /// The way of the content of [tile]. [toLocal] is
  /// [Tile3D.ecefToLocalScene] when the caller has it already.
  TileFrame(Tile3D tile, {Float64List? toLocal})
    : _toScene = Mat4d.multiply(
        toLocal ?? tile.ecefToLocalScene,
        tile.transform,
      ),
      _gltfIsZUp = tile.gltfIsZUp,
      projection = tile.isProjected ? tile.projection : null;

  final Float64List _toScene;
  final bool _gltfIsZUp;

  /// Puts every point where the map has it, for a tile that is
  /// [Tile3D.isProjected]; null for others.
  final LocalProjection? projection;

  // glTF is y-up, 3D Tiles is z-up: (x, y, z) -> (x, -z, y).
  static final Float64List _yUpToZUp = Float64List(16)
    ..[0] = 1
    ..[6] = 1
    ..[9] = -1
    ..[15] = 1;

  // The glTF importer mirrors z to enter the engine's left-handed space;
  // this undoes it, because the tile matrix does the whole conversion.
  static final Float64List _unmirror = Mat4d.identity()..[10] = -1;

  /// The matrix that takes the coordinates of the tile to its local scene
  /// frame, moved by [rtcCenter] first.
  Float64List contentToLocalScene({List<double>? rtcCenter}) =>
      rtcCenter == null
      ? _toScene
      : Mat4d.multiply(
          _toScene,
          Mat4d.translation(rtcCenter[0], rtcCenter[1], rtcCenter[2]),
        );

  /// The matrix that takes a model of the tile, as the glTF importer hands
  /// it over (z mirrored), to the tile's local scene frame.
  ///
  /// [rtcCenter] is the model's offset in the tile's coordinates, [instance]
  /// the placement of one copy of an instanced model, and [gltfOffset] what was
  /// taken off the model's root nodes (in its own coordinates). With
  /// [mirrored] false the model is taken as its file has it.
  ///
  /// Everything is multiplied in double precision; the result holds small
  /// numbers only, which 32 bits keep exactly enough.
  Float64List modelToLocalScene({
    List<double>? rtcCenter,
    Float64List? instance,
    List<double>? gltfOffset,
    bool mirrored = true,
  }) {
    var matrix = contentToLocalScene(rtcCenter: rtcCenter);
    if (instance != null) matrix = Mat4d.multiply(matrix, instance);
    if (!_gltfIsZUp) matrix = Mat4d.multiply(matrix, _yUpToZUp);
    if (gltfOffset != null) {
      // What was taken off the model's root nodes, back in full precision.
      matrix = Mat4d.multiply(
        matrix,
        Mat4d.translation(gltfOffset[0], gltfOffset[1], gltfOffset[2]),
      );
    }
    return mirrored ? Mat4d.multiply(matrix, _unmirror) : matrix;
  }
}

/// Puts points of a large tile where the map has them; see
/// [Tile3D.projectLocal]. Numbers only, so it can go to another isolate.
class LocalProjection {
  LocalProjection._(Tile3D tile)
    : latitude = tile.latitude,
      longitude = tile.longitude,
      height = tile.height,
      centerX = tile.centerX,
      centerY = tile.centerY,
      centerZ = tile.centerZ,
      mercatorX = tile.mercatorX,
      mercatorY = tile.mercatorY,
      unitsPerMeter = tile.unitsPerMeter,
      eastUnitsPerMeter = tile.eastUnitsPerMeter,
      northUnitsPerMeter = tile.northUnitsPerMeter;

  /// The place of the tile's middle; see the fields of [Tile3D].
  final double latitude, longitude, height;

  /// The same in ECEF meters.
  final double centerX, centerY, centerZ;

  /// The same in normalized Web Mercator.
  final double mercatorX, mercatorY;

  /// The scale of the map there.
  final double unitsPerMeter, eastUnitsPerMeter, northUnitsPerMeter;

  /// Where the point ([x], [y], [z]) of the tile's local scene frame is on
  /// the map.
  (double, double, double) project(double x, double y, double z) {
    final sinLat = math.sin(latitude), cosLat = math.cos(latitude);
    final sinLon = math.sin(longitude), cosLon = math.cos(longitude);
    final k = unitsPerMeter;
    final e = x / eastUnitsPerMeter, u = y / k, n = z / northUnitsPerMeter;
    // Back to ECEF: along east, up and north from the center.
    final px =
        centerX + e * -sinLon + u * cosLat * cosLon + n * -sinLat * cosLon;
    final py =
        centerY + e * cosLon + u * cosLat * sinLon + n * -sinLat * sinLon;
    final pz = centerZ + u * sinLat + n * cosLat;
    final (lat, lon, h) = Wgs84.toGeodetic(px, py, pz);
    final limit = WebMercator.maxLatitude * math.pi / 180;
    final clamped = lat.clamp(-limit, limit);
    var dx = WebMercator.xFromLng(lon * 180 / math.pi) - mercatorX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    final dy = WebMercator.yFromLat(clamped * 180 / math.pi) - mercatorY;
    return (
      dx * WebMercator.worldSize,
      h / math.max(math.cos(clamped), 0.01) - height * k,
      -dy * WebMercator.worldSize,
    );
  }
}
