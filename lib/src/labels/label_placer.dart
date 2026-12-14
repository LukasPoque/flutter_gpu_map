import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import '../camera/map_viewport.dart';
import 'label_atlas.dart';
import 'label_set.dart';

/// The labels of one tile and where that tile is in the scene.
class PlacedTile {
  /// Creates a placement input.
  PlacedTile(this.labels, this.originX, this.originZ);

  /// The tile's labels.
  final LabelSet labels;

  /// The scene position of the tile's center.
  final double originX, originZ;
}

class _Item {
  _Item(this.labels, this.index, this.sprite, this.boxes, this.center);

  final LabelSet labels;
  final int index;
  final LabelSprite sprite;

  /// Screen rectangles as left, top, right, bottom quadruples.
  final List<double> boxes;
  final Offset center;
}

/// Chooses which labels to show so that none overlap: the most important
/// labels claim their space on screen first.
class LabelPlacer {
  static const double _cell = 40;

  /// Sets [LabelSet.shown] for every label of [tiles] as seen through
  /// [viewport].
  void place(List<PlacedTile> tiles, MapViewport viewport) {
    final width = viewport.size.width, height = viewport.size.height;
    final items = <_Item>[];
    for (final tile in tiles) {
      final labels = tile.labels;
      labels.hideAll();
      for (var i = 0; i < labels.sprites.length; i++) {
        final item = _measure(tile, i, viewport, width, height);
        if (item != null) items.add(item);
      }
    }
    items.sort((a, b) {
      final byRank = a.sprite.rank.compareTo(b.sprite.rank);
      return byRank != 0 ? byRank : a.sprite.text.compareTo(b.sprite.text);
    });

    final columns = (width / _cell).ceil() + 1;
    final rows = (height / _cell).ceil() + 1;
    final grid = List<Float64List?>.filled(columns * rows, null);
    final counts = Int32List(columns * rows);
    final sameName = <String, List<Offset>>{};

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

    for (final item in items) {
      // A marker shows wherever it is.
      if (item.sprite.overlap) {
        item.labels.shown[item.index] = 1;
        continue;
      }
      // The same name again close by (a street crossing a tile edge, or
      // shown by two tiles) is noise.
      final text = item.sprite.text;
      final others = text.isEmpty ? null : sameName[text];
      if (others != null) {
        final reach = item.sprite.angle == null ? 90.0 : 220.0;
        if (others.any((o) => (o - item.center).distance < reach)) continue;
      }
      if (collides(item.boxes)) continue;
      insert(item.boxes);
      if (text.isNotEmpty) (sameName[text] ??= []).add(item.center);
      item.labels.shown[item.index] = 1;
    }
  }

  _Item? _measure(
    PlacedTile tile,
    int index,
    MapViewport viewport,
    double width,
    double height,
  ) {
    final s = tile.labels.sprites[index];
    final measured = measure(s, tile.originX, tile.originZ, viewport);
    return measured == null
        ? null
        : _Item(tile.labels, index, s, measured.boxes, measured.center);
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
