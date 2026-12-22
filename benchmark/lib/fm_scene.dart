import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'scene_data.dart';

/// The scene in flutter_map, with the layer its documentation gives for
/// each kind of thing.
class FlutterMapScene extends StatefulWidget {
  const FlutterMapScene({
    super.key,
    required this.data,
    required this.pose,
    required this.tick,
  });

  final SceneData data;
  final ValueNotifier<Pose> pose;
  final ValueNotifier<int> tick;

  @override
  State<FlutterMapScene> createState() => _FlutterMapSceneState();
}

class _FlutterMapSceneState extends State<FlutterMapScene> {
  final _controller = MapController();
  late List<Widget> _content = _build(0);

  @override
  void initState() {
    super.initState();
    widget.pose.addListener(() {
      final pose = widget.pose.value;
      // Its zoom levels count 256 pixel tiles.
      _controller.move(LatLng(pose.lat, pose.lng), pose.zoom + 1);
    });
    widget.tick.addListener(
      () => setState(() => _content = _build(widget.tick.value)),
    );
  }

  static LatLng _at(Place place) => LatLng(place.lat, place.lng);

  List<Widget> _build(int step) {
    final data = widget.data;
    return switch (data.scene) {
      'markers' || 'moving' => [
        MarkerLayer(
          markers: [
            for (final place in data.places(step))
              Marker(
                point: _at(place),
                width: 24,
                height: 24,
                child: RawImage(image: data.icon),
              ),
          ],
        ),
      ],
      'circles' => [
        CircleLayer(
          circles: [
            for (final place in data.places())
              CircleMarker(
                point: _at(place),
                radius: 6,
                color: const Color(0xFFD32F2F),
              ),
          ],
        ),
      ],
      'lines' => [
        PolylineLayer(
          polylines: [
            for (final line in data.lines)
              Polyline(
                points: [for (final p in line) _at(p)],
                color: const Color(0xFF1565C0),
                strokeWidth: 3,
              ),
          ],
        ),
      ],
      'track' => [
        PolylineLayer(
          polylines: [
            Polyline(
              points: [for (final p in data.track) _at(p)],
              color: const Color(0xFF1565C0),
              strokeWidth: 3,
            ),
          ],
        ),
      ],
      'polygons' => [
        PolygonLayer(
          polygons: [
            for (final area in data.areas)
              Polygon(
                points: [for (final p in area) _at(p)],
                color: const Color(0x5543A047),
                borderColor: const Color(0xFF2E7D32),
                borderStrokeWidth: 2,
              ),
          ],
        ),
      ],
      _ => const [],
    };
  }

  @override
  Widget build(BuildContext context) {
    final pose = widget.pose.value;
    return FlutterMap(
      mapController: _controller,
      options: MapOptions(
        initialCenter: LatLng(pose.lat, pose.lng),
        initialZoom: pose.zoom + 1,
      ),
      children: [
        TileLayer(tileProvider: _Tiles(widget.data)),
        ..._content,
      ],
    );
  }
}

class _Tiles extends TileProvider {
  _Tiles(this.data);

  final SceneData data;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      MemoryImage(data.tile(coordinates.x, coordinates.y));
}
