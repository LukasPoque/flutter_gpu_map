import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/labels/label_placer.dart';
import 'package:flutter_gpu_map/src/labels/marker_atlas.dart';
import 'package:flutter_gpu_map/src/labels/marker_set.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pictures without a GPU: every icon 20 by 30 logical pixels, every text
/// 50 by 20.
class _Cells implements MarkerCells {
  @override
  MarkerCell? iconCell(MarkerIcon icon) =>
      const MarkerCell(0, 0, 0.2, 0.3, 20, 30);

  @override
  MarkerCell? textCell(String text) => const MarkerCell(0.5, 0, 1, 0.2, 50, 20);
}

const _berlin = LatLng(52.52, 13.40);

/// The scene position of quad [q] of [set], relative to its origin.
(double, double, double) _at(MarkerSet set, int q) => (
  set.quads.positions[q * 12],
  set.quads.positions[q * 12 + 1],
  set.quads.positions[q * 12 + 2],
);

/// Where a marker at [place] is relative to the origin of [set].
(double, double) _sceneOf(MarkerSet set, LatLng place) {
  final p = WebMercator.project(place);
  return (
    (p.x - set.originX) * WebMercator.worldSize,
    -(p.y - set.originY) * WebMercator.worldSize,
  );
}

/// Takes the changes, as the renderer does once it sent them to the GPU.
void _sent(MarkerSet set) {
  set
    ..rebuildNeeded = false
    ..positionsDirty = false
    ..shapesDirty = false
    ..directionsDirty = false
    ..colorsDirty = false
    ..placementChanged = false;
}

final _viewport = MapViewport(
  const MapCamera(center: LatLng(0, 0), zoom: 14),
  const Size(800, 600),
);

/// A label with only an icon of its own, of [width] by [height] logical
/// pixels anchored at ([anchorX], [anchorY]) in it, at the middle of
/// [viewport].
LabelSprite _icon({
  required LabelQuadKind kind,
  double rotate = 0,
  double width = 40,
  double height = 20,
  double? anchorX,
  double? anchorY,
}) => LabelSprite(
  text: '',
  x: 0,
  z: 0,
  rank: 0,
  width: 0,
  height: 0,
  anchorX: 0,
  anchorY: 0,
  u0: 0,
  v0: 0,
  u1: 0,
  v1: 0,
  padding: 0,
  overlap: true,
  icon: LabelIcon(
    width: width,
    height: height,
    anchorX: anchorX ?? width / 2,
    anchorY: anchorY ?? height / 2,
    u0: 0,
    v0: 0,
    u1: 1,
    v1: 1,
    kind: kind,
    rotate: rotate,
  ),
);

/// Names under the markers.
class _Names implements PlaceableLabels {
  _Names(this.sprites) : shown = Uint8List(sprites.length);

  @override
  final List<LabelSprite> sprites;

  @override
  final Uint8List shown;

  @override
  bool get overlapsFreely => false;

  @override
  void placed() {}

  @override
  bool advance(double deltaSeconds) => false;
}

/// The width and height of the box [measured] covers.
(double, double) _size(List<double> box) => (box[2] - box[0], box[3] - box[1]);

void main() {
  final cells = _Cells();

  group('MarkerSet', () {
    test(
      'two quads per marker with texts, drawn by z order, then south in front',
      () {
        final set = MarkerSet()
          ..update(const [
            MapPin(position: LatLng(52.50, 13.40), zIndex: 1),
            MapPin(position: LatLng(52.52, 13.40), label: 'North'),
            MapPin(position: LatLng(52.51, 13.40), label: 'South'),
          ], cells);
        expect(set.length, 3);
        expect(set.quads.count, 6);
        expect(set.rebuildNeeded, isTrue);
        // The north one, then the south one, then the one with z order 1.
        expect(set.drawOrder, [1, 2, 0]);
        expect(set.indices.take(6), [2 * 4, 2 * 4 + 2, 2 * 4 + 1, 9, 10, 11]);
        expect(set.sprites.map((s) => s.text), ['', 'North', 'South']);
        // A pin stands on its tip; its text hangs under it.
        final sprite = set.sprites[1];
        expect(sprite.icon!.anchorY, 30);
        expect(sprite.icon!.kind, LabelQuadKind.screen);
        expect((sprite.width, sprite.height), (50, 20));
        expect(sprite.anchorY, 0, reason: 'the text starts at the tip');
        expect(sprite.overlap, isTrue);
        // Corners of the icon: x right, y up from the anchor, kind 0.
        final corners = set.quads.corners;
        expect(corners.sublist(0, 3), [-10, 30, 0]);
        expect(corners.sublist(9, 12), [10, 0, 0]);
      },
    );

    test('a change of one marker writes that marker only', () {
      final pins = [
        for (var i = 0; i < 4; i++)
          MapPin(position: LatLng(52.5 + i * 0.01, 13.4), id: i),
      ];
      final set = MarkerSet()..update(pins, cells);
      _sent(set);
      final before = [...set.quads.colors];
      final positions = [...set.quads.positions];
      set.update([
        pins[0],
        MapPin(position: pins[1].position, id: 1, opacity: 0.5),
        pins[2],
        pins[3],
      ], cells);
      // Nothing new to draw, and the same order: no new geometry.
      expect(set.rebuildNeeded, isFalse);
      expect(set.colorsDirty, isTrue);
      expect(set.placementChanged, isTrue);
      expect(set.quads.positions, positions);
      for (var c = 0; c < before.length; c += 4) {
        final quad = c ~/ 16;
        // The opacity of the second marker.
        expect(
          set.quads.colors[c],
          quad == 1 ? 0.5 : before[c],
          reason: 'quad $quad',
        );
      }
      // Equal markers again, in a new list, change nothing.
      _sent(set);
      set.update([
        pins[0],
        MapPin(position: pins[1].position, id: 1, opacity: 0.5),
        pins[2],
        pins[3],
      ], cells);
      expect(set.placementChanged, isFalse);
      expect(set.positionsDirty || set.colorsDirty, isFalse);
      // A marker that comes further south than another is drawn after it.
      set.update([
        MapPin(position: const LatLng(52.6, 13.4), id: 0),
        MapPin(position: pins[1].position, id: 1, opacity: 0.5),
        pins[2],
        pins[3],
      ], cells);
      expect(set.drawOrder, [0, 3, 2, 1]);
      expect(set.rebuildNeeded, isTrue, reason: 'new indices');
    });

    test('markers without texts have one quad each', () {
      const plain = [
        MapPin(position: LatLng(52.50, 13.40)),
        MapPin(position: LatLng(52.52, 13.40)),
      ];
      final set = MarkerSet()..update(plain, cells);
      expect((set.quadsPerMarker, set.quads.count), (1, 2));
      expect(set.indices, [4, 6, 5, 5, 6, 7, 0, 2, 1, 1, 2, 3]);
      _sent(set);
      // The first text gives all of them a second one ...
      set.update([
        plain[0],
        const MapPin(position: LatLng(52.52, 13.40), label: 'North'),
      ], cells);
      expect((set.quadsPerMarker, set.quads.count), (2, 4));
      expect(set.rebuildNeeded, isTrue);
      expect(set.indices.length, 4 * 6);
      _sent(set);
      // ... and the last one that goes takes it away.
      set.update(plain, cells);
      expect((set.quadsPerMarker, set.quads.count), (1, 2));
      expect(set.rebuildNeeded, isTrue);
      expect(set.indices.length, 2 * 6);
    });

    test('markers that only move keep their pictures as they are', () {
      const pins = [
        MapPin(position: LatLng(52.50, 13.40), rotation: 10),
        MapPin(position: LatLng(52.52, 13.40), rotation: 20),
      ];
      final set = MarkerSet()..update(pins, cells);
      _sent(set);
      final sprite = set.sprites[1];
      set.update(
        [pins[0], const MapPin(position: LatLng(52.521, 13.40), rotation: 40)],
        cells,
        glideSeconds: 0,
      );
      expect(set.rebuildNeeded, isFalse, reason: 'the same order');
      expect((set.positionsDirty, set.directionsDirty), (true, true));
      expect((set.shapesDirty, set.colorsDirty), (false, false));
      expect(set.sprites[1], same(sprite));
      final (x, z) = _sceneOf(set, const LatLng(52.521, 13.40));
      final (qx, _, qz) = _at(set, 1);
      expect(qx, closeTo(x, 1));
      expect(qz, closeTo(z, 1));
      expect(sprite.icon!.rotate, 40);
    });

    test('ids that change places in the list keep their markers', () {
      MapPin pin(int id) =>
          MapPin(position: LatLng(52 + id * 0.01, 13.4), id: id);
      final set = MarkerSet()
        ..update([for (var i = 0; i < 6; i++) pin(i)], cells);
      for (var i = 0; i < 6; i++) {
        set.shown[i] = 1;
      }
      set
        ..placed()
        ..advance(1);
      for (final ids in [
        [5, 4, 3, 2, 1, 0],
        [0, 2, 4, 6],
        [6, 1, 0],
        [0, 0, 1],
        <int>[],
        [3],
      ]) {
        set.update([for (final id in ids) pin(id)], cells);
        expect(set.length, ids.length);
        expect(set.isGliding, isFalse, reason: '$ids: every id at its place');
        for (var i = 0; i < ids.length; i++) {
          expect(set.pinAt(i).id, ids[i]);
          final (x, z) = _sceneOf(set, pin(ids[i]).position);
          final (qx, _, qz) = _at(set, i);
          expect(qx, closeTo(x, 1));
          expect(qz, closeTo(z, 1));
        }
        // Further south is drawn later, of one place the later in the list.
        final order = List.generate(ids.length, (i) => i)
          ..sort((a, b) {
            final south = ids[b].compareTo(ids[a]);
            return south != 0 ? south : a.compareTo(b);
          });
        expect(set.drawOrder, order);
      }
    });

    test('a marker without a place breaks nothing', () {
      final set = MarkerSet()
        ..update(const [
          MapPin(position: _berlin),
          MapPin(position: LatLng(double.nan, 13.4)),
          MapPin(position: LatLng(90, 0)),
          MapPin(position: LatLng(-90, 0)),
        ], cells);
      expect(set.drawOrder.toSet(), {0, 1, 2, 3});
      expect(set.drawOrder.last, 3);
    });

    test('sorting by key is stable, for all kinds of keys', () {
      final random = math.Random(7);
      for (final most in [1, 2, 300, 5000, 1 << 24, 0xFFFFFFFF]) {
        for (final n in [0, 1, 2, 777]) {
          final keys = Uint32List.fromList([
            for (var i = 0; i < n; i++) (random.nextDouble() * most).floor(),
          ]);
          final sorted = List.generate(n, (i) => i)
            ..sort((a, b) {
              final byKey = keys[a].compareTo(keys[b]);
              return byKey != 0 ? byKey : a.compareTo(b);
            });
          expect(sortedByKey(keys), sorted, reason: '$n keys up to $most');
          // From another order: equal keys keep that one.
          final from = Int32List.fromList(sorted.reversed.toList());
          final place = Int32List(n);
          for (var i = 0; i < n; i++) {
            place[from[i]] = i;
          }
          final again = [...sorted]
            ..sort((a, b) {
              final byKey = keys[a].compareTo(keys[b]);
              return byKey != 0 ? byKey : place[a].compareTo(place[b]);
            });
          expect(sortedByKey(keys, from), again);
        }
      }
    });

    test('a moved marker glides there and turns the short way', () {
      final origin = WebMercator.project(_berlin);
      final set = MarkerSet()
        ..rebase(origin.x, origin.y)
        ..update(const [MapPin(position: _berlin, rotation: 350)], cells);
      _sent(set);
      const there = LatLng(52.53, 13.41);
      set.update(
        const [MapPin(position: there, rotation: 10)],
        cells,
        glideSeconds: 0.3,
      );
      expect(set.isGliding, isTrue);
      // It starts where it was.
      final (x0, _, z0) = _at(set, 0);
      final (bx, bz) = _sceneOf(set, _berlin);
      expect(x0, closeTo(bx, 0.01));
      expect(z0, closeTo(bz, 0.01));
      expect(set.advanceGlides(0.15), isTrue);
      // On its way, past the middle (it slows down at the end).
      final (tx, tz) = _sceneOf(set, there);
      final (x1, _, z1) = _at(set, 0);
      final along = (x1 - bx) / (tx - bx);
      expect(along, greaterThan(0.5));
      expect(along, lessThan(1));
      expect((z1 - bz) / (tz - bz), closeTo(along, 1e-3));
      // From 350 to 10 by way of north, not back around.
      final turn = set.rotationOf(0);
      expect(turn, greaterThan(350));
      expect(turn, lessThan(370));
      expect(set.directionsDirty, isTrue);
      final (dx, dy) = set.sprites[0].icon!.direction;
      expect(dx, closeTo(math.sin(turn * math.pi / 180), 1e-9));
      expect(dy, closeTo(math.cos(turn * math.pi / 180), 1e-9));
      // And there.
      set.advanceGlides(0.2);
      expect(set.isGliding, isFalse);
      final (x2, _, z2) = _at(set, 0);
      expect(x2, closeTo(tx, 0.01));
      expect(z2, closeTo(tz, 0.01));
      expect(set.rotationOf(0) % 360, closeTo(10, 1e-9));
      expect(set.shownPositionOf(0).latitude, closeTo(52.53, 1e-9));
    });

    test('jumps without a glide, over far moves and after a drop', () {
      const moved = [MapPin(position: LatLng(52.53, 13.41))];
      MarkerSet start() =>
          MarkerSet()..update(const [MapPin(position: _berlin)], cells);

      expect((start()..update(moved, cells, glideSeconds: 0)).isGliding, false);
      expect(
        (start()..update(moved, cells, farApart: 1e-6)).isGliding,
        isFalse,
      );
      expect(
        (start()..update(moved, cells, jumps: (_) => true)).isGliding,
        isFalse,
      );
      expect((start()..update(moved, cells)).isGliding, isTrue);
      // A marker that starts to turn with the map has no turn to glide from.
      final turning = start()
        ..update(const [MapPin(position: _berlin, rotation: 90)], cells);
      expect(turning.isGliding, isFalse);
      expect(turning.rotationOf(0), 90);
      expect(turning.sprites[0].icon!.kind, LabelQuadKind.screenTurnedWithMap);
    });

    test('glides across the antimeridian the short way', () {
      final set = MarkerSet()
        ..update(const [MapPin(position: LatLng(0, 179.9))], cells);
      set.update(const [MapPin(position: LatLng(0, -179.9))], cells);
      set.advanceGlides(0.1);
      final longitude = set.shownPositionOf(0).longitude;
      expect(longitude.abs(), greaterThan(179.9));
    });

    test('ids keep markers apart, else their place in the list', () {
      const a = MapPin(position: LatLng(52.50, 13.40), id: 'a');
      const b = MapPin(position: LatLng(52.51, 13.40), id: 'b');
      const c = MapPin(position: LatLng(52.52, 13.40), id: 'c');
      final set = MarkerSet()..update(const [a, b, c], cells);
      _sent(set);
      // Without the first one: the others stay where they are.
      set.update(const [b, c], cells);
      expect(set.isGliding, isFalse);
      expect(set.rebuildNeeded, isTrue);
      expect(set.pinAt(0), b);
      // Without ids the second marker of the list becomes the first.
      final plain = MarkerSet()
        ..update(const [
          MapPin(position: LatLng(52.50, 13.40)),
          MapPin(position: LatLng(52.51, 13.40)),
        ], cells);
      plain.update(const [MapPin(position: LatLng(52.51, 13.40))], cells);
      expect(plain.isGliding, isTrue);
    });

    test('new markers fade in, with the opacity of the marker', () {
      final set = MarkerSet()
        ..update(const [
          MapPin(position: _berlin, opacity: 0.25, label: 'Half'),
        ], cells);
      var uploads = 0;
      set.onColorsChanged = () => uploads++;
      expect(set.quads.colors[3], 0, reason: 'not shown yet');
      expect(set.quads.colors[0], 0.25);
      expect(set.quads.colors[16], 0.25, reason: 'the text too');
      set.shown[0] = 1;
      expect(set.advance(0.1), isTrue);
      expect(set.quads.colors[3], closeTo(0.5, 1e-9));
      expect(set.advance(0.2), isFalse);
      expect(set.quads.colors[3], 1);
      expect(set.quads.colors[16 + 3], 1);
      expect(uploads, 2);
      expect(set.advance(0.1), isFalse);
      expect(uploads, 2, reason: 'nothing changed');
    });

    test('a new origin keeps every marker where it is', () {
      final set = MarkerSet()
        ..update(const [
          MapPin(position: _berlin),
          MapPin(position: LatLng(-33.86, 151.21)),
        ], cells);
      final before = _sceneOf(set, _berlin);
      final p = WebMercator.project(_berlin);
      set.rebase(p.x, p.y);
      expect(set.placementChanged, isTrue);
      final (x, _, z) = _at(set, 0);
      expect(x, closeTo(0, 1e-3));
      expect(z, closeTo(0, 1e-3));
      expect(set.sprites[0].x, closeTo(0, 1e-9));
      // Relative to the old origin it was elsewhere.
      expect(before.$1.abs(), greaterThan(1000));
    });

    test('markers stand on the ground, also while they glide', () {
      final set = MarkerSet()
        ..update(const [MapPin(position: _berlin, label: 'Bus')], cells);
      expect(set.setHeights((x, z) => 42), isTrue);
      expect(_at(set, 0).$2, 42);
      expect(set.sprites[0].y, 42);
      expect(set.setHeights((x, z) => 42.001), isFalse);
      set.update(const [
        MapPin(position: LatLng(52.53, 13.41), label: 'Bus'),
      ], cells);
      set.advanceGlides(0.1, heightAt: (x, z) => 7);
      expect(_at(set, 0).$2, 7);
      expect(_at(set, 1).$2, 7, reason: 'the text too');
    });

    test('a flat marker lies on the ground, turned or pointing north', () {
      final set = MarkerSet()
        ..update(const [
          MapPin(position: _berlin, flat: true, label: 'Car'),
          MapPin(position: _berlin, flat: true, rotation: 90),
        ], cells);
      expect(set.sprites[0].icon!.kind, LabelQuadKind.ground);
      expect(set.sprites[0].icon!.direction, (0.0, 1.0));
      expect(set.quads.corners[2], LabelQuadKind.ground.index);
      final (dx, dy) = set.sprites[1].icon!.direction;
      expect(dx, closeTo(1, 1e-12));
      expect(dy, closeTo(0, 1e-12));
      // Its text faces the screen.
      expect(set.quads.corners[12 + 2], LabelQuadKind.screen.index);
    });
  });

  group('gliding markers and the placement', () {
    test('a glide tells the placement that the marker moved', () {
      final set = MarkerSet()..update(const [MapPin(position: _berlin)], cells);
      _sent(set);
      set.update(const [MapPin(position: LatLng(52.53, 13.41))], cells);
      // The renderer hands the change to the placement at once.
      expect(set.placementChanged, isTrue);
      set.placementChanged = false;
      expect(set.advanceGlides(0.4), isTrue);
      expect(set.isGliding, isFalse);
      // `placementChanged`: "Whether markers changed, moved or turned since
      // the placement of the labels last looked."
      expect(set.placementChanged, isTrue);
    });

    test('a marker that glides into view shows', () {
      final viewport = MapViewport(
        const MapCamera(center: _berlin, zoom: 15),
        const Size(800, 600),
      );
      final center = WebMercator.project(_berlin);
      final set = MarkerSet()..rebase(center.x, center.y);
      final labels = LayerLabels();
      final placement = LabelPlacement();
      // One frame as `MarkerRenderer.frame` does it, with the set's origin
      // at the camera's center.
      const dt = 1 / 60;
      var clock = 0.0, placedAt = double.negativeInfinity;
      void frame() {
        clock += dt;
        labels.begin();
        set.advanceGlides(dt);
        labels.add(set, 0, 0);
        if (set.placementChanged &&
            (!set.isGliding || clock - placedAt >= 0.08)) {
          set.placementChanged = false;
          placedAt = clock;
          labels.changed();
        }
        placement.frame([labels], viewport, dt);
      }

      // A bus 100 pixels left of the view ...
      final outside = viewport.screenToLatLng(const Offset(-100, 300))!;
      set.update(
        [MapPin(position: outside, id: 'bus')],
        cells,
        farApart: 800 * viewport.unitsPerPixel / WebMercator.worldSize,
      );
      for (var i = 0; i < 60; i++) {
        frame();
      }
      expect(
        LabelPlacer.measure(set.sprites[0], 0, 0, viewport),
        isNull,
        reason: 'out of view',
      );
      // ... drives 300 pixels into it: less than the view is wide, so it
      // glides.
      final inside = viewport.screenToLatLng(const Offset(200, 300))!;
      set.update(
        [MapPin(position: inside, id: 'bus')],
        cells,
        farApart: 800 * viewport.unitsPerPixel / WebMercator.worldSize,
      );
      expect(set.isGliding, isTrue);
      for (var i = 0; i < 60; i++) {
        frame();
      }
      expect(set.isGliding, isFalse);
      expect(
        LabelPlacer.measure(set.sprites[0], 0, 0, viewport),
        isNotNull,
        reason: 'it is in view now',
      );
      expect(set.shown[0], 1, reason: 'markers always show');
      expect(set.quads.colors[3], 1, reason: 'its fade');
    });
  });

  group('markers in the placement, in the quick way', () {
    // A name every 25 pixels, under markers of every kind.
    final names = [
      for (var y = 0; y < 24; y++)
        for (var x = 0; x < 32; x++) ('$x $y', x * 25.0, y * 25.0),
    ];

    /// The names that show under [pins], and what `measure` says they cover.
    (Set<String>, Set<String>) placed(List<MapPin> pins, MapViewport viewport) {
      final center = WebMercator.project(viewport.camera.center);
      final set = MarkerSet()
        ..rebase(center.x, center.y)
        ..update(pins, cells);
      LabelSprite name(String text, double x, double y) {
        final at = viewport.screenToScene(Offset(x, y))!;
        return LabelSprite(
          text: text,
          x: at.x,
          z: at.z,
          rank: 0,
          width: 4,
          height: 4,
          anchorX: 2,
          anchorY: 2,
          u0: 0,
          v0: 0,
          u1: 0,
          v1: 0,
          padding: 0,
        );
      }

      final labels = [for (final (text, x, y) in names) name(text, x, y)];
      final under = _Names(labels);
      LabelPlacement().frame(
        [LayerLabels()..add(set, 0, 0), LayerLabels()..add(under, 0, 0)],
        viewport,
        1 / 60,
      );
      final boxes = <List<double>>[
        for (final sprite in set.sprites)
          ?LabelPlacer.measure(sprite, 0, 0, viewport)?.boxes,
      ];
      bool free(LabelSprite label) {
        final box = LabelPlacer.measure(label, 0, 0, viewport)!.boxes;
        for (final other in boxes) {
          for (var b = 0; b < other.length; b += 4) {
            if (box[0] < other[b + 2] &&
                box[2] > other[b] &&
                box[1] < other[b + 3] &&
                box[3] > other[b + 1]) {
              return false;
            }
          }
        }
        return true;
      }

      return (
        {
          for (var i = 0; i < labels.length; i++)
            if (under.shown[i] == 1) labels[i].text,
        },
        {
          for (final label in labels)
            if (free(label)) label.text,
        },
      );
    }

    for (final pitch in [0.0, 40.0]) {
      test('they keep the room that measure gives them, tilted $pitch', () {
        final viewport = MapViewport(
          MapCamera(center: _berlin, zoom: 15, bearing: 30, pitch: pitch),
          const Size(800, 600),
        );
        final random = math.Random(3);
        final (shown, free) = placed([
          for (var i = 0; i < 60; i++)
            MapPin(
              position: viewport.screenToLatLng(
                Offset(
                  random.nextDouble() * 900 - 50,
                  random.nextDouble() * 700 - 50,
                ),
              )!,
              label: i % 3 == 0 ? 'Text' : null,
              rotation: i % 4 == 1 ? i * 6.0 : null,
              flat: i % 4 == 2,
            ),
        ], viewport);
        expect(free.length, inExclusiveRange(200, names.length));
        expect(free.difference(shown), isEmpty);
        expect(shown.difference(free), isEmpty);
      });
    }

    test('a quick look never misses what covers a point', () {
      final viewport = MapViewport(
        const MapCamera(center: _berlin, zoom: 15, bearing: 30, pitch: 55),
        const Size(800, 600),
      );
      final center = WebMercator.project(_berlin);
      final random = math.Random(5);
      final set = MarkerSet()
        ..rebase(center.x, center.y)
        ..update([
          for (var i = 0; i < 200; i++)
            MapPin(
              position: viewport.screenToLatLng(
                Offset(random.nextDouble() * 800, random.nextDouble() * 600),
              )!,
              label: i.isEven ? 'Text' : null,
              rotation: i % 3 == 1 ? i * 5.0 : null,
              flat: i % 5 == 2,
            ),
        ], cells);
      var covered = 0, skipped = 0;
      for (var k = 0; k < 300; k++) {
        final point = Offset(
          random.nextDouble() * 800,
          random.nextDouble() * 600,
        );
        for (final sprite in set.sprites) {
          final may = LabelPlacer.mayCover(sprite, 0, 0, viewport, point, 2);
          final measured = LabelPlacer.measure(sprite, 0, 0, viewport);
          final covers =
              measured != null && LabelPlacer.covers(measured, point, 2);
          if (covers) {
            covered++;
            expect(may, isTrue);
          } else if (!may) {
            skipped++;
          }
        }
      }
      expect(covered, greaterThan(100));
      expect(skipped, greaterThan(300 * 200 * 0.8), reason: 'it saves work');
    });
  });

  group('turned and flat icons on screen', () {
    test('an icon turned on the screen takes the box around it', () {
      final upright = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.screen),
        0,
        0,
        _viewport,
      )!;
      expect(_size(upright.boxes), (40, 20));
      final quarter = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.screen, rotate: 90),
        0,
        0,
        _viewport,
      )!;
      final (w, h) = _size(quarter.boxes);
      expect(w, closeTo(20, 1e-9));
      expect(h, closeTo(40, 1e-9));
      // Clockwise: its top now points right.
      final top = (quarter.icon![0] + quarter.icon![1]) / 2;
      expect(top.dx, closeTo(400 + 10, 1e-9));
      expect(top.dy, closeTo(300, 1e-9));
    });

    test('an icon turned with the map keeps its direction on the map', () {
      // The map turned so that east is up: an icon pointing east stands
      // upright on the screen.
      final turned = MapViewport(
        const MapCamera(center: LatLng(0, 0), zoom: 14, bearing: 90),
        const Size(800, 600),
      );
      final measured = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.screenTurnedWithMap, rotate: 90),
        0,
        0,
        turned,
      )!;
      final (w, h) = _size(measured.boxes);
      expect(w, closeTo(40, 1e-6));
      expect(h, closeTo(20, 1e-6));
      final top = (measured.icon![0] + measured.icon![1]) / 2;
      expect(top.dy, lessThan(300), reason: 'its top is up');
    });

    test('an icon on the ground is seen in perspective', () {
      final flat = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.ground),
        0,
        0,
        _viewport,
      )!;
      final (w, h) = _size(flat.boxes);
      expect(w, closeTo(40, 1e-6));
      expect(h, closeTo(20, 1e-6));
      final tilted = MapViewport(
        const MapCamera(center: LatLng(0, 0), zoom: 14, pitch: 60),
        const Size(800, 600),
      );
      final seen = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.ground),
        0,
        0,
        tilted,
      )!;
      final (tw, th) = _size(seen.boxes);
      expect(th, lessThan(14), reason: 'foreshortened');
      expect(tw, closeTo(40, 2));
      // Pointing north, its top is further away: higher on the screen.
      final top = (seen.icon![0] + seen.icon![1]) / 2;
      final bottom = (seen.icon![2] + seen.icon![3]) / 2;
      expect(top.dy, lessThan(bottom.dy));
      // Turned with the screen, it points away from the viewer at any
      // bearing.
      final turned = MapViewport(
        const MapCamera(center: LatLng(0, 0), zoom: 14, bearing: 135),
        const Size(800, 600),
      );
      final ahead = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.groundTurnedWithScreen),
        0,
        0,
        turned,
      )!;
      final (aw, ah) = _size(ahead.boxes);
      expect(aw, closeTo(40, 1e-6));
      expect(ah, closeTo(20, 1e-6));
    });

    test('a pin turns about its tip', () {
      final pin = LabelPlacer.measure(
        _icon(
          kind: LabelQuadKind.screen,
          rotate: 180,
          width: 20,
          height: 30,
          anchorY: 30,
        ),
        0,
        0,
        _viewport,
      )!;
      // Upside down it hangs from the place.
      expect(pin.boxes[1], closeTo(300, 1e-9));
      expect(pin.boxes[3], closeTo(330, 1e-9));
    });

    test('a tap finds the turned shape, not the box around it', () {
      final measured = LabelPlacer.measure(
        _icon(kind: LabelQuadKind.screen, rotate: 45),
        0,
        0,
        _viewport,
      )!;
      final box = measured.boxes;
      expect(LabelPlacer.covers(measured, const Offset(400, 300), 0), isTrue);
      // A corner of the box is outside the turned icon.
      expect(LabelPlacer.covers(measured, Offset(box[0], box[1]), 0), isFalse);
      expect(
        LabelPlacer.covers(measured, Offset(box[0] + 1, box[1] + 1), 2),
        isFalse,
      );
      // Areas are found by the boxes.
      expect(
        LabelPlacer.overlaps(box, Rect.fromLTWH(box[0] - 5, box[1] - 5, 6, 6)),
        isTrue,
      );
    });

    test('the text of a label with an icon of its own has a box too', () {
      final sprite = LabelSprite(
        text: 'Bus',
        x: 0,
        z: 0,
        rank: 0,
        width: 50,
        height: 20,
        anchorX: 25,
        anchorY: -10,
        u0: 0,
        v0: 0,
        u1: 1,
        v1: 1,
        padding: 0,
        icon: LabelIcon(
          width: 20,
          height: 20,
          anchorX: 10,
          anchorY: 10,
          u0: 0,
          v0: 0,
          u1: 1,
          v1: 1,
          rotate: 30,
        ),
      );
      final measured = LabelPlacer.measure(sprite, 0, 0, _viewport)!;
      expect(measured.boxes, hasLength(8));
      // The text under the icon, not turned.
      expect(measured.boxes.sublist(0, 4), [375, 310, 425, 330]);
      expect(LabelPlacer.covers(measured, const Offset(380, 325), 0), isTrue);
    });
  });

  group('MarkerAtlas', () {
    testWidgets('holds the icons and the texts, sharp at the pixel ratio', (
      tester,
    ) async {
      await tester.runAsync(() async {
        const style = (
          color: ui.Color(0xFF000000),
          halo: ui.Color(0xFFFFFFFF),
          size: 12.0,
          fontFamily: null,
        );
        const pin = MarkerIcon.pin();
        const dot = MarkerIcon.dot(size: 10, color: ui.Color(0xFF00FF00));
        final atlas = await MarkerAtlas.build(
          icons: const [pin, dot, pin],
          texts: const ['Bakery', 'Cafe'],
          style: style,
          pixelRatio: 2,
        );
        expect(atlas.counts, (icons: 2, texts: 2));
        expect(atlas.holds(const [dot], const ['Cafe'], style, 2), isTrue);
        expect(atlas.holds(const [dot], const ['Bar'], style, 2), isFalse);
        expect(atlas.holds(const [dot], const [], style, 3), isFalse);
        expect(
          atlas.holds(const [MarkerIcon.dot()], const [], style, 2),
          isFalse,
        );
        final cell = atlas.iconCell(dot)!;
        expect((cell.width, cell.height), (10, 10));
        // Twice as many pixels as logical pixels.
        expect((cell.u1 - cell.u0) * atlas.width, closeTo(20, 1e-9));
        final x = ((cell.u0 + cell.u1) / 2 * atlas.width).floor();
        final y = ((cell.v0 + cell.v1) / 2 * atlas.height).floor();
        final p = (y * atlas.width + x) * 4;
        expect(atlas.pixels[p + 1], greaterThan(200), reason: 'green');
        final text = atlas.textCell('Bakery')!;
        expect(text.height, greaterThan(12));
        expect(text.width, greaterThan(30));
      });
    });

    testWidgets('leaves out texts that do not fit, once it is full', (
      tester,
    ) async {
      await tester.runAsync(() async {
        const style = (
          color: ui.Color(0xFF000000),
          halo: ui.Color(0xFFFFFFFF),
          size: 40.0,
          fontFamily: null,
        );
        final texts = [for (var i = 0; i < 3000; i++) 'A long name $i'];
        final atlas = await MarkerAtlas.build(
          icons: const [MarkerIcon.pin()],
          texts: texts,
          style: style,
          pixelRatio: 3,
        );
        expect(atlas.width, lessThanOrEqualTo(MarkerAtlas.maxSide));
        expect(atlas.height, lessThanOrEqualTo(MarkerAtlas.maxSide));
        expect(atlas.iconCell(const MarkerIcon.pin()), isNotNull);
        expect(atlas.counts.texts, lessThan(3000));
        expect(atlas.textCell(texts.first), isNotNull);
        // It was made for all of them: asking again makes no new one.
        expect(atlas.holds(const [], texts, style, 3), isTrue);
        expect(atlas.leftOut, (icons: 0, texts: 3000 - atlas.counts.texts));
      });
    });

    testWidgets('leaves out icons that do not fit, and was made for them', (
      tester,
    ) async {
      await tester.runAsync(() async {
        const style = (
          color: ui.Color(0xFF000000),
          halo: ui.Color(0xFFFFFFFF),
          size: 12.0,
          fontFamily: null,
        );
        final icons = [
          for (var i = 0; i < 450; i++)
            MarkerIcon.dot(size: 64, color: ui.Color(0xFF000000 | i)),
          // Larger than any picture at 3 pixels per logical pixel.
          const MarkerIcon.dot(size: 1400),
        ];
        final atlas = await MarkerAtlas.build(
          icons: icons,
          texts: const ['Cafe'],
          style: style,
          pixelRatio: 3,
        );
        expect(atlas.counts.icons, 400);
        expect(atlas.leftOut, (icons: 51, texts: 1));
        expect(atlas.iconCell(icons.first), isNotNull);
        expect(atlas.iconCell(icons.last), isNull);
        expect(atlas.holds(icons, const ['Cafe'], style, 3), isTrue);
        expect(atlas.holds(icons.take(400), const [], style, 3), isTrue);
        // Fewer icons, of which one was left out: a new picture may hold
        // them all.
        expect(atlas.holds(icons.skip(100), const [], style, 3), isFalse);
      });
    });

    testWidgets('lets go of its pixels once they are on the GPU', (
      tester,
    ) async {
      await tester.runAsync(() async {
        const style = (
          color: ui.Color(0xFF000000),
          halo: ui.Color(0xFFFFFFFF),
          size: 12.0,
          fontFamily: null,
        );
        final atlas = await MarkerAtlas.build(
          icons: const [MarkerIcon.pin()],
          texts: const ['Cafe'],
          style: style,
          pixelRatio: 2,
        );
        expect(atlas.pixels.length, atlas.width * atlas.height * 4);
        atlas.releasePixels();
        expect(() => atlas.pixels, throwsStateError);
        // Its cells stay, and what it holds.
        expect(atlas.iconCell(const MarkerIcon.pin()), isNotNull);
        expect(atlas.textCell('Cafe'), isNotNull);
        expect(
          atlas.holds(const [MarkerIcon.pin()], const [], style, 2),
          isTrue,
        );
      });
    });
  });
}
