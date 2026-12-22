import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../camera/map_viewport.dart';
import 'label_atlas.dart';

/// Labels that the map's placement shows and hides: the labels of one tile
/// on the GPU (`LabelSet`), or any other group of labels a layer draws.
abstract interface class PlaceableLabels {
  /// The labels, most important first.
  List<LabelSprite> get sprites;

  /// Per label: 1 when placement shows it, else 0. Written by the placer,
  /// which then calls [placed]. Labels that overlap freely may be 1 out of
  /// view and without a picture too: [LabelPlacer.measure] tells whether
  /// one is seen.
  Uint8List get shown;

  /// Whether every label shows wherever it is (`LabelSprite.overlap`), as
  /// markers do: only those labels are looked at that keep others away.
  bool get overlapsFreely;

  /// Tells the labels that [shown] was decided again.
  void placed();

  /// Moves every label's opacity toward its [shown] state. Returns whether
  /// any label is still fading.
  bool advance(double deltaSeconds);
}

/// The labels of one tile and where that tile is in the scene.
class PlacedTile {
  /// Creates a placement input.
  PlacedTile(this.labels, this.originX, this.originZ);

  /// The tile's labels.
  final PlaceableLabels labels;

  /// The scene position of the tile's center: the label positions are
  /// relative to it.
  final double originX, originZ;
}

/// The labels one layer of a map shows in a frame, for the placement that
/// the map does for all its layers together ([LabelPlacement]).
///
/// The map empties it before the layer's frame, the layer [add]s the labels
/// it draws in that frame, and after the frames of all layers the map
/// decides which labels show and fades them toward that.
class LayerLabels {
  /// Creates the labels of a layer. With [givesWay] they are placed after
  /// those of every other layer.
  LayerLabels({this.givesWay = false});

  /// Whether these labels give way to those of every other layer, wherever
  /// the layer is in the map's list: they take only the room that the others
  /// leave, and keep none of it from them. The heights of contour lines do,
  /// as on a printed map; their lines must lie over the map below them.
  final bool givesWay;

  final _tiles = <PlacedTile>[];

  // The groups of labels and the version of the last placement.
  List<PlaceableLabels> _placedSets = const [];
  int _version = 0;
  int _placedVersion = -1;

  /// The labels handed in for this frame, in the order they were added.
  List<PlacedTile> get tiles => _tiles;

  /// Forgets the labels of the last frame. The map calls it before the
  /// layer's frame.
  void begin() => _tiles.clear();

  /// Hands in [labels] for this frame. Their positions are relative to
  /// ([originX], [originZ]) in the scene, the center of their tile.
  void add(PlaceableLabels labels, double originX, double originZ) =>
      _tiles.add(PlacedTile(labels, originX, originZ));

  /// Tells the placement that labels already handed in have changed in
  /// place: they stand at other heights, or a group that is updated in place
  /// holds other labels. Groups that come or go are noticed without it.
  void changed() => _version++;

  /// Whether the labels differ from those of the last placement.
  bool get hasChanged {
    if (_version != _placedVersion || _placedSets.length != _tiles.length) {
      return true;
    }
    for (var i = 0; i < _tiles.length; i++) {
      if (!identical(_placedSets[i], _tiles[i].labels)) return true;
    }
    return false;
  }

  void _wasPlaced() {
    _placedVersion = _version;
    _placedSets = [for (final tile in _tiles) tile.labels];
  }

  /// Moves the opacity of every label toward what the placement decided.
  /// Returns whether any label is still fading.
  bool advance(double deltaSeconds) {
    if (_tiles.isEmpty) return false;
    var fading = false;
    // A group drawn in two copies of the world is faded once.
    final seen = HashSet<PlaceableLabels>.identity();
    for (final tile in _tiles) {
      if (seen.add(tile.labels) && tile.labels.advance(deltaSeconds)) {
        fading = true;
      }
    }
    return fading;
  }
}

/// Places the labels of all layers of a map together, frame after frame:
/// at once when labels or layers came, went or changed, and when the view
/// changed, but then not more often than the eye can follow.
class LabelPlacement {
  final LabelPlacer _placer = LabelPlacer();

  // Seconds between two placements while only the view changes.
  static const double _interval = 0.08;

  double _clock = 0;
  double _lastPlacement = double.negativeInfinity;
  Object? _lastView;
  List<LayerLabels> _lastLayers = const [];

  /// How often the labels were placed, for tests.
  @visibleForTesting
  int get placements => _placements;
  int _placements = 0;

  /// Places the labels of [layers] (those of the map's layers, the top one
  /// first) as seen through [viewport] when something changed, and fades
  /// every label toward its new state.
  ///
  /// Returns whether the labels need another frame: some are still fading,
  /// or the view changed too recently to place them again.
  bool frame(
    List<LayerLabels> layers,
    MapViewport viewport,
    double deltaSeconds,
  ) {
    _clock += deltaSeconds;
    var any = false;
    var changed = layers.length != _lastLayers.length;
    for (var i = 0; i < layers.length; i++) {
      final layer = layers[i];
      if (layer.tiles.isNotEmpty) any = true;
      if (!changed && (!identical(layer, _lastLayers[i]) || layer.hasChanged)) {
        changed = true;
      }
    }
    var waiting = false;
    if (any) {
      final view = (viewport.camera, viewport.size, viewport.padding);
      if (changed ||
          (view != _lastView && _clock - _lastPlacement > _interval)) {
        _placer.place(layers, viewport);
        _placements++;
        _lastPlacement = _clock;
        _lastView = view;
        _lastLayers = List.of(layers);
        for (final layer in layers) {
          layer._wasPlaced();
        }
      } else if (view != _lastView) {
        waiting = true;
      }
    }
    var fading = false;
    for (final layer in layers) {
      if (layer.advance(deltaSeconds)) fading = true;
    }
    return waiting || fading;
  }
}

class _Item {
  _Item(this.labels, this.index, this.sprite, this.boxes, this.center);

  final PlaceableLabels labels;
  final int index;
  final LabelSprite sprite;

  /// Screen rectangles as left, top, right, bottom quadruples.
  final List<double> boxes;
  final Offset center;
}

/// Chooses which labels to show so that none overlap: the labels of the
/// upper layers claim their space on screen first, and within a layer the
/// most important labels.
class LabelPlacer {
  static const double _cell = 40;

  /// Sets `shown` for every label of [layers] (the top layer first) as seen
  /// through [viewport].
  ///
  /// The layers take turns from the top down, so the labels of an upper
  /// layer win; layers whose labels give way ([LayerLabels.givesWay]) come
  /// after all the others. Within a layer labels take turns by rank. A
  /// label that shows wherever it is (a marker, `SymbolStyle.allowOverlap`)
  /// still keeps the labels after it away, and a label that ignores
  /// placement (`SymbolStyle.ignorePlacement`) keeps none away. The same
  /// name close by is left out only within one layer.
  void place(List<LayerLabels> layers, MapViewport viewport) {
    final ordered = [
      for (final layer in layers)
        if (!layer.givesWay && layer.tiles.isNotEmpty) layer,
      for (final layer in layers)
        if (layer.givesWay && layer.tiles.isNotEmpty) layer,
    ];
    if (ordered.isEmpty) return;
    final width = viewport.size.width, height = viewport.size.height;

    // The labels of each layer that are in view, in the order they take
    // their turns, and whether any of them has to find room.
    final turns = <List<_Item>?>[];
    final findsRoom = <bool>[];
    for (final layer in ordered) {
      if (layer.tiles.every((tile) => tile.labels.overlapsFreely)) {
        // Markers: they show anyway, in any order.
        turns.add(null);
        findsRoom.add(false);
        continue;
      }
      final items = <_Item>[];
      var any = false;
      for (final tile in layer.tiles) {
        final labels = tile.labels;
        labels.shown.fillRange(0, labels.shown.length, 0);
        final sprites = labels.sprites;
        for (var i = 0; i < sprites.length; i++) {
          final s = sprites[i];
          final measured = measure(s, tile.originX, tile.originZ, viewport);
          if (measured == null) continue;
          if (!s.overlap) any = true;
          items.add(_Item(labels, i, s, measured.boxes, measured.center));
        }
      }
      items.sort((a, b) {
        final byRank = a.sprite.rank.compareTo(b.sprite.rank);
        return byRank != 0 ? byRank : a.sprite.text.compareTo(b.sprite.text);
      });
      turns.add(items);
      findsRoom.add(any);
    }
    // Labels that show wherever they are claim their space only when labels
    // after them have to find room: markers over a map without names cost
    // nothing more.
    final roomAfter = List<bool>.filled(turns.length, false);
    for (var i = turns.length - 2; i >= 0; i--) {
      roomAfter[i] = roomAfter[i + 1] || findsRoom[i + 1];
    }

    final columns = (width / _cell).ceil() + 1;
    final rows = (height / _cell).ceil() + 1;
    final grid = List<Float64List?>.filled(columns * rows, null);
    final counts = Int32List(columns * rows);

    bool collides(List<double> boxes) {
      for (var b = 0; b < boxes.length; b += 4) {
        final l = boxes[b],
            t = boxes[b + 1],
            r = boxes[b + 2],
            bt = boxes[b + 3];
        final c0 = (l / _cell).floor().clamp(0, columns - 1);
        final c1 = (r / _cell).floor().clamp(0, columns - 1);
        final r0 = (t / _cell).floor().clamp(0, rows - 1);
        final r1 = (bt / _cell).floor().clamp(0, rows - 1);
        for (var row = r0; row <= r1; row++) {
          for (var column = c0; column <= c1; column++) {
            final cell = row * columns + column;
            final list = grid[cell];
            if (list == null) continue;
            final n = counts[cell] * 4;
            for (var k = 0; k < n; k += 4) {
              if (l < list[k + 2] &&
                  r > list[k] &&
                  t < list[k + 3] &&
                  bt > list[k + 1]) {
                return true;
              }
            }
          }
        }
      }
      return false;
    }

    void insertBox(double l, double t, double r, double bt) {
      // Out of view: nothing there looks for room.
      if (r < 0 || bt < 0 || l > width || t > height) return;
      final c0 = (l / _cell).floor().clamp(0, columns - 1);
      final c1 = (r / _cell).floor().clamp(0, columns - 1);
      final r0 = (t / _cell).floor().clamp(0, rows - 1);
      final r1 = (bt / _cell).floor().clamp(0, rows - 1);
      for (var row = r0; row <= r1; row++) {
        for (var column = c0; column <= c1; column++) {
          final cell = row * columns + column;
          var list = grid[cell];
          final n = counts[cell];
          if (list == null) {
            list = grid[cell] = Float64List(16);
          } else if (n * 4 == list.length) {
            list = grid[cell] = Float64List(list.length * 2)..setAll(0, list);
          }
          list[n * 4] = l;
          list[n * 4 + 1] = t;
          list[n * 4 + 2] = r;
          list[n * 4 + 3] = bt;
          counts[cell] = n + 1;
        }
      }
    }

    void insert(List<double> boxes) {
      for (var b = 0; b < boxes.length; b += 4) {
        insertBox(boxes[b], boxes[b + 1], boxes[b + 2], boxes[b + 3]);
      }
    }

    // Nothing hides a marker that is in view, and those out of view are
    // clipped anyway: no need to look at them one by one.
    final allSeen =
        viewport.terrain == null &&
        viewport.farDistance <= viewport.fadeDistance;

    void placeFreely(PlacedTile tile, bool claim) {
      final labels = tile.labels;
      final shown = labels.shown;
      shown.fillRange(0, shown.length, allSeen ? 1 : 0);
      if (allSeen && !claim) return;
      final sprites = labels.sprites;
      for (var i = 0; i < sprites.length; i++) {
        final s = sprites[i];
        final keepsRoom = claim && !s.ignorePlacement;
        if (allSeen) {
          if (!keepsRoom) continue;
          final icon = s.icon;
          if (s.angle == null && (icon == null || icon.isUpright)) {
            // What `measure` works out, without its lists.
            final x = tile.originX + s.x, z = tile.originZ + s.z;
            final screen = viewport.sceneToScreen(x, s.y, z);
            if (screen == null) continue;
            final k =
                0.5 + 0.5 * viewport.distance / viewport.depthOf(x, s.y, z);
            final pad = s.padding * k;
            if (s.hasBody) {
              insertBox(
                screen.dx - s.anchorX * k - pad,
                screen.dy - s.anchorY * k - pad,
                screen.dx + (s.width - s.anchorX) * k + pad,
                screen.dy + (s.height - s.anchorY) * k + pad,
              );
            }
            if (icon != null) {
              insertBox(
                screen.dx - icon.anchorX * k - pad,
                screen.dy - icon.anchorY * k - pad,
                screen.dx + (icon.width - icon.anchorX) * k + pad,
                screen.dy + (icon.height - icon.anchorY) * k + pad,
              );
            }
            continue;
          }
        }
        final measured = measure(s, tile.originX, tile.originZ, viewport);
        if (measured == null) continue;
        shown[i] = 1;
        if (keepsRoom) insert(measured.boxes);
      }
    }

    for (var layer = 0; layer < turns.length; layer++) {
      final items = turns[layer];
      if (items == null) {
        for (final tile in ordered[layer].tiles) {
          placeFreely(tile, roomAfter[layer]);
        }
        continue;
      }
      final markersClaim = findsRoom[layer] || roomAfter[layer];
      // Repeats of a name are looked for within the layer: a street name of
      // the base map must not hide the same name in data of the app.
      final sameName = <String, List<Offset>>{};
      for (final item in items) {
        final sprite = item.sprite;
        // A marker shows wherever it is.
        if (sprite.overlap) {
          item.labels.shown[item.index] = 1;
          if (markersClaim && !sprite.ignorePlacement) insert(item.boxes);
          continue;
        }
        // The same name again close by (a street crossing a tile edge, or
        // shown by two tiles) is noise.
        final text = sprite.text;
        final others = text.isEmpty ? null : sameName[text];
        if (others != null) {
          final reach = sprite.angle == null ? 90.0 : 220.0;
          if (others.any((o) => (o - item.center).distance < reach)) continue;
        }
        if (collides(item.boxes)) continue;
        if (!sprite.ignorePlacement) insert(item.boxes);
        if (text.isNotEmpty) (sameName[text] ??= []).add(item.center);
        item.labels.shown[item.index] = 1;
      }
    }
    for (final layer in ordered) {
      for (final tile in layer.tiles) {
        tile.labels.placed();
      }
    }
  }

  /// Whether the label [s] of a tile whose center is at ([originX],
  /// [originZ]) could be under [point] or within [slop] of it: a quick look
  /// at how far its anchor is, before [measure].
  static bool mayCover(
    LabelSprite s,
    double originX,
    double originZ,
    MapViewport viewport,
    Offset point,
    double slop,
  ) {
    if (s.angle != null) return true;
    final x = originX + s.x, z = originZ + s.z;
    final screen = viewport.sceneToScreen(x, s.y, z);
    if (screen == null) return false;
    final icon = s.icon;
    final depth = viewport.depthOf(x, s.y, z);
    if (depth <= 0) return false;
    // An icon on the ground is seen in perspective, up to twice as large as
    // its middle where it is close to the camera.
    final k =
        math.max(1.0, viewport.distance / depth) *
        (icon != null && icon.kind.liesOnGround ? 2 : 1);
    var reach = (s.width + s.height + s.anchorX.abs() + s.anchorY.abs());
    if (icon != null) reach = math.max(reach, icon.width + icon.height);
    reach = reach * k + slop;
    return (screen.dx - point.dx).abs() <= reach &&
        (screen.dy - point.dy).abs() <= reach;
  }

  /// Where the label [s] of a tile whose center is at ([originX],
  /// [originZ]) in the scene is on screen: the rectangles it covers (left,
  /// top, right, bottom, one after the other), its anchor, and for a label
  /// with an icon of its own ([LabelSprite.icon]) the corners of that icon
  /// as it is turned or lies on the ground (its rectangle is the last one).
  /// Null when it is not in view, hidden behind the ground, or too short to
  /// read.
  static ({List<double> boxes, Offset center, List<Offset>? icon})? measure(
    LabelSprite s,
    double originX,
    double originZ,
    MapViewport viewport,
  ) {
    final width = viewport.size.width, height = viewport.size.height;
    final x = originX + s.x, y = s.y, z = originZ + s.z;
    final depth = viewport.depthOf(x, y, z);
    if (depth <= 0 || depth > viewport.fadeDistance) return null;
    final screen = viewport.sceneToScreen(x, y, z);
    if (screen == null) return null;
    // Behind a mountain or a building of the ground: asked last, of the
    // labels that are in view at all, because it is the costly question.
    bool hidden() => viewport.isHiddenByTerrain(x, y, z);

    final angle = s.angle;
    if (angle == null) {
      // Matches the label material: half of the perspective shrink.
      final k = 0.5 + 0.5 * viewport.distance / depth;
      final pad = s.padding * k;
      final boxes = <double>[];
      if (s.hasBody) {
        boxes.addAll([
          screen.dx - s.anchorX * k - pad,
          screen.dy - s.anchorY * k - pad,
          screen.dx + (s.width - s.anchorX) * k + pad,
          screen.dy + (s.height - s.anchorY) * k + pad,
        ]);
      }
      List<Offset>? corners;
      final icon = s.icon;
      if (icon != null) {
        corners = iconCorners(icon, x, y, z, screen, k, viewport);
        if (corners != null) {
          var left = double.infinity, top = double.infinity;
          var right = double.negativeInfinity;
          var bottom = double.negativeInfinity;
          for (final c in corners) {
            left = math.min(left, c.dx);
            top = math.min(top, c.dy);
            right = math.max(right, c.dx);
            bottom = math.max(bottom, c.dy);
          }
          boxes.addAll([left - pad, top - pad, right + pad, bottom + pad]);
        }
      }
      if (boxes.isEmpty) return null;
      var inView = false;
      for (var b = 0; b < boxes.length; b += 4) {
        if (boxes[b + 2] >= 0 &&
            boxes[b + 3] >= 0 &&
            boxes[b] <= width &&
            boxes[b + 1] <= height) {
          inView = true;
        }
      }
      if (!inView || hidden()) return null;
      return (boxes: boxes, center: screen, icon: corners);
    }

    // A label along a line: drop it when the line is shorter than the text.
    final textUnits = (s.width + 2 * s.padding) * viewport.unitsPerPixel;
    if (s.lineLength < textUnits) return null;
    final half = s.width / 2 * viewport.unitsPerPixel;
    final dx = math.cos(angle) * half, dz = math.sin(angle) * half;
    final a = viewport.sceneToScreen(x - dx, y, z - dz);
    final b = viewport.sceneToScreen(x + dx, y, z + dz);
    if (a == null || b == null) return null;
    final length = (b - a).distance;
    // Too foreshortened to read.
    if (length < s.width * 0.3) return null;
    if (math.max(a.dx, b.dx) < 0 ||
        math.max(a.dy, b.dy) < 0 ||
        math.min(a.dx, b.dx) > width ||
        math.min(a.dy, b.dy) > height) {
      return null;
    }
    if (hidden()) return null;
    // Cover the slanted text with a row of squares.
    final k = length / s.width;
    final side = math.max((s.height + 2 * s.padding) * k, 6.0);
    final count = (length / side).ceil().clamp(1, 16);
    final boxes = List<double>.filled(count * 4, 0);
    for (var i = 0; i < count; i++) {
      final t = (i + 0.5) / count;
      final cx = a.dx + (b.dx - a.dx) * t, cy = a.dy + (b.dy - a.dy) * t;
      boxes[i * 4] = cx - side / 2;
      boxes[i * 4 + 1] = cy - side / 2;
      boxes[i * 4 + 2] = cx + side / 2;
      boxes[i * 4 + 3] = cy + side / 2;
    }
    return (boxes: boxes, center: screen, icon: null);
  }

  /// The four corners of [icon] on screen, clockwise from its top left as
  /// it is drawn upright, when its label's anchor is at scene point ([x],
  /// [y], [z]) and on screen at [screen]. [k] is how much a label facing
  /// the screen is shrunk there. Matches the label material. Null when a
  /// corner of an icon on the ground is behind the camera.
  static List<Offset>? iconCorners(
    LabelIcon icon,
    double x,
    double y,
    double z,
    Offset screen,
    double k,
    MapViewport viewport,
  ) {
    final left = -icon.anchorX, right = icon.width - icon.anchorX;
    final top = icon.anchorY, bottom = icon.anchorY - icon.height;
    final (dx, dy) = icon.direction;
    final points = [(left, top), (right, top), (right, bottom), (left, bottom)];
    if (icon.kind.liesOnGround) {
      // Where the top of the icon points on the ground, and its right.
      var topX = dx, topZ = dy;
      if (icon.kind == LabelQuadKind.groundTurnedWithScreen) {
        final rx = viewport.rightX, rz = viewport.rightZ;
        topX = rx * dx - rz * dy;
        topZ = rz * dx + rx * dy;
      }
      final sideX = topZ, sideZ = -topX;
      final unit = viewport.unitsPerPixel;
      final corners = <Offset>[];
      for (final (cx, cy) in points) {
        final at = viewport.sceneToScreen(
          x + (sideX * cx + topX * cy) * unit,
          y,
          z + (sideZ * cx + topZ * cy) * unit,
        );
        if (at == null) return null;
        corners.add(at);
      }
      return corners;
    }
    // Facing the screen: where its top points on the screen.
    var upX = dx, upY = dy;
    if (icon.kind == LabelQuadKind.screenTurnedWithMap) {
      final sx = dx * viewport.rightX + dy * viewport.rightZ;
      final sy = dx * viewport.upX + dy * viewport.upZ;
      final length = math.sqrt(sx * sx + sy * sy);
      (upX, upY) = length > 1e-4 ? (sx / length, sy / length) : (0.0, 1.0);
    }
    return [
      for (final (cx, cy) in points)
        Offset(
          screen.dx + (cx * upY + cy * upX) * k,
          screen.dy - (cy * upY - cx * upX) * k,
        ),
    ];
  }

  /// Whether [point] is on a label [measured] by [measure], or within
  /// [slop] logical pixels of it: in one of its rectangles, or for an icon
  /// of its own in the turned shape of the icon rather than the rectangle
  /// around it.
  static bool covers(
    ({List<double> boxes, Offset center, List<Offset>? icon}) measured,
    Offset point,
    double slop,
  ) {
    final boxes = measured.boxes;
    final icon = measured.icon;
    // The last rectangle is that of a turned icon.
    final rectangles = icon == null ? boxes.length : boxes.length - 4;
    for (var b = 0; b + 3 < rectangles; b += 4) {
      if (point.dx >= boxes[b] - slop &&
          point.dy >= boxes[b + 1] - slop &&
          point.dx <= boxes[b + 2] + slop &&
          point.dy <= boxes[b + 3] + slop) {
        return true;
      }
    }
    return icon != null && _inQuad(icon, point, slop);
  }

  /// Whether any of [boxes] (left, top, right, bottom, one after the other)
  /// reaches into [area].
  static bool overlaps(List<double> boxes, Rect area) {
    for (var b = 0; b + 3 < boxes.length; b += 4) {
      if (boxes[b + 2] >= area.left &&
          boxes[b] <= area.right &&
          boxes[b + 3] >= area.top &&
          boxes[b + 1] <= area.bottom) {
        return true;
      }
    }
    return false;
  }

  /// Whether [point] is inside the convex quad [corners], or within
  /// [slop] of its edges.
  static bool _inQuad(List<Offset> corners, Offset point, double slop) {
    var area = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = corners[i], b = corners[(i + 1) % 4];
      area += a.dx * b.dy - b.dx * a.dy;
    }
    if (area.abs() < 1e-9) return false;
    final sign = area > 0 ? 1.0 : -1.0;
    for (var i = 0; i < 4; i++) {
      final a = corners[i], b = corners[(i + 1) % 4];
      final edge = b - a;
      final length = edge.distance;
      if (length < 1e-9) continue;
      final cross =
          (edge.dx * (point.dy - a.dy) - edge.dy * (point.dx - a.dx)) / length;
      if (cross * sign < -slop) return false;
    }
    return true;
  }
}
