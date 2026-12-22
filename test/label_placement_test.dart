import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/tile_mesh.dart';
import 'package:flutter_gpu_map/src/labels/label_atlas.dart';
import 'package:flutter_gpu_map/src/labels/label_placer.dart';
import 'package:flutter_gpu_map/src/render/contour_renderer.dart';
import 'package:flutter_gpu_map/src/render/vector_tile_renderer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Labels as the placer sees them, without a GPU.
class _Labels implements PlaceableLabels {
  _Labels(this.sprites) : shown = Uint8List(sprites.length);

  @override
  final List<LabelSprite> sprites;

  @override
  final Uint8List shown;

  @override
  bool get overlapsFreely => sprites.every((sprite) => sprite.overlap);

  /// How often the placement decided what shows.
  int placements = 0;

  @override
  void placed() => placements++;

  /// How often [advance] was called.
  int advanced = 0;

  /// What [advance] answers.
  bool fading = false;

  @override
  bool advance(double deltaSeconds) {
    advanced++;
    return fading;
  }

  bool isShown(String text) =>
      shown[sprites.indexWhere((s) => s.text == text)] == 1;
}

final _viewport = MapViewport(
  const MapCamera(center: LatLng(0, 0), zoom: 14),
  const Size(800, 600),
);

/// A label [dx], [dy] logical pixels from the middle of [_viewport], 60 by
/// 20 pixels with a padding of 2.
LabelSprite _label(
  String text, {
  double dx = 0,
  double dy = 0,
  double rank = 0,
  bool overlap = false,
  bool ignorePlacement = false,
  double width = 60,
}) {
  final unit = _viewport.unitsPerPixel;
  return LabelSprite(
    text: text,
    x: dx * unit,
    z: -dy * unit,
    rank: rank,
    width: width,
    height: 20,
    anchorX: width / 2,
    anchorY: 10,
    u0: 0,
    v0: 0,
    u1: 1,
    v1: 1,
    padding: 2,
    overlap: overlap,
    ignorePlacement: ignorePlacement,
  );
}

/// The labels of one layer, in one tile at the middle of the view.
(LayerLabels, _Labels) _layer(
  List<LabelSprite> sprites, {
  bool givesWay = false,
}) {
  final labels = _Labels(sprites);
  return (LayerLabels(givesWay: givesWay)..add(labels, 0, 0), labels);
}

class _PlainLayer extends MapLayer {
  const _PlainLayer();

  @override
  MapLayerRenderer createRenderer() => _PlainRenderer(this);
}

class _PlainRenderer extends MapLayerRenderer<_PlainLayer> {
  _PlainRenderer(super.layer);

  @override
  void frame(MapFrame frame) {}
}

void main() {
  final placer = LabelPlacer();

  group('the labels of all layers are placed together', () {
    test('an upper layer wins over the layers under it', () {
      final (upper, upperLabels) = _layer([_label('Upper', rank: 5e7)]);
      // More important by rank, but in the layer under it.
      final (lower, lowerLabels) = _layer([_label('Lower', dx: 10, rank: 0)]);
      placer.place([upper, lower], _viewport);
      expect(upperLabels.isShown('Upper'), isTrue);
      expect(lowerLabels.isShown('Lower'), isFalse);

      // The layers change places: so do the labels.
      placer.place([lower, upper], _viewport);
      expect(upperLabels.isShown('Upper'), isFalse);
      expect(lowerLabels.isShown('Lower'), isTrue);
    });

    test('within a layer the most important label wins, as before', () {
      final (layer, labels) = _layer([
        _label('Second', rank: 2),
        _label('First', dx: 10, rank: 1),
        _label('Apart', dx: 200, rank: 3),
      ]);
      placer.place([layer], _viewport);
      expect(labels.isShown('First'), isTrue);
      expect(labels.isShown('Second'), isFalse);
      expect(labels.isShown('Apart'), isTrue);
    });

    test('markers show and keep the labels under them away', () {
      final (markers, markerLabels) = _layer([
        _label('', overlap: true, width: 24),
        // Markers cover each other and still show.
        _label('', dx: 5, overlap: true, width: 24),
      ]);
      final (map, mapLabels) = _layer([
        _label('Under', dx: 20),
        _label('Beside', dx: 150),
      ]);
      placer.place([markers, map], _viewport);
      expect(markerLabels.shown, [1, 1]);
      expect(mapLabels.isShown('Under'), isFalse);
      expect(mapLabels.isShown('Beside'), isTrue);
    });

    test('markers that ignore placement let the labels under them show', () {
      final (markers, markerLabels) = _layer([
        _label('', overlap: true, ignorePlacement: true, width: 24),
      ]);
      final (map, mapLabels) = _layer([_label('Under', dx: 10)]);
      placer.place([markers, map], _viewport);
      expect(markerLabels.shown, [1]);
      expect(mapLabels.isShown('Under'), isTrue);
    });

    test('the markers of every layer show', () {
      final (upper, upperLabels) = _layer([
        _label('', overlap: true, width: 24),
      ]);
      final (lower, lowerLabels) = _layer([
        _label('', dx: 4, overlap: true, width: 24),
        _label('Named', dx: 8, overlap: true),
      ]);
      placer.place([upper, lower], _viewport);
      expect(upperLabels.shown, [1]);
      expect(lowerLabels.shown, [1, 1]);
    });

    test('markers keep the less important labels of their layer away', () {
      final (layer, labels) = _layer([
        _label('', rank: 1, overlap: true, width: 24),
        _label('Name', dx: 10, rank: 2),
        // A more important name comes first: the marker shows anyway.
        _label('Town', dx: 200, rank: 0),
        _label('', dx: 205, rank: 1, overlap: true, width: 24),
      ]);
      placer.place([layer], _viewport);
      expect(labels.shown, [1, 0, 1, 1]);
    });

    test('a label that ignores placement keeps no room, but finds it', () {
      final (upper, upperLabels) = _layer([
        _label('Kept', rank: 0),
        // Gives way to the label before it ...
        _label('Covered', dx: 10, rank: 1, ignorePlacement: true),
        // ... and lets the labels after it cover it.
        _label('Free', dx: 300, rank: 1, ignorePlacement: true),
      ]);
      final (lower, lowerLabels) = _layer([_label('Over', dx: 305)]);
      placer.place([upper, lower], _viewport);
      expect(upperLabels.isShown('Kept'), isTrue);
      expect(upperLabels.isShown('Covered'), isFalse);
      expect(upperLabels.isShown('Free'), isTrue);
      expect(lowerLabels.isShown('Over'), isTrue);
    });

    test('the same name close by is left out within a layer only', () {
      // 70 pixels apart: they do not touch, but are near enough to be
      // taken for a repeat.
      final (one, oneLabels) = _layer([
        _label('Main Street', rank: 0),
        _label('Main Street', dx: 70, rank: 1),
      ]);
      placer.place([one], _viewport);
      expect(oneLabels.shown, [1, 0]);

      final (upper, upperLabels) = _layer([_label('Main Street')]);
      final (lower, lowerLabels) = _layer([_label('Main Street', dx: 70)]);
      placer.place([upper, lower], _viewport);
      expect(upperLabels.shown, [1]);
      expect(lowerLabels.shown, [1]);
    });

    test('labels that give way come after those of every other layer', () {
      final (heights, heightLabels) = _layer([
        _label('1200', rank: 0),
        _label('1400', dx: 300, rank: 0),
      ], givesWay: true);
      final (map, mapLabels) = _layer([_label('Village', dx: 10, rank: 9)]);
      // The heights are on top of the list, yet give way.
      placer.place([heights, map], _viewport);
      expect(mapLabels.isShown('Village'), isTrue);
      expect(heightLabels.isShown('1200'), isFalse);
      expect(heightLabels.isShown('1400'), isTrue);
    });

    test('labels out of view are hidden', () {
      final (layer, labels) = _layer([
        _label('Here'),
        _label('Away', dx: 2000),
      ]);
      labels.shown.fillRange(0, 2, 1);
      placer.place([layer], _viewport);
      expect(labels.shown, [1, 0]);
    });

    test('a group drawn in two copies of the world is placed in both', () {
      final labels = _Labels([_label('Twice')]);
      final copies = LayerLabels()
        // The copy to the east is far out of view.
        ..add(labels, 1e9, 0)
        ..add(labels, 0, 0);
      placer.place([copies], _viewport);
      expect(labels.shown, [1]);
    });
  });

  group('placement frame after frame', () {
    MapViewport viewAt(double longitude) => MapViewport(
      MapCamera(center: LatLng(0, longitude), zoom: 14),
      const Size(800, 600),
    );

    test('places again when labels or layers change, not otherwise', () {
      final placement = LabelPlacement();
      final (a, _) = _layer([_label('A')]);
      final (b, _) = _layer([_label('B', dx: 200)]);

      expect(placement.frame([a], _viewport, 0.016), isFalse);
      expect(placement.placements, 1);
      expect(placement.frame([a], _viewport, 0.016), isFalse);
      expect(placement.placements, 1);

      // A tile comes.
      a.add(_Labels([_label('More', dx: -200)]), 0, 0);
      placement.frame([a], _viewport, 0.016);
      expect(placement.placements, 2);

      // Labels move in place.
      a.changed();
      placement.frame([a], _viewport, 0.016);
      expect(placement.placements, 3);

      // A layer is added, the layers change places, a layer is removed.
      placement.frame([b, a], _viewport, 0.016);
      expect(placement.placements, 4);
      placement.frame([a, b], _viewport, 0.016);
      expect(placement.placements, 5);
      placement.frame([a], _viewport, 0.016);
      expect(placement.placements, 6);
      placement.frame([a], _viewport, 0.016);
      expect(placement.placements, 6);

      // The tiles of a frame are handed in again: the same groups.
      final groups = [for (final tile in a.tiles) tile.labels];
      a.begin();
      for (final group in groups) {
        a.add(group, 0, 0);
      }
      placement.frame([a], _viewport, 0.016);
      expect(placement.placements, 6);

      // A tile goes.
      a.begin();
      a.add(groups.first, 0, 0);
      placement.frame([a], _viewport, 0.016);
      expect(placement.placements, 7);
    });

    test('follows the view, but not more often than the eye can', () {
      final placement = LabelPlacement();
      final (a, _) = _layer([_label('A')]);
      placement.frame([a], viewAt(0), 0.016);
      expect(placement.placements, 1);
      // The view moves at once: placed again only a moment later, and
      // until then the labels ask for frames.
      expect(placement.frame([a], viewAt(0.001), 0.016), isTrue);
      expect(placement.placements, 1);
      expect(placement.frame([a], viewAt(0.001), 0.1), isFalse);
      expect(placement.placements, 2);
      // A view that stays needs nothing.
      expect(placement.frame([a], viewAt(0.001), 0.1), isFalse);
      expect(placement.placements, 2);
      // Another size of the map is another view.
      placement.frame(
        [a],
        MapViewport(
          const MapCamera(center: LatLng(0, 0.001), zoom: 14),
          const Size(400, 600),
        ),
        0.1,
      );
      expect(placement.placements, 3);
    });

    test('fades every group once, and asks for frames while it fades', () {
      final placement = LabelPlacement();
      final labels = _Labels([_label('Twice')]);
      final layer = LayerLabels()
        ..add(labels, 0, 0)
        ..add(labels, 1e9, 0);
      expect(placement.frame([layer], _viewport, 0.016), isFalse);
      expect(labels.advanced, 1);
      labels.fading = true;
      expect(placement.frame([layer], _viewport, 0.016), isTrue);
      expect(labels.advanced, 2);
    });

    test('layers without labels cost nothing', () {
      final placement = LabelPlacement();
      final empty = LayerLabels();
      expect(
        placement.frame([empty, LayerLabels()], _viewport, 0.016),
        isFalse,
      );
      expect(placement.placements, 0);
      // A layer whose labels go is left with nothing to place.
      final (a, labels) = _layer([_label('A')]);
      placement.frame([a, empty], _viewport, 0.016);
      expect(placement.placements, 1);
      a.begin();
      placement.frame([a, empty], _viewport, 0.016);
      expect(placement.placements, 1);
      expect(labels.advanced, 1);
    });

    test('a frame starts without the labels of the last one', () {
      final (layer, _) = _layer([_label('A')]);
      expect(layer.tiles, hasLength(1));
      layer.begin();
      expect(layer.tiles, isEmpty);
    });
  });

  group('layers hand their labels in', () {
    test('vector layers and contour heights take part, others do not', () {
      final vector = VectorTileRenderer(const VectorTileLayer());
      expect(vector.layerLabels, isNotNull);
      expect(vector.layerLabels.givesWay, isFalse);
      final markers = const MarkerLayer(markers: []).createRenderer();
      expect(markers.layerLabels, isNotNull);
      // The heights of contour lines give way to names.
      final contours = ContourRenderer(const ContourLayer());
      expect(contours.layerLabels.givesWay, isTrue);
      expect(const _PlainLayer().createRenderer().layerLabels, isNull);
    });
  });

  group('ignorePlacement', () {
    test('is part of a symbol style', () {
      const plain = SymbolStyle(id: 'names', textProperties: ['name']);
      const ignoring = SymbolStyle(
        id: 'names',
        textProperties: ['name'],
        ignorePlacement: true,
      );
      expect(plain.ignorePlacement, isFalse);
      expect(plain == ignoring, isFalse);
      expect(
        ignoring,
        const SymbolStyle(
          id: 'names',
          textProperties: ['name'],
          ignorePlacement: true,
        ),
      );
    });

    test('goes from a marker layer to its markers and clusters', () {
      const pins = [MapPin(position: LatLng(52.52, 13.40))];
      final symbols = [
        for (final layer in const MarkerLayer(
          markers: pins,
          cluster: MapClustering(),
          ignorePlacement: true,
        ).effectiveStyle.layers)
          if (layer is SymbolStyle) layer,
      ];
      expect(symbols, hasLength(5));
      expect(symbols.every((s) => s.allowOverlap), isTrue);
      expect(symbols.every((s) => s.ignorePlacement), isTrue);
      final plain = const MarkerLayer(markers: pins).effectiveStyle;
      expect(
        plain.layers.whereType<SymbolStyle>().any((s) => s.ignorePlacement),
        isFalse,
      );
    });

    testWidgets('goes into the labels drawn, and markers have a budget of '
        'their own', (tester) async {
      await tester.runAsync(() async {
        final style = MapStyle(
          source: const VectorTileSource.xyz(''),
          layers: const [
            SymbolStyle(
              id: 'pins',
              textProperties: ['name'],
              allowOverlap: true,
              ignorePlacement: true,
            ),
            SymbolStyle(id: 'names', textProperties: ['name']),
          ],
        );
        final candidates = [
          for (var i = 0; i < 6; i++)
            LabelCandidate(
              text: 'Pin $i',
              x: i * 10,
              z: 0,
              styleIndex: 0,
              rank: i.toDouble(),
            ),
          for (var i = 0; i < 6; i++)
            LabelCandidate(
              text: 'Name $i',
              x: i * 10,
              z: 50,
              styleIndex: 1,
              // More important than every pin.
              rank: -10.0 + i,
            ),
        ];
        final atlas = (await buildLabelAtlas(
          candidates,
          style,
          14,
          pixelRatio: 1,
          maxLabels: 2,
          maxOverlapping: 6,
        ))!;
        final names = atlas.sprites.where((s) => !s.overlap).toList();
        final pins = atlas.sprites.where((s) => s.overlap).toList();
        expect(names.map((s) => s.text), ['Name 0', 'Name 1']);
        expect(pins, hasLength(6));
        expect(pins.every((s) => s.ignorePlacement), isTrue);
        expect(names.any((s) => s.ignorePlacement), isFalse);
      });
    });
  });
}
