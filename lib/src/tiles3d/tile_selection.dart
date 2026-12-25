import 'dart:math' as math;

import '../camera/map_viewport.dart';
import '../geo/web_mercator.dart';
import 'ecef.dart';
import 'tileset.dart';

/// Something to download for a tile.
class TileRequest {
  /// Creates a request for the content of [tile], or for its subtree file.
  TileRequest(
    this.tile,
    this.distance, {
    this.subtree = false,
    this.first = false,
  });

  /// The tile.
  final Tile3D tile;

  /// How far the tile is from the eye, in meters.
  final double distance;

  /// Whether the tile's subtree file is wanted rather than its content.
  final bool subtree;

  /// Whether the request goes before the models: a part of the tile tree,
  /// without which nothing below it can be chosen.
  final bool first;
}

/// Where the point ([x], [y], [z]) of the scene goes when it is moved along
/// the line of sight to [times] its distance from the eye: it is seen in the
/// same place, behind everything between the two.
(double, double, double) movedBehind(
  MapViewport viewport,
  double x,
  double y,
  double z,
  double times,
) => (
  viewport.eyeX + (x - viewport.eyeX) * times,
  viewport.eyeY + (y - viewport.eyeY) * times,
  viewport.eyeZ + (z - viewport.eyeZ) * times,
);

/// Chooses, for one view of the map, the tiles of a tileset to draw and the
/// ones to download.
class TileSelection {
  /// A tile that stands in for its children while they load is only fetched
  /// when it is this many times finer than the one already standing in.
  static const double standInStep = 4;

  /// The tiles to draw, after [select].
  final List<Tile3D> visible = [];

  /// Those of [visible] that are only there for what is missing of the finer
  /// tiles in their place, which are drawn as well: they belong behind these,
  /// at so many times their distance from the eye ([movedBehind]).
  final Map<Tile3D, double> behind = {};

  /// What to download, after [select]; most wanted first after
  /// [sortRequests].
  final List<TileRequest> requests = [];

  /// The coarsest tile, by its error in meters, that is still good enough to
  /// tell the height of the ground in this view.
  double groundTolerance = double.infinity;

  /// The loaded tiles under the middle of the view that tell the height of
  /// the ground there, after [probe].
  final List<Tile3D> ground = [];

  // The middle of the view, in radians.
  double _centerLatitude = 0, _centerLongitude = 0;

  late MapViewport _viewport;
  double _maximumError = 16;
  double _heightOffset = 0;
  int _frame = 0;
  double _clock = 0;
  bool Function(Tile3D tile)? _mayStandBehind;

  // The point the camera looks at and the eye, in ECEF meters, and how far
  // around the first anything is drawn: large tiles are chosen on the globe
  // they are made for, not on the map.
  double _targetX = 0, _targetY = 0, _targetZ = 0;
  double _eyeX = 0, _eyeY = 0, _eyeZ = 0;
  double _reach = 0;

  /// Starts the choice for [viewport]: a tile is refined while its error is
  /// larger than [maximumScreenSpaceError] logical pixels on screen. Tiles
  /// in view are stamped with [frame]; failed ones are asked for again once
  /// [clock] has passed their `retryAt`.
  ///
  /// While finer tiles load, a coarse one is drawn in their place. The finer
  /// ones that are there already are drawn with it when [mayStandBehind] says
  /// that the coarse one can be put behind them (see [behind]), and wait for
  /// the others when not.
  void begin(
    MapViewport viewport, {
    required double maximumScreenSpaceError,
    double heightOffset = 0,
    int frame = 0,
    double clock = 0,
    bool Function(Tile3D tile)? mayStandBehind,
  }) {
    visible.clear();
    behind.clear();
    requests.clear();
    _viewport = viewport;
    _maximumError = maximumScreenSpaceError;
    _heightOffset = heightOffset;
    _frame = frame;
    _clock = clock;
    _mayStandBehind = mayStandBehind;
    _locate(viewport);
  }

  /// Chooses among the tiles under [root]. Returns whether everything the
  /// view asks for is loaded.
  bool select(Tile3D root) {
    final complete = _select(root, double.infinity);
    if (behind.isNotEmpty) _spreadBehind();
    return complete;
  }

  /// Gives the tiles of [behind] their distance: the coarser, the further. A
  /// coarse surface may lie well above the fine one, so none is close behind,
  /// and none so far that it would be beyond the far plane, which is half
  /// again as far as the view reaches.
  void _spreadBehind() {
    final tiles = behind.keys.toList()
      ..sort((a, b) => a.geometricError.compareTo(b.geometricError));
    final errors = {for (final tile in tiles) tile.geometricError}.length;
    const nearest = 1.15, furthest = 1.45;
    var rank = 0;
    for (final (index, tile) in tiles.indexed) {
      if (index == 0 || tile.geometricError > tiles[index - 1].geometricError) {
        rank++;
      }
      behind[tile] = nearest + (furthest - nearest) * rank / errors;
    }
  }

  /// Looks for the ground under the middle of the view: follows the tree
  /// under [root] straight down at that place, whatever the camera sees, to
  /// the first tiles fine enough to tell the height ([groundTolerance]), or
  /// to the finest there are. The loaded ones go to [ground], the others
  /// are asked for.
  ///
  /// The tiles on screen cannot be relied on for this: a camera that does
  /// not know the height of the ground yet may sit inside a mountain and
  /// see nothing at all.
  void probe(Tile3D root) {
    ground.clear();
    _probe(root);
  }

  void _probe(Tile3D tile) {
    final volume = tile.volume;
    if (volume != null && !volume.isAt(_centerLatitude, _centerLongitude)) {
      return;
    }
    tile.lastUsedFrame = _frame;
    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      if (tile.subtreeState != Tile3DState.failed || _clock >= tile.retryAt) {
        requests.add(TileRequest(tile, 0, subtree: true, first: true));
      }
      return;
    }
    if (tile.hasExternalTileset) {
      if (tile.state != Tile3DState.ready) {
        _request(tile, 0, first: true);
        return;
      }
      tile.children.forEach(_probe);
      return;
    }
    final fine = tile.geometricError <= groundTolerance;
    if (tile.hasContent && (fine || tile.children.isEmpty)) {
      if (tile.state == Tile3DState.ready) {
        if (tile.node != null) ground.add(tile);
      } else {
        _request(tile, 0, first: true);
      }
    }
    if (!fine) tile.children.forEach(_probe);
  }

  /// Puts [requests] in the order to serve them: the tree before the
  /// models, then coarse before fine, then near before far.
  void sortRequests() {
    requests.sort((a, b) {
      if (a.first != b.first) return a.first ? -1 : 1;
      final depth = a.tile.depth.compareTo(b.tile.depth);
      return depth != 0 ? depth : a.distance.compareTo(b.distance);
    });
  }

  /// Works out where the camera of [viewport] is on the globe.
  void _locate(MapViewport viewport) {
    final center = viewport.camera.center.wrapped;
    final lat = center.latitude * math.pi / 180;
    _centerLatitude = lat;
    _centerLongitude = center.longitude * math.pi / 180;
    final k = 1 / math.max(math.cos(lat), 0.01);
    final offset = _heightOffset;
    final target = Wgs84.toEcef(
      lat,
      center.longitude * math.pi / 180,
      viewport.centerElevation / k - offset,
    );
    _targetX = target.$1;
    _targetY = target.$2;
    _targetZ = target.$3;
    final eyeLat =
        WebMercator.latFromY(
          (viewport.centerY - viewport.eyeZ / WebMercator.worldSize).clamp(
            0.0,
            1.0,
          ),
        ) *
        math.pi /
        180;
    final eyeLon =
        WebMercator.lngFromX(
          viewport.centerX + viewport.eyeX / WebMercator.worldSize,
        ) *
        math.pi /
        180;
    final eye = Wgs84.toEcef(
      eyeLat,
      eyeLon,
      viewport.eyeY * math.max(math.cos(eyeLat), 0.01) - offset,
    );
    _eyeX = eye.$1;
    _eyeY = eye.$2;
    _eyeZ = eye.$3;
    _reach = math.max(viewport.farDistance, viewport.distance) * 1.5 / k;
    // Three levels coarser than what the view asks for.
    groundTolerance = _maximumError * 8 * viewport.unitsPerPixel / k;
  }

  /// Whether [tile] lies wholly on the side of the globe that is turned
  /// away from the camera.
  bool _onFarSide(Tile3D tile) {
    final globe = _viewport.globe;
    if (globe.mix < 0.7) return false;
    var dx = tile.mercatorX - _viewport.centerX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    final (east, up, north) = globe.direction(
      dx * WebMercator.worldSize,
      -(tile.mercatorY - _viewport.centerY) * WebMercator.worldSize,
    );
    final r = globe.radius;
    final facing =
        east * (_viewport.eyeX - r * east) +
        up * (_viewport.eyeY - (r * up - r)) +
        north * (_viewport.eyeZ - r * north);
    // As far behind the edge of the globe as the tile reaches towards it.
    return facing < -tile.radius / Wgs84.a * (r + _viewport.distance);
  }

  void _request(Tile3D tile, double distance, {bool first = false}) {
    if (tile.state == Tile3DState.failed && _clock < tile.retryAt) return;
    requests.add(TileRequest(tile, distance, first: first));
  }

  /// Chooses what to draw in the subtree of [tile]. Returns whether the
  /// subtree has everything it wants to show; a parent that replaces its
  /// children stays on screen until they do.
  ///
  /// [fallbackError] is the size on screen of the error of the tile that is
  /// drawn while this subtree loads: infinite when there is none.
  bool _select(Tile3D tile, double fallbackError) {
    final double meters;
    final volume = tile.volume;
    if (tile.isProjected && volume != null) {
      // A large tile, on the globe: in view when it comes near the point
      // the camera looks at,
      if (volume.distanceTo(_targetX, _targetY, _targetZ) > _reach) return true;
      // and, unless it spans a good part of the Earth, when the place the
      // map gives it is on screen. On the globe that place is elsewhere:
      // there only the far side is left out.
      final globe = _viewport.globe;
      if (!globe.isFlat) {
        if (tile.radius < 1.5e6 && _onFarSide(tile)) return true;
      } else if (tile.radius < 1.5e6) {
        var dx = tile.mercatorX - _viewport.centerX;
        if (dx > 0.5) dx -= 1;
        if (dx < -0.5) dx += 1;
        // The map stretches the far side of a tile more than its middle.
        final edge = math.min(
          tile.latitude.abs() + tile.radius / Wgs84.a,
          WebMercator.maxLatitude * math.pi / 180,
        );
        if (!_viewport.isSphereVisible(
          dx * WebMercator.worldSize,
          (tile.height.clamp(-1000.0, 9000.0) + _heightOffset) *
              tile.unitsPerMeter,
          -(tile.mercatorY - _viewport.centerY) * WebMercator.worldSize,
          tile.radius / math.max(math.cos(edge), 0.01) * 1.15,
        )) {
          return true;
        }
      }
      meters = math.max(volume.distanceTo(_eyeX, _eyeY, _eyeZ), 1e-3);
    } else {
      var dx = tile.mercatorX - _viewport.centerX;
      if (dx > 0.5) dx -= 1;
      if (dx < -0.5) dx += 1;
      final x = dx * WebMercator.worldSize;
      final y = (tile.height + _heightOffset) * tile.unitsPerMeter;
      final z = -(tile.mercatorY - _viewport.centerY) * WebMercator.worldSize;
      final radius = tile.radius * tile.unitsPerMeter;
      if (!_viewport.isSphereVisible(x, y, z, radius)) return true;
      final away = _viewport.distanceTo(x, y, z) - radius;
      // Beyond where the map ends.
      if (away > _viewport.farDistance * 1.5) return true;
      meters = math.max(away, 1e-3) / tile.unitsPerMeter;
    }
    tile.lastUsedFrame = _frame;

    // The size on screen, in logical pixels, of this tile's error.
    final error =
        tile.geometricError *
        _viewport.size.height /
        (2 * meters * math.tan(MapViewport.fieldOfView / 2));

    // A tile that asks for the camera to be near (`viewerRequestVolume`).
    final request = tile.requestVolume;
    if (request != null) {
      var dx = request.mercatorX - _viewport.centerX;
      if (dx > 0.5) dx -= 1;
      if (dx < -0.5) dx += 1;
      final away = _viewport.distanceTo(
        dx * WebMercator.worldSize,
        (request.height + _heightOffset) * request.unitsPerMeter,
        -(request.mercatorY - _viewport.centerY) * WebMercator.worldSize,
      );
      if (away > request.radius * request.unitsPerMeter) return true;
    }

    // An implicit tile whose part of the tree is not known yet.
    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      if (tile.subtreeState != Tile3DState.failed || _clock >= tile.retryAt) {
        requests.add(TileRequest(tile, meters, subtree: true, first: true));
      }
      return false;
    }

    if (tile.hasExternalTileset) {
      if (tile.state != Tile3DState.ready) {
        _request(tile, meters, first: true);
        return false;
      }
      var ready = true;
      for (final child in tile.children) {
        if (!_select(child, fallbackError)) ready = false;
      }
      return ready;
    }

    final hasContent = tile.hasContent;
    final loaded = hasContent && tile.state == Tile3DState.ready;
    final selfReady = !hasContent || loaded;
    void showSelf() {
      if (!hasContent) return;
      if (loaded) {
        if (tile.node != null) visible.add(tile);
      } else {
        _request(tile, meters);
      }
    }

    final refine = tile.children.isNotEmpty && error > _maximumError;
    if (!refine) {
      showSelf();
      return selfReady;
    }
    if (tile.additive) {
      showSelf();
      var childrenReady = true;
      for (final child in tile.children) {
        if (!_select(child, fallbackError)) childrenReady = false;
      }
      // Its children add detail to what it shows; without that they are all
      // there is.
      return hasContent ? loaded : childrenReady;
    }

    // Replacement: the children stand in for this tile once all of them
    // are ready; until then this tile stays.
    final mark = visible.length;
    var childrenReady = true;
    for (final child in tile.children) {
      if (!_select(child, loaded ? error : fallbackError)) {
        childrenReady = false;
      }
    }
    // A child that is missing does not keep the others from being shown.
    // When there is nothing but such children, the tile itself is the best
    // there is.
    if (childrenReady &&
        (!hasContent || !tile.children.every((c) => c.isEmptyLeaf))) {
      return true;
    }
    if (loaded) {
      if (tile.node == null || !(_mayStandBehind?.call(tile) ?? false)) {
        for (var i = mark; i < visible.length; i++) {
          behind.remove(visible[i]);
        }
        visible.length = mark;
      } else if (visible.length > mark) {
        behind[tile] = 1;
      }
      if (tile.node != null) visible.add(tile);
      return true;
    }
    // Not every level on the way down is worth a download: only one that
    // is clearly finer than what is on screen meanwhile.
    if (hasContent && (childrenReady || fallbackError > error * standInStep)) {
      _request(tile, meters);
    }
    return false;
  }
}
