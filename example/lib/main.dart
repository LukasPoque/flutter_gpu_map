import 'package:material_ui/material_ui.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'flutter_gpu_map',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2B6CB0)),
      home: const MapPage(),
    );
  }
}

/// The three kinds of map this package draws.
enum Demo {
  flat('2D', Icons.map_outlined),
  buildings('2.5D', Icons.location_city),
  tiles3d('3D Tiles', Icons.view_in_ar);

  const Demo(this.label, this.icon);

  final String label;
  final IconData icon;
}

const _brandenburgGate = LatLng(52.5163, 13.3777);

/// A sample tileset published by Cesium (Apache 2.0): a few city blocks
/// and a tower near Philadelphia.
const _sampleTileset =
    'https://raw.githubusercontent.com/CesiumGS/3d-tiles-samples/main/'
    '1.0/TilesetWithRequestVolume/tileset.json';
const _sampleTilesetCenter = LatLng(40.0425, -75.6125);

class MapPage extends StatefulWidget {
  const MapPage({super.key});

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  late final MapController _controller;
  late Demo _demo;
  bool _dark = false;

  @override
  void initState() {
    super.initState();
    // Optional URL parameters, handy for deep links on the web:
    // ?demo=buildings&lat=40.7&lng=-74&zoom=15&pitch=60&bearing=20&theme=dark
    final query = Uri.base.queryParameters;
    double? number(String key) => double.tryParse(query[key] ?? '');
    _demo = Demo.values.asNameMap()[query['demo']] ?? Demo.flat;
    _dark = query['theme'] == 'dark';
    final start = _cameraFor(_demo);
    final lat = number('lat'), lng = number('lng');
    _controller = MapController(
      camera: MapCamera(
        center: lat != null && lng != null ? LatLng(lat, lng) : start.center,
        zoom: number('zoom') ?? start.zoom,
        pitch: number('pitch') ?? start.pitch,
        bearing: number('bearing') ?? start.bearing,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  MapCamera _cameraFor(Demo demo) => switch (demo) {
    Demo.flat => const MapCamera(center: _brandenburgGate, zoom: 14.5),
    Demo.buildings => const MapCamera(
      center: _brandenburgGate,
      zoom: 15.8,
      pitch: 58,
      bearing: -20,
    ),
    Demo.tiles3d => const MapCamera(
      center: _sampleTilesetCenter,
      zoom: 18.2,
      pitch: 60,
      bearing: 25,
    ),
  };

  void _show(Demo demo) {
    setState(() => _demo = demo);
    final camera = _cameraFor(demo);
    _controller.flyTo(
      center: camera.center,
      zoom: camera.zoom,
      pitch: camera.pitch,
      bearing: camera.bearing,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: GpuMap(
        controller: _controller,
        layers: [
          VectorTileLayer(
            style: MapStyles.openFreeMap(
              theme: _dark ? MapTheme.dark : MapTheme.light,
              buildings3d: _demo != Demo.flat,
            ),
          ),
          if (_demo == Demo.tiles3d) const Tiles3DLayer(url: _sampleTileset),
        ],
        children: [
          const MapMarker(
            position: _brandenburgGate,
            alignment: Alignment.bottomCenter,
            child: Icon(Icons.location_on, color: Color(0xFFD32F2F), size: 40),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(24),
                  child: SegmentedButton<Demo>(
                    showSelectedIcon: false,
                    segments: [
                      for (final demo in Demo.values)
                        ButtonSegment(
                          value: demo,
                          icon: Icon(demo.icon),
                          label: Text(demo.label),
                        ),
                    ],
                    selected: {_demo},
                    onSelectionChanged: (selection) => _show(selection.first),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    _MapButton(
                      icon: _dark ? Icons.light_mode : Icons.dark_mode,
                      tooltip: 'Light or dark map',
                      onPressed: () => setState(() => _dark = !_dark),
                    ),
                    _MapButton(
                      icon: Icons.explore_outlined,
                      tooltip: 'North up',
                      onPressed: () => _controller.animateTo(bearing: 0),
                    ),
                    _MapButton(
                      icon: Icons.add,
                      tooltip: 'Zoom in',
                      onPressed: () => _controller.zoomSmoothlyBy(1),
                    ),
                    _MapButton(
                      icon: Icons.remove,
                      tooltip: 'Zoom out',
                      onPressed: () => _controller.zoomSmoothlyBy(-1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton.small(
      heroTag: tooltip,
      tooltip: tooltip,
      onPressed: onPressed,
      child: Icon(icon),
    );
  }
}
