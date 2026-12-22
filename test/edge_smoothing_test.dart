import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/style/hard_edges.dart';
import 'package:flutter_gpu_map/src/widgets/edge_smoothing.dart';
import 'package:flutter_test/flutter_test.dart';

MapViewport _view({double zoom = 14, double pitch = 0}) => MapViewport(
  MapCamera(center: const LatLng(52.5, 13.4), zoom: zoom, pitch: pitch),
  const Size(800, 600),
);

MapStyle _style(List<StyleLayer> layers) => MapStyle(
  source: const VectorTileSource.xyz('https://example.com/{z}/{x}/{y}'),
  layers: layers,
);

class _CustomLayer extends MapLayer {
  const _CustomLayer();

  @override
  MapLayerRenderer createRenderer() => _CustomRenderer(this);
}

class _CustomRenderer extends MapLayerRenderer<_CustomLayer> {
  _CustomRenderer(super.layer);

  @override
  void frame(MapFrame frame) {}
}

/// Whether a map of [layers] is drawn with multisampling.
bool _smooths(
  List<MapLayer> layers, {
  MapViewport? viewport,
  bool hasTerrain = false,
}) {
  final smoothing = EdgeSmoothing()
    ..frame(
      viewport ?? _view(),
      [for (final layer in layers) layer.createRenderer()],
      1 / 60,
      hasTerrain: hasTerrain,
    );
  return smoothing.isOn;
}

void main() {
  const line = LineStyle(id: 'line', color: ZoomColor(Color(0xFF000000)));
  const circle = CircleStyle(id: 'circle');
  const text = SymbolStyle(id: 'text', textProperties: ['name']);
  const fill = FillStyle(id: 'fill', color: ZoomColor(Color(0xFF000000)));
  const pins = [MapPin(position: LatLng(52.5, 13.4))];

  test('a flat map of images, lines, circles and markers does without', () {
    expect(
      _smooths([
        const RasterTileLayer(),
        const HillshadeLayer(),
        const ContourLayer(),
        VectorTileLayer(style: _style(const [line, circle, text])),
        MarkerLayer(markers: pins),
        MarkerLayer(markers: pins, cluster: const MapClustering()),
      ]),
      isFalse,
    );
    expect(_smooths(const []), isFalse);
  });

  test('areas, buildings, models and layers of the app need it', () {
    expect(
      _smooths([
        VectorTileLayer(style: _style(const [fill])),
      ]),
      isTrue,
    );
    expect(_smooths([const VectorTileLayer()]), isTrue);
    expect(
      _smooths([
        VectorTileLayer(
          style: _style(const [
            ExtrusionStyle(
              id: 'buildings',
              sourceLayer: 'building',
              color: ZoomColor(Color(0xFF000000)),
            ),
          ]),
        ),
      ]),
      isTrue,
    );
    expect(_smooths([ModelLayer(models: const [])]), isTrue);
    expect(_smooths([const _CustomLayer()]), isTrue);
    // Only the labels of a style are drawn.
    expect(
      _smooths([
        VectorTileLayer(style: _style(const [fill]), labelsOnly: true),
      ]),
      isFalse,
    );
  });

  test('an outline over the edges of an area hides them', () {
    MapPolygon area({
      double width = 2,
      Color border = const Color(0xFF004000),
    }) => MapPolygon(
      points: const [LatLng(52, 13), LatLng(52, 14), LatLng(53, 14)],
      color: const Color(0x5543A047),
      borderColor: border,
      borderWidth: width,
    );
    bool smooths(List<MapPolygon> areas) =>
        _smooths([PolygonLayer(polygons: areas)]);
    expect(smooths([area(), area(width: 3)]), isFalse);
    expect(smooths([area(width: 0)]), isTrue);
    expect(smooths([area(width: 1)]), isTrue);
    expect(smooths([area(border: const Color(0x80004000))]), isTrue);
    expect(smooths([area(), area(width: 0)]), isTrue, reason: 'the second');

    const edge = LineStyle(
      id: 'edge',
      color: ZoomColor(Color(0xFF000000)),
      width: ZoomDouble(2),
    );
    expect(showHardEdges(const [fill, edge]), isFalse);
    expect(showHardEdges(const [edge, fill]), isTrue, reason: 'under it');
    for (final other in const [
      LineStyle(
        id: 'dashed',
        color: ZoomColor(Color(0xFF000000)),
        width: ZoomDouble(2),
        dash: [2, 1],
      ),
      LineStyle(
        id: 'elsewhere',
        filter: Filter.has('name'),
        color: ZoomColor(Color(0xFF000000)),
        width: ZoomDouble(2),
      ),
      LineStyle(
        id: 'late',
        minZoom: 10,
        color: ZoomColor(Color(0xFF000000)),
        width: ZoomDouble(2),
      ),
      LineStyle(
        id: 'thin far out',
        color: ZoomColor(Color(0xFF000000)),
        width: ZoomDouble.stops([(5, 0.5), (15, 4)]),
      ),
      LineStyle(
        id: 'beside',
        color: ZoomColor(Color(0xFF000000)),
        width: ZoomDouble(2),
        offset: ZoomDouble(4),
      ),
    ]) {
      expect(showHardEdges([fill, other]), isTrue, reason: other.id);
    }
  });

  test('terrain, the horizon and the globe need it', () {
    const layers = [RasterTileLayer()];
    expect(_smooths(layers, hasTerrain: true), isTrue);
    expect(_smooths(layers, viewport: _view(zoom: 3)), isTrue);
    expect(_smooths(layers, viewport: _view(pitch: 80)), isTrue);
    expect(_smooths(layers, viewport: _view(pitch: 30)), isFalse);
  });

  test('comes at once and goes after a while', () {
    final smoothing = EdgeSmoothing();
    void frame({required bool needed}) =>
        smoothing.frame(_view(), const [], 0.2, hasTerrain: needed);
    frame(needed: false);
    expect((smoothing.isOn, smoothing.isSettling), (false, false));
    frame(needed: true);
    expect((smoothing.isOn, smoothing.isSettling), (true, false));
    frame(needed: false);
    frame(needed: false);
    expect((smoothing.isOn, smoothing.isSettling), (true, true));
    frame(needed: false);
    expect((smoothing.isOn, smoothing.isSettling), (false, false));
  });
}
