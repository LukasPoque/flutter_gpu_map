import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../camera/map_viewport.dart';
import 'label_atlas.dart';

/// Labels that the map's placement shows and hides: the labels of one tile
/// on the GPU (`LabelSet`), or any other group of labels a layer draws.
abstract interface class PlaceableLabels {
  /// The labels, most important first.
  List<LabelSprite> get sprites;

  /// Per label: 1 when placement shows it, else 0. Written by the placer.
  Uint8List get shown;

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
    final turns = <List<_Item>>[];
    final findsRoom = <bool>[];
    for (final layer in ordered) {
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

    void insert(List<double> boxes) {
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
    }

    for (var layer = 0; layer < turns.length; layer++) {
      final markersClaim = findsRoom[layer] || roomAfter[layer];
      // Repeats of a name are looked for within the layer: a street name of
      // the base map must not hide the same name in data of the app.
      final sameName = <String, List<Offset>>{};
      for (final item in turns[layer]) {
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
  }

  /// Where the label [s] of a tile whose center is at ([originX],
  /// [originZ]) in the scene is on screen: the rectangles it covers (left,
  /// top, right, bottom, one after the other) and its anchor. Null when it
  /// is not in view, hidden behind the ground, or too short to read.
  static ({List<double> boxes, Offset center})? measure(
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
      final left = screen.dx - s.anchorX * k - pad;
      final top = screen.dy - s.anchorY * k - pad;
      final right = screen.dx + (s.width - s.anchorX) * k + pad;
      final bottom = screen.dy + (s.height - s.anchorY) * k + pad;
      if (right < 0 || bottom < 0 || left > width || top > height) return null;
      if (hidden()) return null;
      return (boxes: [left, top, right, bottom], center: screen);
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
    return (boxes: boxes, center: screen);
  }
}
