import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

import 'scene_data.dart';

/// How many frames showed the last picture again, because the graphics card
/// was still busy with others.
int repeatedFrames = 0;

/// Draws nothing, and follows [repeatedFrames].
class _CountLayer extends MapLayer {
  const _CountLayer();

  @override
  MapLayerRenderer createRenderer() => _CountRenderer(this);
}

class _CountRenderer extends MapLayerRenderer<_CountLayer> {
  _CountRenderer(super.layer);

  @override
  bool get hasHardEdges => false;

  @override
  void frame(MapFrame frame) => repeatedFrames = host.scene.pacedFrameCount;
}

/// The scene in flutter_gpu_map.
class GpuMapScene extends StatefulWidget {
  const GpuMapScene({
    super.key,
    required this.data,
    required this.pose,
    required this.tick,
    required this.options,
  });

  final SceneData data;
  final ValueNotifier<Pose> pose;
  final ValueNotifier<int> tick;
  final Map<String, String> options;

  @override
  State<GpuMapScene> createState() => _GpuMapSceneState();
}

class _GpuMapSceneState extends State<GpuMapScene> {
  // Splats and models are for tilted views, and splats are sorted anew when the
  // view turns.
  MapCamera _camera(Pose pose) =>
      const {'splats', 'models'}.contains(widget.data.scene)
      ? MapCamera(
          center: LatLng(middle.lat, middle.lng),
          zoom: pose.zoom + 1.5,
          pitch: 60,
          bearing: (pose.lng - middle.lng) * 1500,
        )
      : MapCamera(center: LatLng(pose.lat, pose.lng), zoom: pose.zoom);

  late final _controller = MapController(camera: _camera(widget.pose.value));
  late final _tiles = RasterTileLayer(
    source: RasterTileSource.memory((id) async => widget.data.tile(id.x, id.y)),
  );
  late List<MapLayer> _content = _build(0);

  @override
  void initState() {
    super.initState();
    widget.pose.addListener(
      () => _controller.jumpTo(_camera(widget.pose.value)),
    );
    widget.tick.addListener(
      () => setState(() => _content = _build(widget.tick.value)),
    );
  }

  static LatLng _at(Place place) => LatLng(place.lat, place.lng);

  List<MapLayer> _build(int step) {
    final data = widget.data;
    return switch (data.scene) {
      'markers' || 'moving' => [
        MarkerLayer(
          glideDuration: Duration.zero,
          cluster: widget.options['cluster'] == '1'
              ? const MapClustering()
              : null,
          markers: [
            for (final place in data.places(step))
              MapPin(
                position: _at(place),
                icon: MarkerIcon.image(data.icon, size: 24),
              ),
          ],
        ),
      ],
      'circles' => [
        DataLayer(
          data: MapData([
            for (final place in data.places()) MapFeature.point(_at(place)),
          ]),
          styles: const [
            CircleStyle(
              id: 'circles',
              radius: ZoomDouble(6),
              color: ZoomColor(Color(0xFFD32F2F)),
            ),
          ],
        ),
      ],
      'lines' => [
        PolylineLayer(
          polylines: [
            for (final line in data.lines)
              MapPolyline(
                points: [for (final p in line) _at(p)],
                color: const Color(0xFF1565C0),
                width: 3,
              ),
          ],
        ),
      ],
      'track' => [
        PolylineLayer(
          polylines: [
            MapPolyline(
              points: [for (final p in data.track) _at(p)],
              color: const Color(0xFF1565C0),
              width: 3,
            ),
          ],
        ),
      ],
      'polygons' => [
        PolygonLayer(
          polygons: [
            for (final area in data.areas)
              MapPolygon(
                points: [for (final p in area) _at(p)],
                color: const Color(0x5543A047),
                borderColor: const Color(0xFF2E7D32),
                borderWidth: 2,
              ),
          ],
        ),
      ],
      'splats' => [
        ModelLayer(
          models: [
            MapModel(
              source: ModelSource.bytes(data.splats),
              position: LatLng(middle.lat, middle.lng),
            ),
          ],
        ),
      ],
      'models' => [
        ModelLayer(
          models: [
            for (final place in data.places())
              MapModel(
                source: ModelSource.bytes(data.ball),
                position: _at(place),
                // Few or many, they cover the view alike.
                scale: math.sqrt(1000 / data.count),
              ),
          ],
        ),
      ],
      _ => const [],
    };
  }

  @override
  Widget build(BuildContext context) {
    return GpuMap(
      controller: _controller,
      layers: [const _CountLayer(), _tiles, ..._content],
    );
  }
}
