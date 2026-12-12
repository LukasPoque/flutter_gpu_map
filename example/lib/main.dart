import 'package:flutter/widgets.dart';
import 'package:scene_map/scene_map.dart';

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    final query = Uri.base.queryParameters;
    double number(String key, double fallback) =>
        double.tryParse(query[key] ?? '') ?? fallback;
    return WidgetsApp(
      color: const Color(0xFF2B6CB0),
      debugShowCheckedModeBanner: false,
      builder: (context, _) => SceneMap(
        initialCamera: MapCamera(
          center: LatLng(number('lat', 52.5163), number('lng', 13.3777)),
          zoom: number('zoom', 14.5),
          pitch: number('pitch', 0),
          bearing: number('bearing', 0),
        ),
        layers: [
          VectorTileLayer(
            style: query['style'] == 'osm'
                ? MapStyles.osm()
                : MapStyles.openFreeMap(
                    theme: query['theme'] == 'dark'
                        ? MapTheme.dark
                        : MapTheme.light,
                  ),
          ),
        ],
      ),
    );
  }
}
